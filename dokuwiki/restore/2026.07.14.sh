#!/usr/bin/env bash
set -euo pipefail

# Restores what export/2026.07.14.sh wrote. store/dokuwiki/ has already been put back.

PROJECT="$HABIDAT_DOCKER_PREFIX-dokuwiki"
COMPOSE=(docker compose -f ../store/dokuwiki/docker-compose.yml -p "$PROJECT")

echo "Stopping dokuwiki..."
"${COMPOSE[@]}" rm --stop --force

restore_volume "${PROJECT}_storage" "$PROJECT" storage

"${COMPOSE[@]}" up -d
