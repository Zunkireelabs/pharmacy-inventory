# scripts/ops - backups and health checks for Nexa (pg-shared)

Nothing here is installed automatically. Apply on the VPS by hand, as root, after cutover
(see docs/nexa/DEPLOY.md section 6). All scripts are bash, read config from environment
variables with the defaults below, and never contain secrets.

| script | what it does |
|---|---|
| `backup-nexa.sh db` | `pg_dump -Fc --schema=public --no-owner --no-acl` of `nexa_nexa`, verifies the archive with `pg_restore -l`, retention 7 days |
| `backup-nexa.sh data` | `tar.gz` of volume `nexa-inventory_nexa_data` excluding `static/` (regenerable, 400+ MB) |
| `restore-test.sh [dump]` | restores a dump into scratch DB `nexa_restore_test` owned by non-superuser `nexa_app`, compares exact row counts and sequences with live, drops the scratch DB |
| `check-health.sh` | logs `ALERT` lines for unhealthy containers, stale db backup, disk > 80%, stale off-site copy (only if configured) |

Backups are owner-only: `umask 077`, directory `chmod 700`, files `chmod 600` (they contain
all pharmacy data and `secret_key.txt`).

## Install cron (root crontab, `crontab -e`)
```
# db backup every 6h (RPO up to 6h), nightly data backup, health every 10 min, weekly restore test
15 */6 * * *  /root/devprojects/nexa-inventory/scripts/ops/backup-nexa.sh db   >> /root/backups/nexa/cron.log 2>&1
30 2 * * *    /root/devprojects/nexa-inventory/scripts/ops/backup-nexa.sh data >> /root/backups/nexa/cron.log 2>&1
*/10 * * * *  /root/devprojects/nexa-inventory/scripts/ops/check-health.sh
45 3 * * 0    /root/devprojects/nexa-inventory/scripts/ops/restore-test.sh     >> /root/backups/nexa/restore-test.log 2>&1
```
`restore-test.sh` compares against the LIVE DB, so run it right after a backup; writes in between
show up as diffs (an expected false alarm on a busy day, not data loss). Test it after the first
backup, and read `backup.log` for the off-site WARNING lines.

## Environment variables
- backup-nexa.sh: `PG_CONTAINER` (pg-shared), `PG_USER` (nexa_admin), `PG_DB` (nexa_nexa),
  `DATA_VOLUME` (nexa-inventory_nexa_data), `BACKUP_DIR` (/root/backups/nexa, must be absolute),
  `RETENTION_DAYS` (7), `OFFSITE_TARGET` (unset), `LOG_FILE`.
- restore-test.sh: `PG_CONTAINER`, `PG_USER`, `APP_USER` (nexa_app), `PG_DB`, `BACKUP_DIR`,
  `SCRATCH_DB` (nexa_restore_test), `RESTORE_EXIT_ON_ERROR` (1).
- check-health.sh: `BACKUP_DIR`, `LOG_FILE` (/home/vps-management/logs/nexa-health.log),
  `DB_BACKUP_MAX_AGE_H` (8), `OFFSITE_MAX_AGE_H` (30), `PG_DISK_MAX_PCT` (80), `PG_VOLUME_PATH`
  (/var/lib/docker), `CONTAINERS`, `OFFSITE_TARGET`.

## Off-site copies are intentionally NOT configured yet
The owner chose no off-site target for now. With `OFFSITE_TARGET` unset, every backup run logs
`WARNING off-site copy NOT configured`, and the stale-off-site alert is skipped. The only copies
are on the same host, so a lost VPS disk loses the data AND the backups. When a target exists:
set `OFFSITE_TARGET` (rsync destination) in the cron environment, and add encryption first (the
stub copies unencrypted).

## Notifications
`check-health.sh` only writes to its log file. The notification channel (mail, Telegram, ...) is
not decided; until it is, someone has to read the log.

## Memory limits
`container-mem-limits.conf.proposed` holds proposed lines for `/home/vps-management/container-mem-limits.conf`.
Its format is UNVERIFIED (that file is on the VPS). To apply: open the real file, copy the format of an
existing line, add the `pg-shared` line (it must equal `mem_limit` in docker-compose.prod.yml), and leave the
app and worker lines out until they are re-measured as described in the proposal.
