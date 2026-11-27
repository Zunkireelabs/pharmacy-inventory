#!/usr/bin/env bash
# Nexa backups. Usage: backup-nexa.sh db|data|all
#   db   : pg_dump -Fc --schema=public (cron: every 6h)  -> RPO up to 6h
#   data : tar of the data volume EXCLUDING static/ (cron: nightly)
# Retention: RETENTION_DAYS (default 7). Safe to re-run.
# Off-site copy is intentionally NOT configured yet: with OFFSITE_TARGET unset this
# logs a WARNING on every run (never a silent success).
set -euo pipefail
# Backups hold all pharmacy data and secret_key.txt: owner-only access.
umask 077

PG_CONTAINER="${PG_CONTAINER:-pg-shared}"
PG_USER="${PG_USER:-nexa_admin}"   # superuser, ops only
PG_DB="${PG_DB:-nexa_nexa}"
DATA_VOLUME="${DATA_VOLUME:-nexa-inventory_nexa_data}"
BACKUP_DIR="${BACKUP_DIR:-/root/backups/nexa}"
RETENTION_DAYS="${RETENTION_DAYS:-7}"
MIN_TABLES="${MIN_TABLES:-50}"          # sanity floor for a real Nexa/InvenTree dump
OFFSITE_TARGET="${OFFSITE_TARGET:-}"   # rsync destination, e.g. user@host:/backups/nexa
LOG_FILE="${LOG_FILE:-$BACKUP_DIR/backup.log}"

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$LOG_FILE" >&2; }
ts="$(date -u +%Y%m%dT%H%M%SZ)"

# Remove our own partial files if any step fails (set -e) or we are interrupted.
TMP_FILES=()
cleanup() { [ ${#TMP_FILES[@]} -eq 0 ] || rm -f "${TMP_FILES[@]}"; }
trap cleanup EXIT

offsite() {
  if [ -z "$OFFSITE_TARGET" ]; then
    log "WARNING off-site copy NOT configured (OFFSITE_TARGET unset): $1 exists only on this host"
    return 0
  fi
  # NOTE: not encrypted yet; encryption must be added before pointing this at a real host.
  if rsync -a "$1" "$OFFSITE_TARGET/"; then
    touch "$BACKUP_DIR/.offsite-last-ok"
    log "OK off-site copy of $1 to $OFFSITE_TARGET"
  else
    log "ERROR off-site copy failed for $1"
    return 1
  fi
}

backup_db() {
  local out="$BACKUP_DIR/db-$ts.dump"
  TMP_FILES+=("$out.tmp")
  docker exec "$PG_CONTAINER" pg_dump -U "$PG_USER" -d "$PG_DB" -Fc --schema=public --no-owner --no-acl > "$out.tmp"
  # must be a readable archive that really contains the application schema (InvenTree has
  # hundreds of tables), else an empty or wrong database would count as a good backup
  local toc ntables
  if ! toc="$(docker exec -i "$PG_CONTAINER" pg_restore -l < "$out.tmp")"; then
    log "ERROR db dump unreadable"; exit 1
  fi
  ntables="$(printf '%s\n' "$toc" | grep -c ' TABLE public ' || true)"
  if [ "$ntables" -lt "$MIN_TABLES" ]; then
    log "ERROR db dump has only $ntables tables (< MIN_TABLES=$MIN_TABLES): refusing to keep it"; exit 1
  fi
  mv "$out.tmp" "$out"; chmod 600 "$out"
  log "OK db backup $out ($(wc -c < "$out") bytes)"
  offsite "$out"
}

backup_data() {
  local out="$BACKUP_DIR/data-$ts.tar.gz"
  TMP_FILES+=("$out.tmp")
  docker run --rm -v "$DATA_VOLUME":/data:ro -v "$BACKUP_DIR":/backup alpine \
    tar czf "/backup/data-$ts.tar.gz.tmp" --exclude=./static -C /data .
  mv "$out.tmp" "$out"; chmod 600 "$out"
  log "OK data backup $out ($(wc -c < "$out") bytes)"
  offsite "$out"
}

prune() {
  find "$BACKUP_DIR" -maxdepth 1 -type f \( -name 'db-*.dump' -o -name 'data-*.tar.gz' \) \
    -mtime +"$RETENTION_DAYS" -print -delete | while read -r f; do log "pruned $f"; done
  # stale partial files from a crashed run (older than 1 day)
  find "$BACKUP_DIR" -maxdepth 1 -type f -name '*.tmp' -mtime +1 -print -delete \
    | while read -r f; do log "pruned stale tmp $f"; done
}

case "${1:-}" in
  db) backup_db ;;
  data) backup_data ;;
  all) backup_db; backup_data ;;
  *) echo "usage: $0 db|data|all" >&2; exit 2 ;;
esac
prune
