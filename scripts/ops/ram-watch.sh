#!/usr/bin/env bash
# STATUS: UNTESTED. This RAM guard has NOT been run against a running stack yet (written while the
# local Docker stack could not be rebuilt: Mac disk full). Only `bash -n` and shellcheck have been run.
# Remove this banner in the commit that adds its test evidence.
# RAM guard for the cutover: while a container starts up, poll available memory and stop that
# container if it drops below the abort line. Usage: ram-watch.sh [duration_seconds]
#   ABORT_BELOW_MB   (300)  stop the container when available RAM is below this
#   CONTAINER        (nexa-worker-prod)
#   INTERVAL         (5)    seconds between samples
#   DURATION         (600)  how long to watch (or the first argument)
#   MEM_AVAILABLE_CMD       command printing available MB as one integer
#                           (default: free -m, column "available"; override only for testing)
# Exit codes: 0 watched the whole time without breach, 1 breach (container stopped),
# 3 could not read memory (fail loudly, container NOT stopped).
set -uo pipefail
ABORT_BELOW_MB="${ABORT_BELOW_MB:-300}"
CONTAINER="${CONTAINER:-nexa-worker-prod}"
INTERVAL="${INTERVAL:-5}"
DURATION="${1:-${DURATION:-600}}"
# shellcheck disable=SC2016  # the awk program is passed as text to bash -c, so $7 must NOT expand here
MEM_AVAILABLE_CMD="${MEM_AVAILABLE_CMD:-free -m | awk '/Mem:/{print \$7}'}"

end=$(( $(date +%s) + DURATION ))
min=""
samples=0
while [ "$(date +%s)" -lt "$end" ]; do
  avail="$(bash -c "$MEM_AVAILABLE_CMD" 2>/dev/null | head -1)"
  case "$avail" in
    '' | *[!0-9]*) echo "ERROR cannot read available memory (got '$avail'); $CONTAINER NOT stopped" >&2; exit 3 ;;
  esac
  samples=$((samples + 1))
  if [ -z "$min" ] || [ "$avail" -lt "$min" ]; then min="$avail"; fi
  if [ "$avail" -lt "$ABORT_BELOW_MB" ]; then
    echo "ABORT available=${avail}MB < ${ABORT_BELOW_MB}MB after ${samples} samples: stopping $CONTAINER"
    docker stop "$CONTAINER" >/dev/null && echo "stopped $CONTAINER"
    exit 1
  fi
  sleep "$INTERVAL"
done
echo "OK watched ${DURATION}s, ${samples} samples, minimum available ${min}MB (abort line ${ABORT_BELOW_MB}MB)"
