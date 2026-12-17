#!/usr/bin/env bash
set -euo pipefail

source ../store/nginx/networks.env
source ../store/auth/passwords.env

# shellcheck source=lib/dokuwiki.sh
source lib/dokuwiki.sh
# shellcheck source=../lib/auth-app.sh
source ../lib/auth-app.sh

dokuwiki_sso_certificate

mkdir -p ../store/dokuwiki ../store/auth/user-import

echo "Creating configuration files..."

../lib/render.py config/web.env.j2 ../store/dokuwiki/web.env
../lib/render.py config/local.php.j2 ../store/dokuwiki/local.php
../lib/render.py config/local.protected.php.j2 ../store/dokuwiki/local.protected.php
../lib/render.py config/acl.auth.php.j2 ../store/dokuwiki/acl.auth.php
../lib/render.py docker-compose.yml.j2 ../store/dokuwiki/docker-compose.yml

if [[ "${HABIDAT_CREATE_SELFSIGNED:-false}" == "true" ]]; then
  echo "CERT_NAME=$HABIDAT_DOMAIN" >> ../store/dokuwiki/web.env
fi

echo "Registering the DokuWiki SAML app in habidat-auth..."
../lib/render.py config/auth-app.json.j2 ../store/auth/user-import/appStore-dokuwiki.json
auth_app_link ../store/auth/user-import/appStore-dokuwiki.json

echo "Spinning up containers..."
"${DOKUWIKI_COMPOSE[@]}" up -d
dokuwiki_wait

# Extensions first: local.protected.php switches authtype to saml, which needs
# the plugin in place.
echo "Installing the SAML plugin, the bootstrap3 template and its plugins..."
dokuwiki_install_extensions
dokuwiki_ensure_users_file

echo "Configuring..."
dokuwiki_copy_conf local.php acl.auth.php local.protected.php

echo "Add link to nextcloud..."
sed -i '/HABIDAT_DOKUWIKI_SUBDOMAIN/d' ../store/nextcloud/nextcloud.env
echo "HABIDAT_DOKUWIKI_SUBDOMAIN=$HABIDAT_DOKUWIKI_SUBDOMAIN" >> ../store/nextcloud/nextcloud.env
docker compose -f ../store/nextcloud/docker-compose.yml -p "$HABIDAT_DOCKER_PREFIX-nextcloud" up -d nextcloud
# nextcloud was just recreated to pick up the new subdomain; the external-site
# helper below calls occ, which fails while it is still starting.
../lib/wait-for.sh "nextcloud" 300 \
  "docker compose -f ../store/nextcloud/docker-compose.yml \
     -p '$HABIDAT_DOCKER_PREFIX-nextcloud' exec -T --user www-data \
     nextcloud php occ status | grep -q 'installed: true'"
docker compose -f ../store/nextcloud/docker-compose.yml -p "$HABIDAT_DOCKER_PREFIX-nextcloud" exec --user www-data nextcloud /habidat/habidat-add-externalsite.sh dokuwiki
