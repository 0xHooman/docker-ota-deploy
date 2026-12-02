#!/usr/bin/env bash
# Put a previous frontend bundle back into the running container.
#
#   ./rollback.sh                      # list rollback images
#   ./rollback.sh myapp-web:rollback-20260101-120000
#
# Copies the static files out of the chosen image into the live container and
# makes that image :latest again, so a later recreate keeps the rollback.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
[ -f "$HERE/deploy.env" ] && . "$HERE/deploy.env"
: "${WEB_CONTAINER:?set WEB_CONTAINER}"
WEB_IMAGE="${WEB_IMAGE:-$WEB_CONTAINER}"
WEB_ROOT="${WEB_ROOT:-/usr/share/nginx/html}"

if [ $# -eq 0 ]; then
  echo "Rollback images (newest first):"
  docker images "$WEB_IMAGE" --format '{{.Repository}}:{{.Tag}}  {{.CreatedSince}}' | grep ':rollback-' | sort -r
  exit 0
fi

TARGET="$1"
docker image inspect "$TARGET" >/dev/null 2>&1 || { echo "no such image: $TARGET" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"; docker rm -f ota-rollback-src >/dev/null 2>&1 || true' EXIT
docker create --name ota-rollback-src "$TARGET" >/dev/null
docker cp "ota-rollback-src:$WEB_ROOT/." "$TMP/"
[ -f "$TMP/index.html" ] || { echo "image has no index.html under $WEB_ROOT" >&2; exit 1; }

docker cp "$TMP/." "$WEB_CONTAINER:$WEB_ROOT/"
docker tag "$TARGET" "$WEB_IMAGE:latest"
echo "rolled back to $TARGET (now also $WEB_IMAGE:latest)"
