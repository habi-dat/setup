#!/usr/bin/env bash
set -euo pipefail

# 0.0.1 -> 2026.07.14 (DokuWiki 2026-07-14d "Mort").
#
# - Image: the dead mprasil/dokuwiki is replaced by the official
#   dokuwiki/dokuwiki, which keeps everything in one /storage volume. The four
#   0.0.1 volumes (data, config, plugins, templates) are COPIED into the new
#   dokuwiki_storage volume and left untouched, so rolling back is: restore
#   store/dokuwiki from a backup and start the old compose file.
# - Login: authldap (user names were LDAP cn, e.g. "Jane Doe") is replaced by
#   SAML through habidat-auth (user names are the LDAP uid, lowercased). ACLs,
#   superuser and manager are rewritten from cn to uid with the user list read
#   from auth's LDAP; group names stay (auth group slug = LDAP group cn).
# - Plugins: bundled core plugins come from the image. authmysql/authpgsql and
#   other plugins removed from core (and the "testing" dev plugin) are dropped,
#   as is mediasyntax (incompatible with Mort). ifauth (2005, fails on PHP 8) is
#   replaced by ifauthex, which reads the same <ifauth @a,@b> syntax (a comma
#   is OR, spaces are ignored) and keeps such pages out of the render cache.
#   bootstrap3, bootswrapper and icons are reinstalled at their current
#   releases, saml is installed. Other extensions are carried over as they are.
#
# Safe to re-run: the copy and the ACL rewrite run once (marker file in the new
# volume); rendering, the auth app, extensions and the search index are redone.

IMAGE="dokuwiki/dokuwiki:2026-07-14d"

source ../store/nginx/networks.env
# shellcheck source=../../lib/dokuwiki.sh
source lib/dokuwiki.sh
# shellcheck source=../../../lib/auth-app.sh
source ../lib/auth-app.sh

NEW_VOLUME="${DOKUWIKI_PROJECT}_storage"
MARKER=".habidat-migrated-from-0.0.1"
AUTH_COMPOSE=(docker compose -f ../store/auth/docker-compose.yml -p "$HABIDAT_DOCKER_PREFIX-auth")

# Plugins and templates of the old volumes that are not carried over.
DROP_PLUGINS="authmysql authpgsql plugin importoldchangelog importoldindex upgradeplugindirectory testing ifauth mediasyntax bootswrapper icons"
DROP_TEMPLATES="default bootstrap3"
# Core files of the old conf/ volume. The image loads its own copies as
# defaults, and stale copies in conf/ would override them.
CORE_CONF="dokuwiki.php acronyms.conf entities.conf interwiki.conf mediameta.php mime.conf scheme.conf smileys.conf wordblock.conf plugins.php plugins.required.php manifest.json license.php mysql.conf.php.example"

if [[ ! -f ../store/auth/docker-compose.yml ]]; then
  echo "habidat-auth is not installed (missing store/auth/docker-compose.yml)." >&2
  exit 1
fi
dokuwiki_sso_certificate

docker pull "$IMAGE"

already_copied() {
  docker volume inspect "$NEW_VOLUME" >/dev/null 2>&1 &&
    docker run --rm -v "$NEW_VOLUME:/storage:ro" --entrypoint test "$IMAGE" -f "/storage/$MARKER"
}

if already_copied; then
  echo "$NEW_VOLUME already holds the migrated wiki; skipping the copy."
else
  for v in data config plugins templates; do
    if ! docker volume inspect "${DOKUWIKI_PROJECT}_$v" >/dev/null 2>&1; then
      echo "Volume ${DOKUWIKI_PROJECT}_$v not found: nothing to migrate from." >&2
      exit 1
    fi
  done
  OLD_MOUNTS=(
    -v "${DOKUWIKI_PROJECT}_data:/old/data:ro"
    -v "${DOKUWIKI_PROJECT}_config:/old/conf:ro"
    -v "${DOKUWIKI_PROJECT}_plugins:/old/plugins:ro"
    -v "${DOKUWIKI_PROJECT}_templates:/old/tpl:ro"
  )

  echo "Reading users from LDAP (to map login names cn -> uid)..."
  users_ldif="$("${AUTH_COMPOSE[@]}" exec -T ldap sh -c \
    'ldapsearch -LLL -o ldif-wrap=no -x -H ldap://127.0.0.1:389 -D "cn=admin,$LDAP_BASE" -w "$LDAP_ADMIN_PASSWORD" -b "ou=users,$LDAP_BASE" "(objectClass=inetOrgPerson)" cn uid')"
  echo "  $(grep -c '^uid:' <<< "$users_ldif" || true) users."

  echo "Stopping the old dokuwiki container..."
  "${DOKUWIKI_COMPOSE[@]}" rm --stop --force

  echo "Copying the old volumes into $NEW_VOLUME..."
  docker volume create \
    --label "com.docker.compose.project=$DOKUWIKI_PROJECT" \
    --label "com.docker.compose.volume=storage" \
    "$NEW_VOLUME" >/dev/null
  docker run --rm "${OLD_MOUNTS[@]}" -v "$NEW_VOLUME:/storage" \
    -e DROP_PLUGINS="$DROP_PLUGINS" -e DROP_TEMPLATES="$DROP_TEMPLATES" -e CORE_CONF="$CORE_CONF" \
    --entrypoint sh "$IMAGE" -c '
      set -eu
      find /storage -mindepth 1 -delete
      mkdir -p /storage/data /storage/conf /storage/lib/plugins /storage/lib/tpl

      cp -a /old/data/. /storage/data/
      rm -rf /storage/data/cache/* /storage/data/locks/*

      cp -a /old/conf/. /storage/conf/
      cd /storage/conf
      rm -f $CORE_CONF local.php.bak* ./*.dist

      # Only directories: the loose lib/plugins/*.php files were core code.
      for d in /old/plugins/*/; do
        n="$(basename "$d")"
        case " $DROP_PLUGINS " in
          *" $n "*) echo "  plugin $n: not carried over" ;;
          *) cp -a "$d" /storage/lib/plugins/ ;;
        esac
      done
      for d in /old/tpl/*/; do
        n="$(basename "$d")"
        case " $DROP_TEMPLATES " in
          *" $n "*) echo "  template $n: not carried over" ;;
          *) cp -a "$d" /storage/lib/tpl/ ;;
        esac
      done
    '

  echo "Rewriting ACLs and admins from LDAP cn to habidat-auth user names..."
  work="../store/dokuwiki/migrate-2026.07.14"
  rm -rf "$work"
  mkdir -p "$work"
  cp lib/migrate-auth.php "$work/"
  printf '%s\n' "$users_ldif" > "$work/users.ldif"
  docker run --rm -v "$NEW_VOLUME:/storage" -v "$(cd "$work" && pwd):/migrate:ro" \
    --entrypoint php "$IMAGE" /migrate/migrate-auth.php /storage/conf /migrate/users.ldif
  rm -rf "$work"

  docker run --rm -v "$NEW_VOLUME:/storage" --entrypoint touch "$IMAGE" "/storage/$MARKER"
fi

echo "Rendering configuration..."
render_versioned_template dokuwiki 2026.07.14 config/web.env.j2 ../store/dokuwiki/web.env
render_versioned_template dokuwiki 2026.07.14 config/local.protected.php.j2 ../store/dokuwiki/local.protected.php
render_versioned_template dokuwiki 2026.07.14 docker-compose.yml.j2 ../store/dokuwiki/docker-compose.yml
if [[ "${HABIDAT_CREATE_SELFSIGNED:-false}" == "true" ]]; then
  echo "CERT_NAME=$HABIDAT_DOMAIN" >> ../store/dokuwiki/web.env
fi
# 0.0.1 kept copies of these here; the live ones are in the volume.
rm -f ../store/dokuwiki/local.php ../store/dokuwiki/acl.auth.php

echo "Registering the DokuWiki SAML app in habidat-auth..."
mkdir -p ../store/auth/user-import
render_versioned_template dokuwiki 2026.07.14 config/auth-app.json.j2 ../store/auth/user-import/appStore-dokuwiki.json
auth_app_link ../store/auth/user-import/appStore-dokuwiki.json

echo "Starting DokuWiki..."
"${DOKUWIKI_COMPOSE[@]}" up -d
dokuwiki_wait

# Extensions first: local.protected.php switches authtype to saml, which needs
# the plugin in place.
echo "Installing the SAML plugin, the bootstrap3 template and its plugins..."
dokuwiki_install_extensions
dokuwiki_ensure_users_file
dokuwiki_copy_conf local.protected.php

echo "Rebuilding the search index (Mort has a new index format)..."
"${DOKUWIKI_COMPOSE[@]}" exec -T --user www-data web php /var/www/html/bin/indexer.php -c

echo "DokuWiki is at 2026-07-14d and logs in through habidat-auth."
echo "The 0.0.1 volumes (${DOKUWIKI_PROJECT}_data, _config, _plugins, _templates) were"
echo "left as they were. Remove them with 'docker volume rm' once the wiki is checked."
