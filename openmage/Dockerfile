# OpenMage LTS (the maintained Magento 1 fork) on PHP 8.3 + Apache.
# OpenMage v20.19.1 needs PHP >=8.1 <8.6 with ctype curl dom ftp gd hash iconv intl json libxml mbstring
# mysqli pdo pdo_mysql posix simplexml soap spl zlib. The PHP image has most; the rest are added here.
FROM docker.io/library/php:8.3.37-apache

ARG PHP_EXT_INSTALLER=2.13.4
RUN curl -fsSL -o /usr/local/bin/install-php-extensions \
      "https://github.com/mlocati/docker-php-extension-installer/releases/download/${PHP_EXT_INSTALLER}/install-php-extensions" \
 && chmod +x /usr/local/bin/install-php-extensions \
 && install-php-extensions ftp gd intl mysqli pdo_mysql soap zip \
 && a2enmod rewrite \
 && { echo 'memory_limit = 1G'; echo 'max_execution_time = 600'; } > /usr/local/etc/php/conf.d/openmage.ini

COPY --from=docker.io/library/composer:2.8.12 /usr/bin/composer /usr/local/bin/composer

ARG OPENMAGE_VERSION=v20.19.1
RUN curl -fsSL -o /tmp/om.tar.gz "https://github.com/OpenMage/magento-lts/archive/refs/tags/${OPENMAGE_VERSION}.tar.gz" \
 && mkdir -p /tmp/om && tar -xzf /tmp/om.tar.gz -C /tmp/om --strip-components=1 \
 && cd /tmp/om && COMPOSER_ALLOW_SUPERUSER=1 composer install --no-dev --no-interaction --prefer-dist --no-progress \
 && cp -a /tmp/om/. /var/www/html/ \
 && chown -R www-data:www-data /var/www/html \
 && rm -rf /tmp/om /tmp/om.tar.gz /root/.composer
