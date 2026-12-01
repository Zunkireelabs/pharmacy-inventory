# scripts/ops - backups and health checks for Nexa (pg-shared)

Nothing here is installed automatically. Apply on the VPS by hand, as root, after cutover
(see docs/nexa/DEPLOY.md section 6). All scripts are bash, read config from environment
variables with the defaults below, and never contain secrets.

| script | what it does |
|---|---|
| `backup-nexa.sh db` | `pg_dump -Fc --schema=public --no-owner --no-acl` of `nexa_nexa`, verifies the archive with `pg_restore -l`, retention 7 days |
| `backup-nexa.sh data` | `tar.gz` of volume `nexa-inventory_nexa_data` excluding `static/` (regenerable, 400+ MB) |
| `restore-test.sh [dump]` | restores a dump into scratch DB `nexa_restore_test` owned by non-superuser `nexa_app`, compares exact row counts and sequences with live, drops the scratch DB |
| `snap.sql` | Read-only structural snapshot (exact row counts per public table, sequences, index/constraint counts, extensions) for the hosted-vs-new comparison; proven on hosted and on a rehearsal Postgres |
| `smoke-test.sh` | Tested 2026-12-01 (11/11 pass on the VPS). Read-only cutover smoke test through the Docker network: health, 0 pending migrations, counts vs `EXPECT_PARTS/EXPECT_STOCK_ITEMS/EXPECT_BILLS`, a bill-detail print payload, the expiry report, worker heartbeat |
| `ram-watch.sh` | Tested 2026-12-01 (normal, breach and error paths). Polls available RAM during the worker start and stops the container below `ABORT_BELOW_MB` (default 300) |
| `check-health.sh` | logs `ALERT` lines for unhealthy containers, stale db backup, disk > 80%, stale off-site copy (only if configured) |

Backups are owner-only: `umask 077`, directory `chmod 700`, files `chmod 600` (they contain
all pharmacy data and `secret_key.txt`).

## Install cron (root crontab, `crontab -e`)
The VPS already runs crm-backup.sh at 02:30 and otel-backup.sh at 02:45 (UTC), and prune-images.sh at
04:37 and 16:37, so the nightly data backup is placed at 03:20 to avoid piling onto those.

```
# db backup every 6h (RPO up to 6h), nightly data backup, health every 10 min, weekly restore test
15 */6 * * *  /root/devprojects/nexa-inventory/scripts/ops/backup-nexa.sh db   >> /root/backups/nexa/cron.log 2>&1
20 3 * * *    /root/devprojects/nexa-inventory/scripts/ops/backup-nexa.sh data >> /root/backups/nexa/cron.log 2>&1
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
Its format is VERIFIED against the real file on the VPS (`<container-name>  <limit>`). enforce-mem-limits.sh
ignores containers that are not named in the conf, and re-applies the conf value to named ones, so every value
must equal `mem_limit` in docker-compose.prod.yml. To apply at cutover: append the block to the real file (back
it up first, as the existing .bak-YYYY-MM-DD files show).
