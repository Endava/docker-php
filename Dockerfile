ARG PHP_VERSION="8.6.0"
# sha256 of php-${PHP_VERSION}.tar.xz as published on https://www.php.net/releases/
ARG PHP_SOURCE_SHA256="5f84beaa3d763aee1e4feed99bf54ec692c383b322e25626807b589238c3a087"

FROM alpine:3.23 AS alpine-distro
FROM alpine-distro AS php-zts-builder
ARG PHP_VERSION
ARG PHP_SOURCE_SHA256

RUN apk add --no-cache libc6-compat
RUN apk add --no-cache alpine-sdk
RUN apk add --no-cache git git-lfs bash vim vimdiff curl

RUN apk upgrade -U # 2025/01/20 to fix CVEs and pull latest clone

RUN adduser -h /workspace -s /bin/bash -S -D -u 501 -G dialout alpiner
RUN addgroup alpiner abuild

RUN apk add --no-cache sudo
RUN echo "alpiner ALL = NOPASSWD: ALL" > /etc/sudoers.d/alpiner

WORKDIR /workspace/
USER alpiner
RUN abuild-keygen -n -a
USER root
RUN cp /workspace/.abuild/*.rsa.pub /etc/apk/keys/
USER alpiner


RUN git clone -b 3.23-stable --single-branch --depth=1 https://github.com/alpinelinux/aports.git

WORKDIR /workspace/aports/community/php85
RUN cp -rf /workspace/aports/community/php85 /workspace/aports/community/phpzts86
WORKDIR /workspace/aports/community/phpzts86
RUN sed -i -e 's/pkgname=php85/pkgname=phpzts86/' APKBUILD
# 3.23-stable aports lags behind upstream PHP releases, build the requested version from the official source instead
RUN sed -i -e "s/^pkgver=.*/pkgver=${PHP_VERSION}/" -e 's/^pkgrel=.*/pkgrel=0/' APKBUILD
# PHP 8.6 updates PHP_API_VERSION; keep Alpine's prepare guard aligned with php-src.
RUN sed -i -e 's/^_apiver=.*/_apiver=20261112/' APKBUILD
# download into abuild's SRCDEST ourselves (abuild fetch would reject it against the stale sha512 of the recipe),
# verify it, and let the `abuild checksum` below regenerate the sha512 from this verified file
RUN curl -fsSL -o /var/cache/distfiles/php-${PHP_VERSION}.tar.xz https://www.php.net/distributions/php-${PHP_VERSION}.tar.xz && \
    echo "${PHP_SOURCE_SHA256}  /var/cache/distfiles/php-${PHP_VERSION}.tar.xz" > /tmp/php-source.sha256 && \
    sha256sum -c /tmp/php-source.sha256
# hadolint ignore=SC2016
RUN sed -i -e 's/\$pkgname-fpm.initd/php85-fpm.initd/' APKBUILD
# hadolint ignore=SC2016
RUN sed -i -e 's/\$pkgname-fpm.logrotate/php85-fpm.logrotate/' APKBUILD
# hadolint ignore=SC2016
RUN sed -i -e 's/\$pkgname-module.conf/php85-module.conf/' APKBUILD
# hadolint ignore=SC2016
RUN sed -i -e 's/\$pkgname-fpm-version-suffix.patch/php85-fpm-version-suffix.patch/' APKBUILD
# hadolint ignore=SC2016
RUN sed -i -e 's/php\$_suffix-module.conf/php85-module.conf/' APKBUILD
RUN sed -i -e 's/--host/--enable-zts --enable-zend-max-execution-timers --enable-zend-timer --disable-zend-signals --host/' APKBUILD
RUN sed -i -e 's/--with-pic/--enable-pic/' APKBUILD
RUN sed -i -e 's/--with-openssl-argon2//' APKBUILD
#RUN sed -i -e 's/--with-password-argon2//' APKBUILD
RUN sed -i -e 's/--with-libxml/--with-expat/' APKBUILD
# Why: since 8.6.0, ext/xml hands Expat non-fallible allocators. A document that makes Expat exceed memory_limit
# does not raise the regular fatal error but kills the whole process at the hard memory limit (exit 137) - with ZTS
# that is every request handled by the process. The patch makes the allocators fallible, so Expat stops with
# XML_ERROR_NO_MEMORY and PHP reports "Allowed memory size exhausted" as before.
# Covered by ext/xml/tests/gh14637.phpt and oom_xml_parse_ns.phpt, which fail without it.
# Remove: once a PHP 8.6 release contains the upstream fix, see https://github.com/php/php-src/pull/24516
# (part of https://github.com/php/php-src/issues/24492)
# (ext/xml/xml.c then no longer uses emalloc/erealloc in php_xml_malloc_wrapper/php_xml_realloc_wrapper; the patch
# is then expected to no longer apply and to fail abuild prepare, which is the reminder to drop it).
COPY --chown=alpiner files/patches/php-xml-expat-fallible-alloc.patch ./
RUN sed -i -e 's/^source="/source="php-xml-expat-fallible-alloc.patch /' APKBUILD
RUN sed -i -e 's/_default_php="yes"/_default_php="no"/g' APKBUILD
RUN echo "" >> disabled-tests.list
RUN echo "ext/posix/tests/bug75696.phpt" >> disabled-tests.list
RUN echo "ext/posix/tests/posix_getgrgid.phpt" >> disabled-tests.list
RUN echo "ext/posix/tests/posix_getgrgid_basic.phpt" >> disabled-tests.list
RUN echo "ext/posix/tests/posix_getgrnam_basic.phpt" >> disabled-tests.list
RUN echo "ext/posix/tests/posix_getpwnam_basic_01.phpt" >> disabled-tests.list
RUN echo "ext/posix/tests/posix_getpwuid_basic.phpt" >> disabled-tests.list
RUN echo "sapi/cli/tests/bug61546.phpt" >> disabled-tests.list
RUN echo "sapi/fpm/tests/socket-uds-numeric-ugid-nonroot.phpt" >> disabled-tests.list
# Leaks FPM's listening socket into a background `sleep 3 &`, so the port stays bound after the test. The next FPM
# tests then fail to start ("Address in use"), and a test that signals FPM then runs `kill -USR1 0`/`kill -USR2 0`
# (tester.inc getPid() returns 0), which aborts the whole `make test` run.
RUN echo "sapi/fpm/tests/gh24046-stdio-pipe-double-close.phpt" >> disabled-tests.list
RUN echo "ext/curl/tests/curl_basic_009.phpt" >> disabled-tests.list
RUN echo "ext/curl/tests/curl_basic_024.phpt" >> disabled-tests.list
RUN echo "ext/standard/tests/file/bug52820.phpt" >> disabled-tests.list
RUN echo "ext/xml/tests/XML_OPTION_PARSE_HUGE.phpt" >> disabled-tests.list
RUN echo "ext/xml/tests/xml003.phpt" >> disabled-tests.list
RUN echo "ext/standard/tests/streams/opendir-003.phpt" >> disabled-tests.list
RUN echo "ext/standard/tests/streams/opendir-004.phpt" >> disabled-tests.list
# Fails under `make test` (run-tests.php -n -c tmp-php.ini): the 8.6 release passes TEST_PHP_EXTRA_ARGS to the
# "no ini file" call as well, so -c wins over -n. Fixed upstream in https://github.com/php/php-src/commit/6521c11d99
# Remove: once a PHP 8.6 release contains that fix (expected 8.6.1)
RUN echo "ext/standard/tests/ini_info/php_ini_loaded_file.phpt" >> disabled-tests.list

USER root
RUN apk update
USER alpiner
RUN arch
RUN uname -m
RUN abuild -A
RUN abuild checksum && abuild -r
WORKDIR /workspace/aports/community/unit-php85
# rename package and change PHP version for ZTS build
RUN sed -i -e 's/pkgname=unit-php85/pkgname=unit-phpzts86/' APKBUILD
RUN sed -i -e 's/_phpver=85/_phpver=zts86/' APKBUILD
# make unit-php85 find the lphpzts86.so
# hadolint ignore=SC2016
#RUN sed -i -e 's/.\/configure php --module=php\$_phpver4/sed -i -e "s\/lphp\/lphpzts\/g" auto\/modules\/php \&\& cat auto\/modules\/php \&\& .\/configure php --module=php\$_phpver4/g' APKBUILD
RUN sed -i -e 's/_allow_fail=no/_allow_fail=yes/g' APKBUILD

RUN abuild checksum && abuild -r

FROM alpine-distro AS php-zts-base

ARG PHP_VERSION
ARG PHP_PACKAGE_BASENAME="phpzts86"
ARG PHP_PACKAGE_INCLUDE="/usr/include/php85"
ARG PHP_FPM_BINARY_PATH="/usr/sbin/php-fpmzts86"
ENV PHP_VERSION=$PHP_VERSION
ENV PHP_PACKAGE_BASENAME=$PHP_PACKAGE_BASENAME
ENV PHP_PACKAGE_INCLUDE=$PHP_PACKAGE_INCLUDE
ENV PHP_FPM_BINARY_PATH=$PHP_FPM_BINARY_PATH

RUN apk upgrade -U # 2023/01/05 to fix CVE-2022-3996

RUN apk add --no-cache \
    libc6-compat \
    git \
    git-lfs \
    mysql-client \
    mariadb-connector-c \
    vim \
    rsync \
    sshpass \
    bzip2 \
    msmtp \
    unzip \
    make \
    openssh-client \
    bash \
    curl \
    sed

# Ensure we have www-data added with alpine's default uid/gid: 82
# (e.g. https://git.alpinelinux.org/aports/tree/main/apache2/apache2.pre-install for reference)
RUN set -eux; \
	adduser -u 82 -D -S -G www-data www-data

COPY --from=php-zts-builder /workspace/packages/community /opt/custom-packages
# hadolint ignore=DL3003,SC2035,SC2046
RUN apk add --no-cache abuild && \
     abuild-keygen -a -n && \
     rm /opt/custom-packages/*/APKINDEX.tar.gz && \
     cd /opt/custom-packages/*/ && \
     apk index -vU --allow-untrusted -o APKINDEX.tar.gz *.apk --no-warnings --rewrite-arch $(abuild -A) && \
     abuild-sign -k ~/.abuild/*.rsa /opt/custom-packages/*/APKINDEX.tar.gz && \
     cp ~/.abuild/*.rsa.pub /etc/apk/keys/ && \
     apk del abuild
# hadolint ignore=SC3037
RUN echo -e "/opt/custom-packages\n$(cat /etc/apk/repositories)" > /etc/apk/repositories

RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}~=${PHP_VERSION} ${PHP_PACKAGE_BASENAME}-embed~=${PHP_VERSION}

ENV PHP_INI_DIR=/etc/${PHP_PACKAGE_BASENAME}/

RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-bcmath
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-calendar
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-curl
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-ctype
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-gd
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-fileinfo
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-ftp
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-iconv
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-intl
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-ldap
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-mbstring
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-mysqli
# NOTE: opcache is now built into phpzts86 core, no separate package needed
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-openssl
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pcntl
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pdo_mysql
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pdo_pgsql
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pdo_sqlite
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pear
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-tokenizer
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-session
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-sockets

# FIXME: we need this, since phpzts86 is not the _default_php in https://git.alpinelinux.org/aports/tree/community/php85/APKBUILD
WORKDIR /usr/bin
RUN    ln -s phpzts86 php \
    && ln -s peardevzts86 peardev \
    && ln -s peclzts86 pecl \
    && ln -s phpizezts86 phpize \
    && ln -s php-configzts86 php-config \
    && ln -s phpdbgzts86 phpdbg \
    && ln -s lsphpzts86 lsphp \
    && ln -s php-cgizts86 php-cgi \
    && ln -s phar.pharzts86 phar.phar \
    && ln -s pharzts86 phar

FROM php-zts-base AS PECL-BUILDER-AMQP

WORKDIR /tmp/amqp

# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pecl-amqp
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers rabbitmq-c-dev ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/remicollet/php-amqp.git . \
    && git checkout 58edfb5e51a49cd10174cdfb18c73a539892d53d \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/amqp.so \
    && echo "extension=amqp" > /etc/$PHP_PACKAGE_BASENAME/conf.d/40_amqp.ini \
    && apk del --no-network .build-deps \
    && apk add --no-cache rabbitmq-c

FROM php-zts-base AS PECL-BUILDER-APCU

WORKDIR /tmp/apcu

# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pecl-apcu
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/krakjoe/apcu.git . \
    && git checkout 5f76aa6322da038885e4eeb2b59f9708a4266206 \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/apcu.so \
    && echo "extension=apcu" > /etc/$PHP_PACKAGE_BASENAME/conf.d/apcu.ini \
    && apk del --no-network .build-deps

FROM php-zts-base AS PECL-BUILDER-IGBINARY

WORKDIR /tmp/igbinary

# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pecl-igbinary
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/igbinary/igbinary.git . \
    && git checkout 938c05d3eb953663b20f4bcc7ca5b4cafb249b52 \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/igbinary.so \
    && echo "extension=igbinary" > /etc/$PHP_PACKAGE_BASENAME/conf.d/10_igbinary.ini \
    && apk del --no-network .build-deps

FROM php-zts-base AS PECL-BUILDER-IMAGICK

WORKDIR /tmp/imagick

# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pecl-imagick
# FIXME: we do this because of https://github.com/Imagick/imagick/issues/689
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers imagemagick imagemagick-dev imagemagick-libs ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/Imagick/imagick.git . \
    && git checkout 892c82d3ae3cbdc88d7949e0bab089f64313ed86 \
    && phpizezts86 \
    && ./configure --with-php-config=php-configzts86 \
    && MAKEFLAGS="-j $(nproc)" make \
    && MAKEFLAGS="-j $(nproc)" make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/imagick.so \
    && echo "extension=imagick.so" > /etc/$PHP_PACKAGE_BASENAME/conf.d/00_imagick.ini \
    && rm -rf /tmp/imagick \
    && apk del --no-network .build-deps \
    && apk add --no-cache imagemagick imagemagick-libs libgomp
    
FROM php-zts-base AS PECL-BUILDER-MSGPACK

WORKDIR /tmp/msgpack

# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pecl-msgpack
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/msgpack/msgpack-php.git . \
    && git checkout 4a6890850a9065f9a211951df4fc39c5a4c498ab \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/msgpack.so \
    && echo "extension=msgpack" > /etc/$PHP_PACKAGE_BASENAME/conf.d/10_msgpack.ini \
    && apk del --no-network .build-deps

FROM php-zts-base AS PECL-BUILDER-MEMCACHED

WORKDIR /tmp/memcached

COPY --from=PECL-BUILDER-IGBINARY /usr/lib/$PHP_PACKAGE_BASENAME/modules/igbinary.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/igbinary.so
COPY --from=PECL-BUILDER-IGBINARY /etc/$PHP_PACKAGE_BASENAME/conf.d/10_igbinary.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/10_igbinary.ini
COPY --from=PECL-BUILDER-IGBINARY $PHP_PACKAGE_INCLUDE/ext/igbinary $PHP_PACKAGE_INCLUDE/ext/igbinary
COPY --from=PECL-BUILDER-MSGPACK /usr/lib/$PHP_PACKAGE_BASENAME/modules/msgpack.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/msgpack.so
COPY --from=PECL-BUILDER-MSGPACK /etc/$PHP_PACKAGE_BASENAME/conf.d/10_msgpack.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/10_msgpack.ini
COPY --from=PECL-BUILDER-MSGPACK $PHP_PACKAGE_INCLUDE/ext/msgpack $PHP_PACKAGE_INCLUDE/ext/msgpack
# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pecl-memcached
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers zlib-dev libmemcached-dev cyrus-sasl-dev libevent-dev ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/php-memcached-dev/php-memcached.git . \
    && git checkout 0b52d3657140750fa0eddd20cdbfc6edc8fbdadd \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 --enable-memcached-igbinary --enable-memcached-session --enable-memcached-json --enable-memcached-protocol --enable-memcached-msgpack \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/memcached.so \
    && echo "extension=memcached" > /etc/$PHP_PACKAGE_BASENAME/conf.d/20_memcached.ini \
    && apk del --no-network .build-deps \
    && apk add --no-cache libmemcached-libs libevent

FROM php-zts-base AS PECL-BUILDER-PROTOBUF

WORKDIR /tmp/protobuf-src

# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pecl-protobuf
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/dunglas/protobuf.git . \
    && git checkout 0880186710494baeefaac58575302ef7461bb9c7

WORKDIR /tmp/protobuf-src/php/ext/google/protobuf

RUN mkdir -p third_party \
    && cp -R /tmp/protobuf-src/third_party/utf8_range third_party/utf8_range \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/protobuf.so \
    && echo "extension=protobuf" > /etc/$PHP_PACKAGE_BASENAME/conf.d/protobuf.ini \
    && apk del --no-network .build-deps

FROM php-zts-base AS PECL-BUILDER-REDIS

WORKDIR /tmp/redis

COPY --from=PECL-BUILDER-IGBINARY /usr/lib/$PHP_PACKAGE_BASENAME/modules/igbinary.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/igbinary.so
COPY --from=PECL-BUILDER-IGBINARY /etc/$PHP_PACKAGE_BASENAME/conf.d/10_igbinary.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/10_igbinary.ini
COPY --from=PECL-BUILDER-IGBINARY $PHP_PACKAGE_INCLUDE/ext/igbinary $PHP_PACKAGE_INCLUDE/ext/igbinary
# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-redis
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers lz4-dev zstd-dev ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/phpredis/phpredis.git . \
    && git checkout b3031a0944ed5f35e18fd064cbb9220403961425 \
    && git submodule update --init --recursive \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 --enable-redis-igbinary --enable-redis-lz4 --with-liblz4 --enable-redis-lzf --enable-redis-zstd \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/redis.so \
    && echo "extension=redis" > /etc/$PHP_PACKAGE_BASENAME/conf.d/20_redis.ini \
    && apk del --no-network .build-deps

FROM php-zts-base AS PECL-BUILDER-XDEBUG

WORKDIR /tmp/xdebug

# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-xdebug
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/xdebug/xdebug.git . \
    && git checkout 653e0443683790877b99e4e7a8adedf84b8e298b \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/xdebug.so \
    && echo ";zend_extension=xdebug.so" > /etc/$PHP_PACKAGE_BASENAME/conf.d/50_xdebug.ini \
    && echo ";xdebug.mode=off" >> /etc/$PHP_PACKAGE_BASENAME/conf.d/50_xdebug.ini \
    && sed -i -e 's/;zend/zend/g' /etc/${PHP_PACKAGE_BASENAME}/conf.d/50_xdebug.ini \
    && apk del --no-network .build-deps

FROM php-zts-base AS PECL-BUILDER-GRPC

# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pecl-grpc~=$GRPC_EXTENSION_VERSION --repository $GRPC_EXTENSION_REPOSITORY
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && wget --quiet --no-verbose https://pecl.php.net/get/grpc-1.86.0.tgz -O /tmp/grpc-1.86.0.tgz \
    && echo "7a77368c2d056779c53d7e3446f704ca05db508fc12abff9bdfb184267950717  /tmp/grpc-1.86.0.tgz" | sha256sum -c - \
    && mkdir -p /tmp/grpc-source \
    && tar --strip-components=1 -xzf /tmp/grpc-1.86.0.tgz -C /tmp/grpc-source

WORKDIR /tmp/grpc-source

# PHP 8.6 removed XtOffsetOf; use its standard offsetof replacement.
RUN find src/php/ext/grpc -type f \( -name '*.c' -o -name '*.h' \) -exec sed -i 's/XtOffsetOf(/offsetof(/g' {} + \
    && sed -i '/^#define PHP7_WRAPPER_GRPC_H$/a#include <stddef.h>' src/php/ext/grpc/php7_wrapper.h \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/grpc.so \
    && echo "extension=grpc" > /etc/$PHP_PACKAGE_BASENAME/conf.d/grpc.ini \
    && apk del --no-network .build-deps

FROM php-zts-base AS PECL-BUILDER-PCOV

WORKDIR /tmp/pcov

# FIXME: RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pecl-pcov~=$PCOV_EXTENSION_VERSION --repository $PCOV_EXTENSION_REPOSITORY
RUN apk add --no-cache binutils build-base openssl-dev autoconf pcre2-dev automake libtool linux-headers ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && git clone https://github.com/krakjoe/pcov.git . \
    && git checkout 3795c08561d69ca7f55f693492de59a65a6a182d \
    && phpizezts86 && ./configure --with-php-config=php-configzts86 \
    && MAKEFLAGS="-j $(nproc)" make && make install \
    && strip --strip-all /usr/lib/$PHP_PACKAGE_BASENAME/modules/pcov.so \
    && echo "extension=pcov" > /etc/$PHP_PACKAGE_BASENAME/conf.d/pcov.ini \
    && apk del --no-network .build-deps

FROM golang:1.27-alpine3.23 AS golang-builder

FROM php-zts-base AS FRANKENPHPBUILDER

# FrankenPHP v1.14.1 requires Go 1.27, newer than Alpine 3.23's packaged Go.
COPY --from=golang-builder /usr/local/go /usr/local/go
ENV PATH="/usr/local/go/bin:${PATH}"

# Install e-dant/watcher (necessary for file watching)
RUN mkdir -p /usr/local/src/watcher
WORKDIR /usr/local/src/watcher
RUN apk add --no-cache binutils build-base libstdc++ cmake automake libtool linux-headers --virtual .watcher-build-deps \
       && wget --quiet --no-verbose https://github.com/e-dant/watcher/archive/refs/tags/0.13.2.tar.gz -O /tmp/watcher.tar.gz \
        && tar xz --strip-component=1 -xf /tmp/watcher.tar.gz \
        && cmake -S . -B build -DCMAKE_BUILD_TYPE=Release \
	&& cmake --build build \
	&& cmake --install build \
        && apk del --no-network .watcher-build-deps

# install caddy with frankenphp
# hadolint ignore=SC2016,SC2086,DL3003
RUN apk add --no-cache libxml2-dev sqlite-dev argon2-dev brotli-dev build-base openssl-dev ${PHP_PACKAGE_BASENAME}-dev~=${PHP_VERSION} --virtual .build-deps \
    && cd /opt \
    && find / | grep php | grep .so \
    && git clone https://github.com/php/frankenphp.git --recursive --branch v1.14.1 --single-branch \
    && find "$PHP_PACKAGE_INCLUDE" -name php_config.h -exec sed -i '/^#define HAVE_PHP_SESSION/d' {} + \
    && cd /opt/frankenphp/caddy/frankenphp \
    && export PHP_CFLAGS="-fstack-protector-strong -fpic -fpie -O2 -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64 -Wno-error=attributes `php-config --includes`" \
    && export PHP_CPPFLAGS="$PHP_CFLAGS" \
    && export PHP_LDFLAGS="-Wl,-O1 -pie `php-config --ldflags` `php-config --libs` -Wl,-rpath,/usr/lib/${PHP_PACKAGE_BASENAME} -L/usr/lib/${PHP_PACKAGE_BASENAME}" \
    && export CGO_LDFLAGS="$PHP_LDFLAGS" CGO_CFLAGS=$PHP_CFLAGS CGO_CPPFLAGS=$PHP_CPPFLAGS \
    && go build \
    && rm -rf /root/.cache /root/go \
    && mv /opt/frankenphp/caddy/frankenphp/frankenphp /usr/sbin/frankenphp \
    && rm -rf /opt/frankenphp \
    && apk del --no-network .build-deps \
    && frankenphp version

FROM php-zts-base

COPY --from=PECL-BUILDER-AMQP /usr/lib/$PHP_PACKAGE_BASENAME/modules/amqp.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/amqp.so
COPY --from=PECL-BUILDER-AMQP /etc/$PHP_PACKAGE_BASENAME/conf.d/40_amqp.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/40_amqp.ini
RUN apk add --no-cache rabbitmq-c

COPY --from=PECL-BUILDER-APCU /usr/lib/$PHP_PACKAGE_BASENAME/modules/apcu.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/apcu.so
COPY --from=PECL-BUILDER-APCU /etc/$PHP_PACKAGE_BASENAME/conf.d/apcu.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/apcu.ini
COPY --from=PECL-BUILDER-APCU $PHP_PACKAGE_INCLUDE/ext/apcu $PHP_PACKAGE_INCLUDE/ext/apcu

COPY --from=PECL-BUILDER-IGBINARY /usr/lib/$PHP_PACKAGE_BASENAME/modules/igbinary.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/igbinary.so
COPY --from=PECL-BUILDER-IGBINARY /etc/$PHP_PACKAGE_BASENAME/conf.d/10_igbinary.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/10_igbinary.ini
COPY --from=PECL-BUILDER-IGBINARY $PHP_PACKAGE_INCLUDE/ext/igbinary $PHP_PACKAGE_INCLUDE/ext/igbinary

COPY --from=PECL-BUILDER-IMAGICK /usr/lib/$PHP_PACKAGE_BASENAME/modules/imagick.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/imagick.so
COPY --from=PECL-BUILDER-IMAGICK /etc/$PHP_PACKAGE_BASENAME/conf.d/00_imagick.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/00_imagick.ini
RUN apk add --no-cache imagemagick imagemagick-libs libgomp

COPY --from=PECL-BUILDER-MSGPACK /usr/lib/$PHP_PACKAGE_BASENAME/modules/msgpack.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/msgpack.so
COPY --from=PECL-BUILDER-MSGPACK /etc/$PHP_PACKAGE_BASENAME/conf.d/10_msgpack.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/10_msgpack.ini
COPY --from=PECL-BUILDER-MSGPACK $PHP_PACKAGE_INCLUDE/ext/msgpack $PHP_PACKAGE_INCLUDE/ext/msgpack

COPY --from=PECL-BUILDER-MEMCACHED /usr/lib/$PHP_PACKAGE_BASENAME/modules/memcached.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/memcached.so
COPY --from=PECL-BUILDER-MEMCACHED /etc/$PHP_PACKAGE_BASENAME/conf.d/20_memcached.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/20_memcached.ini
RUN apk add --no-cache libmemcached-libs libevent

COPY --from=PECL-BUILDER-PROTOBUF /usr/lib/$PHP_PACKAGE_BASENAME/modules/protobuf.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/protobuf.so
COPY --from=PECL-BUILDER-PROTOBUF /etc/$PHP_PACKAGE_BASENAME/conf.d/protobuf.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/protobuf.ini


RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-pgsql
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-phar
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-posix

COPY --from=PECL-BUILDER-REDIS /usr/lib/$PHP_PACKAGE_BASENAME/modules/redis.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/redis.so
COPY --from=PECL-BUILDER-REDIS /etc/$PHP_PACKAGE_BASENAME/conf.d/20_redis.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/20_redis.ini

RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-simplexml
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-soap
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-sodium
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-sqlite3

COPY --from=PECL-BUILDER-XDEBUG /usr/lib/$PHP_PACKAGE_BASENAME/modules/xdebug.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/xdebug.so
COPY --from=PECL-BUILDER-XDEBUG /etc/$PHP_PACKAGE_BASENAME/conf.d/50_xdebug.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/50_xdebug.ini

RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-xml
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-xmlwriter
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-xmlreader
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-xsl
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-zip

COPY --from=PECL-BUILDER-GRPC /usr/lib/$PHP_PACKAGE_BASENAME/modules/grpc.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/grpc.so
COPY --from=PECL-BUILDER-GRPC /etc/$PHP_PACKAGE_BASENAME/conf.d/grpc.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/grpc.ini

COPY --from=PECL-BUILDER-PCOV /usr/lib/$PHP_PACKAGE_BASENAME/modules/pcov.so /usr/lib/$PHP_PACKAGE_BASENAME/modules/pcov.so
COPY --from=PECL-BUILDER-PCOV /etc/$PHP_PACKAGE_BASENAME/conf.d/pcov.ini /etc/$PHP_PACKAGE_BASENAME/conf.d/pcov.ini

# add php.ini containing environment variables
COPY files/php.ini /etc/${PHP_PACKAGE_BASENAME}/php.ini

# add composer
RUN wget --quiet --no-verbose https://github.com/composer/composer/releases/download/2.7.1/composer.phar -O /usr/bin/composer && chmod +x /usr/bin/composer
ENV COMPOSER_HOME=/composer
RUN mkdir /composer && chown www-data:www-data /composer

# install php-fpm
RUN apk add --no-cache ${PHP_PACKAGE_BASENAME}-fpm~=${PHP_VERSION}
# the alpine php fpm package, does not deliver php-fpm binary without suffix
RUN ln -s $PHP_FPM_BINARY_PATH /usr/sbin/php-fpm
# use user www-data
RUN sed -i -e 's/user = nobody/user = www-data/g' /etc/${PHP_PACKAGE_BASENAME}/php-fpm.d/www.conf
# use group www-data
RUN sed -i -e 's/group = nobody/group = www-data/g' /etc/${PHP_PACKAGE_BASENAME}/php-fpm.d/www.conf
# listen also externally for the php-fpm process
RUN sed -i -e 's/listen = 127.0.0.1:9000/listen = 0.0.0.0:9000/g' /etc/${PHP_PACKAGE_BASENAME}/php-fpm.d/www.conf
# expose the given environment variables to php
RUN sed -i -e 's/;clear_env = no/clear_env = no/g' /etc/${PHP_PACKAGE_BASENAME}/php-fpm.d/www.conf
# write error_log to /dev/stderr
RUN sed -i -e 's/;error_log.*/error_log=\/dev\/stderr/g' /etc/${PHP_PACKAGE_BASENAME}/php-fpm.conf
# expose the worker logs to stdout + stderr
RUN sed -i -e 's/;catch_workers_output = yes/catch_workers_output = yes/g' /etc/${PHP_PACKAGE_BASENAME}/php-fpm.d/www.conf
# avoid decoration like 'TIMESTAMP WARNING: [pool www] child 7 said into stderr "' around each log message
RUN sed -i -e 's/;decorate_workers_output = no/decorate_workers_output = no/g' /etc/${PHP_PACKAGE_BASENAME}/php-fpm.d/www.conf
# avoid nginx logging when fpm logged something (e.g. "FastCGI sent in stderr")
RUN echo "php_admin_flag[fastcgi.logging] = off" >> /etc/${PHP_PACKAGE_BASENAME}/php-fpm.d/www.conf

# install nginx unit and the php module for nginx unit
RUN apk add --no-cache unit unit-${PHP_PACKAGE_BASENAME}
# add default nginx unit json file (listening on port 8080)
COPY files/unit/unit-default.json /var/lib/unit/conf.json
# create folder for socket (necessary since alpine 3.20)
RUN mkdir /run/unit/
# chown the folder for control socket file
RUN chown www-data:www-data /run/unit/

# install apache2 and the php module for apache2
RUN apk add --no-cache apache2 ${PHP_PACKAGE_BASENAME}-apache2~=${PHP_VERSION}
# add default apache2 config file
COPY files/apache2/apache2-default.conf /etc/apache2/conf.d/00_apache2-default.conf
# fix that the mod_php85.so is not properly renamed in the conf
RUN sed -i -e 's/mod_php85/mod_phpzts86/g' /etc/apache2/conf.d/php85-module.conf
# activate rewrite module
RUN sed -i -e 's/#LoadModule rewrite_module/LoadModule rewrite_module/g' /etc/apache2/httpd.conf
# listen port 8080
RUN sed -i -e 's/Listen 80/Listen 8080/g' /etc/apache2/httpd.conf
# use user www-data
RUN sed -i -e 's/User apache/User www-data/g' /etc/apache2/httpd.conf
# use group www-data
RUN sed -i -e 's/Group apache/Group www-data/g' /etc/apache2/httpd.conf
# write ErrorLog to /dev/stderr
RUN sed -i -e 's/ErrorLog logs\/error.log/ErrorLog \/dev\/stderr/g' /etc/apache2/httpd.conf
# write CustomLog to /dev/stdout
RUN sed -i -e 's/CustomLog logs\/access.log/CustomLog \/dev\/stdout/g' /etc/apache2/httpd.conf
# write make it possible to write pid as www-data user to /run/apache2/httpd.pid
RUN chown www-data:www-data /run/apache2/

# the start-cron script
RUN mkfifo -m 0666 /var/log/cron.log
RUN chown www-data:www-data /var/log/cron.log
COPY files/cron/start-cron /usr/sbin/start-cron
RUN chmod +x /usr/sbin/start-cron

COPY --from=FRANKENPHPBUILDER /usr/sbin/frankenphp /usr/sbin/frankenphp
COPY --from=FRANKENPHPBUILDER /usr/local/lib/libwatcher* /usr/local/lib/
RUN apk add --no-cache libstdc++ && ldconfig /usr/local/lib

COPY files/frankenphp/Caddyfile /etc/Caddyfile
# FIXME: start with /usr/sbin/frankenphp run --config /etc/Caddyfile
# LISTEN on port 443! is always SSL and localhost!
# FIXME: check for modules via `./frankenphp list-modules | grep php` and see `frankenphp` and `http.handlers.php`
RUN apk add --no-cache nss-tools

CMD ["php", "-a"]

ENV PHP_DATE_TIMEZONE="UTC" \
    PHP_ALLOW_URL_FOPEN="On" \
    PHP_LOG_ERRORS_MAX_LEN=1024 \
    # default is: 0, but we need logs to stdout. https://www.php.net/manual/en/errorfunc.configuration.php#ini.log-errors
    PHP_LOG_ERRORS="1" \
    PHP_MAX_EXECUTION_TIME=0 \
    PHP_MAX_FILE_UPLOADS=20 \
    PHP_MAX_INPUT_VARS=1000 \
    PHP_MEMORY_LIMIT=128M \
    PHP_VARIABLES_ORDER="EGPCS" \
    PHP_SHORT_OPEN_TAG="On" \
    # default is: no value, but grpc breaks pcntl if not activated.
    # https://github.com/grpc/grpc/blob/master/src/php/README.md#pcntl_fork-support \
    PHP_GRPC_ENABLE_FORK_SUPPORT='1' \
    # default is: no value, but grpc breaks pcntl if not having a fork support with a poll strategy.
    # https://github.com/grpc/grpc/blob/master/doc/core/grpc-polling-engines.md#polling-engine-implementations-in-grpc
    PHP_GRPC_POLL_STRATEGY='epoll1' \
    PHP_OPCACHE_PRELOAD="" \
    PHP_OPCACHE_PRELOAD_USER="" \
    PHP_OPCACHE_MEMORY_CONSUMPTION=128 \
    PHP_OPCACHE_MAX_ACCELERATED_FILES=10000 \
    PHP_OPCACHE_VALIDATE_TIMESTAMPS=1 \
    PHP_REALPATH_CACHE_SIZE=4M \
    PHP_REALPATH_CACHE_TTL=120 \
    PHP_POST_MAX_SIZE=8M \
    PHP_SENDMAIL_PATH="/usr/sbin/sendmail -t -i" \
    PHP_SESSION_SAVE_HANDLER=files \
    PHP_SESSION_SAVE_PATH="" \
    PHP_UPLOAD_MAX_FILESIZE=2M \
    PHP_XDEBUG_MODE='off' \
    PHP_XDEBUG_START_WITH_REQUEST='default' \
    PHP_XDEBUG_CLIENT_HOST='localhost' \
    PHP_XDEBUG_DISCOVER_CLIENT_HOST='false' \
    PHP_XDEBUG_IDEKEY='' \
    PHP_DISPLAY_ERRORS='STDOUT' \
    PHP_DISPLAY_STARTUP_ERRORS=1 \
    PHP_EXPOSE_PHP=1

RUN mkdir -p /usr/src/app
RUN chown -R www-data:www-data /usr/src/app
WORKDIR /usr/src/app

USER www-data
