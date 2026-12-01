#!/usr/bin/env bash
# Runs ON THE VPS from the exact commit delivered to /root/cutover/$SHA (see .github/workflows/deploy.yml).
#
#   SHA=<full sha> IMAGE_REF=ghcr.io/<owner>/<image>@sha256:<digest> deploy-remote.sh   (GHCR token on stdin)
#
# Order: preflight (abort, nothing changed) -> pull image -> backup -> counts -> up -d -> wait healthy
#        -> smoke test -> prune. Any failure AFTER the containers are touched rolls back to the
#        previous image reference, then exits 1 so the workflow shows red.
# An image rollback does NOT undo database migrations: the backup taken here is the recovery for that.
set -euo pipefail

: "${SHA:?SHA required}" "${IMAGE_REF:?IMAGE_REF required}"
case "$SHA" in *[!0-9a-f]*|"") echo "SHA must be lowercase hex" >&2; exit 2;; esac

LIVE="${LIVE:-/root/devprojects/nexa-inventory}"   # only .env.local / .env.pg are read from here
CUT="/root/cutover/$SHA"
DC="docker compose -p nexa-inventory -f $CUT/docker-compose.prod.yml"
MIN_AVAIL_MB="${MIN_AVAIL_MB:-300}"
MAX_DISK_PCT="${MAX_DISK_PCT:-85}"
HEALTHY_WAIT_S="${HEALTHY_WAIT_S:-300}"
PG_CONTAINER="${PG_CONTAINER:-pg-shared}"
PG_USER="${PG_USER:-nexa_admin}"
PG_DB="${PG_DB:-nexa_nexa}"
APP=nexa-app-prod
WORKER=nexa-worker-prod

log() { printf '%s deploy %s\n' "$(date -u +%FT%TZ)" "$*"; }
CHANGED=0
PREV_IMAGE=""

wait_healthy() {  # $1 = container, $2 = seconds
  local c="$1" end=$((SECONDS + $2)) st
  while [ "$SECONDS" -lt "$end" ]; do
    st=$(docker inspect --format '{{.State.Health.Status}}' "$c" 2>/dev/null || echo unknown)
    [ "$st" = healthy ] && return 0
    sleep 5
  done
  return 1
}

rollback() {
  log "ROLLBACK to $PREV_IMAGE (migrations, if any ran, are NOT undone: restore from the backup)"
  printf 'NEXA_IMAGE=%s\n' "$PREV_IMAGE" > "$CUT/.env"
  $DC up -d --no-deps "$APP" "$WORKER" || log "rollback: compose up failed"
  if wait_healthy "$APP" 180; then log "rollback: $APP healthy on previous image"
  else log "rollback: $APP NOT healthy, manual action needed"; docker logs "$APP" --tail 50 || true; fi
}

on_err() {
  local rc=$?
  trap - ERR
  log "FAILED (exit $rc)"
  if [ "$CHANGED" = 1 ] && [ -n "$PREV_IMAGE" ]; then rollback; else log "nothing was changed on the running stack"; fi
  exit 1
}
trap on_err ERR

# --- 0. preflight (read-only) ---------------------------------------------------------
[ -d "$CUT" ] && [ -f "$CUT/docker-compose.prod.yml" ] || { log "commit not delivered: $CUT"; exit 1; }
avail=$(free -m | awk '/^Mem:/{print $7}')
[ "$avail" -ge "$MIN_AVAIL_MB" ] || { log "ABORT: only ${avail} MB available (< $MIN_AVAIL_MB)"; exit 1; }
disk=$(df --output=pcent / | tail -1 | tr -dc '0-9')
[ "$disk" -le "$MAX_DISK_PCT" ] || { log "ABORT: disk ${disk}% used (> $MAX_DISK_PCT)"; exit 1; }
[ "$(docker inspect --format '{{.State.Health.Status}}' "$APP")" = healthy ] || { log "ABORT: $APP is not healthy before the deploy"; exit 1; }
PREV_IMAGE=$(docker inspect --format '{{.Config.Image}}' "$APP")
log "preflight ok: ${avail} MB available, disk ${disk}%, previous image $PREV_IMAGE"

# --- 1. env files, image, backup (still nothing changed on the running stack) ---------
[ -f "$LIVE/.env.local" ] && [ -f "$LIVE/.env.pg" ] || { log "ABORT: $LIVE/.env.local or .env.pg missing"; exit 1; }
ln -sfn "$LIVE/.env.local" "$CUT/.env.local"
ln -sfn "$LIVE/.env.pg" "$CUT/.env.pg"
printf 'NEXA_IMAGE=%s\n' "$IMAGE_REF" > "$CUT/.env"

registry="${IMAGE_REF%%/*}"
IFS= read -r ghcr_token || true
if [ -n "${ghcr_token:-}" ]; then
  printf '%s' "$ghcr_token" | docker login "$registry" -u "${GHCR_USER:-github-actions}" --password-stdin >/dev/null
fi
unset ghcr_token
docker pull "$IMAGE_REF" >/dev/null
log "image pulled: $IMAGE_REF"

"$CUT/scripts/ops/backup-nexa.sh" db
log "db backup ok"

count() { docker exec "$PG_CONTAINER" psql -U "$PG_USER" -d "$PG_DB" -qAt -c "select count(*) from $1"; }
EXPECT_PARTS=$(count part_part)
EXPECT_STOCK_ITEMS=$(count stock_stockitem)
EXPECT_BILLS=$(count nexa_inventory_salebill)
export EXPECT_PARTS EXPECT_STOCK_ITEMS EXPECT_BILLS
log "counts before: parts=$EXPECT_PARTS stock=$EXPECT_STOCK_ITEMS bills=$EXPECT_BILLS"

# --- 2. deploy (from here a failure rolls back) ----------------------------------------
CHANGED=1
$DC up -d
wait_healthy "$APP" "$HEALTHY_WAIT_S" || { docker logs "$APP" --tail 50 || true; false; }
log "$APP healthy"
for _ in $(seq 1 12); do   # the worker starts only after the app is healthy
  [ "$(docker inspect --format '{{.State.Running}}' "$WORKER" 2>/dev/null)" = true ] && break
  sleep 5
done
sleep 10   # let the worker settle before the smoke test inspects it

# --- 3. smoke test ---------------------------------------------------------------------
"$CUT/scripts/ops/smoke-test.sh"
log "smoke test passed"

# --- 4. deploy succeeded: nothing below may trigger a rollback
CHANGED=0
# point the stable ops path (used by cron) at this commit
ln -sfn "$CUT/scripts/ops" "${OPS_LINK:-/root/nexa-ops}"
log "ops link -> $CUT/scripts/ops"
# prune old delivered commits: keep the 3 newest, never the current one
find /root/cutover -mindepth 1 -maxdepth 1 -type d -regextype posix-extended -regex '.*/[0-9a-f]{40}' -printf '%T@ %p\n' \
  | sort -rn | awk 'NR>3{print $2}' | while read -r d; do
      [ "$d" = "$CUT" ] && continue
      log "prune $d"; rm -rf -- "$d"
    done
log "DONE $SHA"
