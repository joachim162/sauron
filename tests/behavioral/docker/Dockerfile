FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8

RUN apt-get update -qq && apt-get install -y --no-install-recommends \
    apache2 \
    bind9-utils \
    ca-certificates \
    coreutils \
    cpanminus \
    curl \
    file \
    findutils \
    gcc \
    grep \
    libc6-dev \
    make \
    nodejs \
    npm \
    perl \
    postgresql-client \
    libcgi-pm-perl \
    libcryptx-perl \
    libdate-manip-perl \
    libdbd-pg-perl \
    libdbi-perl \
    libdigest-hmac-perl \
    libencode-locale-perl \
    libhtml-parser-perl \
    libjson-maybexs-perl \
    libjson-perl \
    libmojolicious-perl \
    libmojolicious-plugin-openapi-perl \
    libnet-dns-perl \
    libnet-ip-perl \
    libnet-netmask-perl \
    libnet-ssleay-perl \
    libnetaddr-ip-perl \
    libparse-recdescent-perl \
    libpath-tiny-perl \
    libpg-perl \
    libtext-table-perl \
    && a2enmod cgid alias env \
    && a2disconf other-vhosts-access-log \
    && a2disconf serve-cgi-bin \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

RUN cpanm --notest Mojolicious::Plugin::SwaggerUI \
    && rm -rf /root/.cpanm

RUN npm install -g @redocly/cli@1.25.1 \
    && npm cache clean --force

WORKDIR /srv/sauron

COPY . .

RUN set -eux; \
    ./configure; \
    make install; \
    ln -sf DB-DBI.pm /srv/sauron/Sauron/DB.pm; \
    ln -sf DB-DBI.pm /usr/local/sauron/Sauron/DB.pm; \
    mkdir -p /usr/local/sauron/logs /usr/local/sauron/tmp /tmp/sauron-logs /var/run/behavioral-reports; \
    find /usr/local/sauron -type f -print0 \
      | xargs -0r grep -lE '^#!/usr/bin/perl +-I/opt/sauron' \
      | xargs -r sed -i -E 's|^#!/usr/bin/perl +-I/opt/sauron|#!/usr/bin/perl -I/usr/local/sauron|'; \
    mkdir -p /srv/sauron/sauron_api/public/api/dist; \
    redocly bundle /srv/sauron/sauron_api/public/api/openapi.yaml \
      -o /srv/sauron/sauron_api/public/api/dist/openapi.yaml

COPY tests/behavioral/docker/sauron.config /usr/local/etc/sauron/config
COPY tests/behavioral/docker/sauron_api.yml /srv/sauron/sauron_api/sauron_a_p_i.yml
COPY tests/behavioral/docker/apache-sauron.conf /etc/apache2/conf-available/sauron.conf
COPY tests/behavioral/docker/entrypoint.sh /usr/local/bin/behavioral-entrypoint.sh

RUN a2enconf sauron \
    && ln -sf /proc/self/fd/2 /var/log/apache2/error.log \
    && chmod 755 /usr/local/bin/behavioral-entrypoint.sh \
    && chown -R www-data:www-data /usr/local/sauron/logs /usr/local/sauron/tmp /tmp/sauron-logs \
    && chmod 644 /usr/local/etc/sauron/config /srv/sauron/sauron_api/sauron_a_p_i.yml \
    && chmod -R a+rX /usr/local/sauron /usr/local/etc/sauron

ENV PERL5LIB=/usr/local/sauron:/srv/sauron/sauron_api/lib:/srv/sauron/tests/behavioral/lib

ENTRYPOINT ["/usr/local/bin/behavioral-entrypoint.sh"]
CMD ["runner"]
