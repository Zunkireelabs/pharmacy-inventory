#!/usr/bin/env bash
# Restore a db dump (default: newest) into a scratch database OWNED BY THE NON-SUPERUSER
# app role (the same situation as production) and compare exact row counts per public
# table and sequence positions with the live DB. Exit 0 only if all match. Drops the
# scratch DB afterwards. Usage: restore-test.sh [dump-file]
# RESTORE_EXIT_ON_ERROR=1 (default) aborts on the first restore error; set 0 only to
# inspect which errors occur (they are then printed, never hidden).
# Writes between the dump and the test show up as diffs: run it right after a backup.
set -euo pipefail
PG_CONTAINER="${PG_CONTAINER:-pg-shared}"
PG_USER="${PG_USER:-nexa_admin}"      # superuser: creates/drops the scratch DB, reads counts
APP_USER="${APP_USER:-nexa_app}"       # non-superuser: performs the restore
PG_DB="${PG_DB:-nexa_nexa}"
RESTORE_EXIT_ON_ERROR="${RESTORE_EXIT_ON_ERROR:-1}"
BACKUP_DIR="${BACKUP_DIR:-/root/backups/nexa}"
SCRATCH="${SCRATCH_DB:-nexa_restore_test}"
# shellcheck disable=SC2012  # our own timestamped names, no odd characters
DUMP="${1:-$(ls -1t "$BACKUP_DIR"/db-*.dump | head -1)}"
psql_() { docker exec -i "$PG_CONTAINER" psql -U "$PG_USER" -v ON_ERROR_STOP=1 -qAt "$@"; }

counts() {  # exact count(*) for every public table, sorted
  local db="$1" t
  for t in $(psql_ -d "$db" -c "select tablename from pg_tables where schemaname='public' order by 1"); do
    echo "$t $(psql_ -d "$db" -c "select count(*) from public.\"$t\"")"
  done
}
seqs() {  # last_value of every public sequence
  psql_ -d "$1" -c "select sequencename||' '||coalesce(last_value::text,'null') from pg_sequences where schemaname='public' order by 1"
}

trap 'psql_ -d postgres -c "drop database if exists $SCRATCH" >/dev/null 2>&1 || true' EXIT
psql_ -d postgres -c "drop database if exists $SCRATCH" >/dev/null
psql_ -d postgres -c "create database $SCRATCH owner $APP_USER" >/dev/null
echo "restoring $DUMP into $SCRATCH as non-superuser $APP_USER"
flags=(--no-owner --no-acl)
[ "$RESTORE_EXIT_ON_ERROR" = "1" ] && flags+=(--exit-on-error)
# A `pg_dump --schema=public` archive contains "CREATE SCHEMA public", which always fails in a
# fresh database (public already exists). Leave exactly that one entry out of the restore list
# instead of tolerating errors. Any OTHER error still aborts (with --exit-on-error) or is printed.
docker exec -i "$PG_CONTAINER" sh -c 'cat > /tmp/restore-test.dump' < "$DUMP"
trap 'docker exec "$PG_CONTAINER" rm -f /tmp/restore-test.dump /tmp/restore-test.list >/dev/null 2>&1 || true; psql_ -d postgres -c "drop database if exists $SCRATCH" >/dev/null 2>&1 || true' EXIT
docker exec "$PG_CONTAINER" sh -c "pg_restore -l /tmp/restore-test.dump | grep -v ' SCHEMA - public ' > /tmp/restore-test.list"
docker exec "$PG_CONTAINER" pg_restore -U "$APP_USER" -d "$SCRATCH" "${flags[@]}" -L /tmp/restore-test.list /tmp/restore-test.dump

live="$(counts "$PG_DB")";  rest="$(counts "$SCRATCH")"
lseq="$(seqs "$PG_DB")";    rseq="$(seqs "$SCRATCH")"
ntab="$(printf '%s\n' "$live" | wc -l | tr -d ' ')"
if [ "$live" = "$rest" ] && [ "$lseq" = "$rseq" ]; then
  echo "RESTORE TEST PASS: $ntab tables identical row counts, sequences identical"
else
  echo "RESTORE TEST FAIL (live vs restored)"
  diff <(printf '%s\n' "$live") <(printf '%s\n' "$rest") || true
  diff <(printf '%s\n' "$lseq") <(printf '%s\n' "$rseq") || true
  exit 1
fi
