#!/usr/bin/env bash
# Over-the-air frontend deploy into a running nginx container, with guard
# rails, an image snapshot for rollback, and a health check.
#
# Flow: refuse if risky -> clean build from git HEAD in a throwaway container
#       -> sanity-check the bundle -> copy into the live container
#       -> commit the container to the image (so a recreate/reboot keeps it)
#       -> keep the last N rollback images -> health-check.
#
# Configure with environment variables (or a deploy.env next to this script).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
[ -f "$HERE/deploy.env" ] && . "$HERE/deploy.env"

: "${APP_DIR:?set APP_DIR to the git checkout}"
: "${WEB_CONTAINER:?set WEB_CONTAINER to the running nginx container name}"
FRONTEND_SUBDIR="${FRONTEND_SUBDIR:-frontend}"     # where package.json lives, inside the repo
WATCH_PATHS="${WATCH_PATHS:-$FRONTEND_SUBDIR}"     # uncommitted changes here block the deploy
WEB_IMAGE="${WEB_IMAGE:-$WEB_CONTAINER}"           # image the container runs, e.g. myapp-web
WEB_ROOT="${WEB_ROOT:-/usr/share/nginx/html}"
BUILD_IMAGE="${BUILD_IMAGE:-node:20-alpine}"
BUILD_CMD="${BUILD_CMD:-npx vite build}"
BUILD_ENV="${BUILD_ENV:-VITE_API_URL=/api}"        # space-separated KEY=VALUE pairs
DIST_DIR="${DIST_DIR:-dist}"
# A grep -E pattern that MUST appear in the built JS. Catches a bundle built
# without its production env (e.g. an API base falling back to localhost).
BUNDLE_MUST_CONTAIN="${BUNDLE_MUST_CONTAIN:-}"
HEALTH_URLS="${HEALTH_URLS:-}"                     # space-separated URLs that must return 200
KEEP_ROLLBACKS="${KEEP_ROLLBACKS:-3}"
POST_DEPLOY_HOOK="${POST_DEPLOY_HOOK:-}"           # optional command, gets the build id as $1

say()  { printf '%s\n' "$*"; }
fail() { printf 'REFUSING: %s\n' "$*" >&2; exit 1; }

cd "$APP_DIR"

# 1. Uncommitted work. The build uses committed code only, so deploying now
#    would silently drop someone's local changes from production if those
#    changes are already live. ALLOW_DIRTY=1 is the deliberate override for
#    when you have checked that they are not.
# shellcheck disable=SC2086
DIRTY="$(git status --porcelain -- $WATCH_PATHS || true)"
if [ -n "$DIRTY" ]; then
  if [ "${ALLOW_DIRTY:-0}" != "1" ]; then
    say "$DIRTY"
    fail "uncommitted changes - a HEAD build would drop them. Re-run with ALLOW_DIRTY=1 once you've checked they are not live."
  fi
  say "ALLOW_DIRTY=1 - building from HEAD; these stay on disk untouched:"; say "$DIRTY"
fi

# 2. Clean build from HEAD in a throwaway directory and container.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
git archive HEAD | tar -x -C "$WORK"
if [ -d "$APP_DIR/$FRONTEND_SUBDIR/node_modules" ]; then
  cp -r "$APP_DIR/$FRONTEND_SUBDIR/node_modules" "$WORK/$FRONTEND_SUBDIR/node_modules"
fi

ENV_FLAGS=()
for kv in $BUILD_ENV; do ENV_FLAGS+=(-e "$kv"); done
docker run --rm -v "$WORK/$FRONTEND_SUBDIR:/app" -w /app "${ENV_FLAGS[@]}" \
  -e NODE_OPTIONS=--max-old-space-size=4096 "$BUILD_IMAGE" \
  sh -c "{ [ -d node_modules ] || npm ci; } && $BUILD_CMD" | tail -5

OUT="$WORK/$FRONTEND_SUBDIR/$DIST_DIR"
[ -f "$OUT/index.html" ] || fail "build produced no $DIST_DIR/index.html"

# 3. Bundle sanity check.
if [ -n "$BUNDLE_MUST_CONTAIN" ]; then
  grep -rqE "$BUNDLE_MUST_CONTAIN" "$OUT" --include='*.js' || fail "bundle does not contain /$BUNDLE_MUST_CONTAIN/ - wrong build env?"
  say "bundle check passed: /$BUNDLE_MUST_CONTAIN/"
fi

# 4. Snapshot the current image BEFORE touching anything, so rollback works
#    even if the next steps fail half-way.
STAMP="$(date +%Y%m%d-%H%M%S)"
ROLLBACK_TAG="$WEB_IMAGE:rollback-$STAMP"
if docker image inspect "$WEB_IMAGE:latest" >/dev/null 2>&1; then
  docker tag "$WEB_IMAGE:latest" "$ROLLBACK_TAG"
  say "previous image kept as $ROLLBACK_TAG"
fi

# 5. Copy into the live container. nginx keeps serving throughout.
docker cp "$OUT/." "$WEB_CONTAINER:$WEB_ROOT/"

# 6. Persist into the image too. `docker cp` changes only the container; a
#    reboot or `compose up --force-recreate` would otherwise bring back the
#    last BUILT image and silently undo every OTA deploy since.
docker commit --change "LABEL ota.deployed=$STAMP" "$WEB_CONTAINER" "$WEB_IMAGE:latest" >/dev/null
say "image $WEB_IMAGE:latest updated"

# 7. Keep only the newest N rollback images.
mapfile -t OLD < <(docker images "$WEB_IMAGE" --format '{{.Tag}}' | grep '^rollback-' | sort -r | tail -n +"$((KEEP_ROLLBACKS + 1))")
for tag in "${OLD[@]}"; do
  docker rmi "$WEB_IMAGE:$tag" >/dev/null 2>&1 && say "pruned old rollback $tag" || true
done

BUILD_ID="$(grep -oE 'assets/index-[A-Za-z0-9_-]+\.js' "$OUT/index.html" | head -1 | sed 's#.*index-##; s#\.js##' || true)"
say "deployed build ${BUILD_ID:-unknown}"

# 8. Optional hook, e.g. record the build id so open tabs reload themselves.
#    Never fatal: the deploy has already succeeded at this point.
if [ -n "$POST_DEPLOY_HOOK" ]; then
  $POST_DEPLOY_HOOK "${BUILD_ID:-unknown}" || say "WARNING: post-deploy hook failed (deploy itself is live)"
fi

# 9. Health check.
STATUS=0
for url in $HEALTH_URLS; do
  code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 15 "$url" || echo 000)"
  say "  $url -> $code"
  [ "$code" = "200" ] || STATUS=1
done
if [ "$STATUS" != 0 ]; then
  say "HEALTH CHECK FAILED. Roll back with: $HERE/rollback.sh $ROLLBACK_TAG"
  exit 2
fi
say "done. Roll back any time with: $HERE/rollback.sh $ROLLBACK_TAG"
