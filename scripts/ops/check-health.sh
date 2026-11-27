#!/usr/bin/env bash
# Cron every 5-10 min. Appends ALERT lines to LOG_FILE (and exits 1) when:
#  - nexa-worker-prod / nexa-app-prod / pg-shared is not healthy/running
#  - newest db dump is older than DB_BACKUP_MAX_AGE_H (default 8h; schedule is 6h)
#  - the filesystem holding the Postgres volume is above PG_DISK_MAX_PCT (default 80)
#  - off-site copy older than OFFSITE_MAX_AGE_H (default 30) ONLY when OFFSITE_TARGET is
#    set, so the intentionally unconfigured off-site never false-fires.
# Notification channel (mail/Telegram/...) is undecided: this only writes the log.
set -uo pipefail
BACKUP_DIR="${BACKUP_DIR:-/root/backups/nexa}"
LOG_FILE="${LOG_FILE:-/home/vps-management/logs/nexa-health.log}"
DB_BACKUP_MAX_AGE_H="${DB_BACKUP_MAX_AGE_H:-8}"
OFFSITE_MAX_AGE_H="${OFFSITE_MAX_AGE_H:-30}"
PG_DISK_MAX_PCT="${PG_DISK_MAX_PCT:-80}"
OFFSITE_TARGET="${OFFSITE_TARGET:-}"
PG_VOLUME_PATH="${PG_VOLUME_PATH:-/var/lib/docker}"   # filesystem holding the pg volume
CONTAINERS="${CONTAINERS:-nexa-worker-prod nexa-app-prod pg-shared}"
rc=0
mkdir -p "$(dirname "$LOG_FILE")"
alert() { printf '%s ALERT %s\n' "$(date -u +%FT%TZ)" "$*" >> "$LOG_FILE"; echo "ALERT $*" >&2; rc=1; }
age_h() { echo $(( ( $(date +%s) - $(stat -c %Y "$1" 2>/dev/null || stat -f %m "$1") ) / 3600 )); }

for c in $CONTAINERS; do
  st="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$c" 2>/dev/null || echo missing)"
  case "$st" in healthy|running) ;; *) alert "container $c status=$st" ;; esac
done

# shellcheck disable=SC2012  # our own timestamped names, no odd characters
newest="$(ls -1t "$BACKUP_DIR"/db-*.dump 2>/dev/null | head -1 || true)"
if [ -z "$newest" ]; then
  alert "no db backup found in $BACKUP_DIR"
elif [ "$(age_h "$newest")" -gt "$DB_BACKUP_MAX_AGE_H" ]; then
  alert "newest db backup is $(age_h "$newest")h old ($newest)"
fi

if [ -n "$OFFSITE_TARGET" ]; then
  m="$BACKUP_DIR/.offsite-last-ok"
  if [ ! -e "$m" ]; then alert "off-site copy never succeeded"
  elif [ "$(age_h "$m")" -gt "$OFFSITE_MAX_AGE_H" ]; then alert "off-site copy stale ($(age_h "$m")h)"; fi
fi

pct="$(df -P "$PG_VOLUME_PATH" | awk 'NR==2{gsub("%","",$5);print $5}')"
if [ "${pct:-0}" -gt "$PG_DISK_MAX_PCT" ]; then
  alert "disk holding postgres volume at ${pct}% (> ${PG_DISK_MAX_PCT}%)"
fi
exit $rc
