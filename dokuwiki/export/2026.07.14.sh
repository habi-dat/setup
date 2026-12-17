#!/usr/bin/env bash
set -euo pipefail

# Since 2026.07.14 dokuwiki keeps pages, configuration, plugins and templates in
# one volume (the official image's /storage); there is no database to dump. See
# lib/export.sh for the contract.

export_volume "$HABIDAT_DOCKER_PREFIX-dokuwiki_storage"
