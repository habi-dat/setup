#!/usr/bin/env bash
# Helpers shared by dokuwiki/setup.sh and the dokuwiki migrations.
# Sourced with the module directory as cwd -- do not execute directly.

DOKUWIKI_PROJECT="$HABIDAT_DOCKER_PREFIX-dokuwiki"
DOKUWIKI_COMPOSE=(docker compose -f ../store/dokuwiki/docker-compose.yml -p "$DOKUWIKI_PROJECT")

# Extensions installed on top of the image's bundled ones. bin/plugin.php
# fetches the newest release compatible with the running DokuWiki from
# dokuwiki.org, and overwrites an installed copy. ifauthex replaces the old
# ifauth plugin with the same <ifauth ...> syntax (habidat's start page uses it
# to show each group only its own project tiles).
DOKUWIKI_EXTENSIONS=(saml template:bootstrap3 bootswrapper icons ifauthex)

# dokuwiki_sso_certificate
#   Exports HABIDAT_SSO_CERTIFICATE_SINGLE_LINE (auth's SAML signing
#   certificate, base64 body only) unless it is already set.
dokuwiki_sso_certificate() {
  if [[ -n "${HABIDAT_SSO_CERTIFICATE_SINGLE_LINE:-}" ]]; then
    export HABIDAT_SSO_CERTIFICATE_SINGLE_LINE
    return 0
  fi
  local cert="../store/auth/cert/saml/cert.cer"
  if [[ ! -f "$cert" ]]; then
    echo "Auth SAML certificate not found ($cert)." >&2
    return 1
  fi
  HABIDAT_SSO_CERTIFICATE_SINGLE_LINE="$(grep -v -- '-----' "$cert" | tr -d '\r\n')"
  export HABIDAT_SSO_CERTIFICATE_SINGLE_LINE
}

# dokuwiki_wait
#   Waits until the web container answers its health check.
dokuwiki_wait() {
  ../lib/wait-for.sh "dokuwiki" 300 \
    "docker compose -f ../store/dokuwiki/docker-compose.yml -p '$DOKUWIKI_PROJECT' \
       exec -T web curl -fsS http://localhost:8080/health.php"
}

# dokuwiki_copy_conf <file>...
#   Copies rendered files from store/dokuwiki/ into /storage/conf/.
dokuwiki_copy_conf() {
  local container file
  container="$("${DOKUWIKI_COMPOSE[@]}" ps -q web)"
  for file in "$@"; do
    docker cp "../store/dokuwiki/$file" "$container:/storage/conf/$file"
    "${DOKUWIKI_COMPOSE[@]}" exec -T web chown www-data:www-data "/storage/conf/$file"
  done
}

# dokuwiki_install_extensions
#   Installs (or updates) DOKUWIKI_EXTENSIONS. Needs outbound HTTPS.
dokuwiki_install_extensions() {
  "${DOKUWIKI_COMPOSE[@]}" exec -T --user www-data web \
    php /var/www/html/bin/plugin.php extension install "${DOKUWIKI_EXTENSIONS[@]}"
}

# dokuwiki_ensure_users_file
#   The saml plugin keeps logged-in users in authplain's conf/users.auth.php and
#   reports authentication as unavailable while that file is missing. A wiki
#   that logged in through authldap never had one.
dokuwiki_ensure_users_file() {
  "${DOKUWIKI_COMPOSE[@]}" exec -T --user www-data web sh -c '
    f=/storage/conf/users.auth.php
    [ -f "$f" ] || printf "%s\n" "# users.auth.php" "# <?php exit()?>" "# Don'"'"'t modify the lines above" "#" "# Filled by the saml plugin on login." > "$f"
  '
}
