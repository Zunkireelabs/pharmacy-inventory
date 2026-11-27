# Deploying Nexa Inventory

Domain: `nexa-inventory.zunkireelabs.com` -> server `169.58.62.143` (DNS A record already set).

Flow: GitHub Actions builds `inventree-src/Dockerfile.prod` into
`ghcr.io/zunkireelabs/pharmacy-inventory`, SSHes to the server, pulls it and starts it
behind Traefik (automatic HTTPS). The database is the local Postgres container `pg-shared`
(moving from the hosted Supabase project `nexa`: see section 6, DRAFT until cutover is done).

## 1. Server prerequisites (once)
- Docker + Docker Compose plugin installed.
- Traefik running with Let's Encrypt, entrypoints `web` and `websecure`, cert resolver
  named `letsencrypt`, on a Docker network named `hosting` (create it with
  `docker network create hosting` if missing). `docker-compose.prod.yml` expects exactly this.
- Ports 80 and 443 open (they are).
- The repo cloned at `/root/devprojects/nexa-inventory`
  (`git clone https://github.com/Zunkireelabs/pharmacy-inventory.git /root/devprojects/nexa-inventory`).

## 2. Runtime settings: `/root/devprojects/nexa-inventory/.env.local` (never committed)
Copy `.env.example` and fill in:
- `INVENTREE_SITE_URL=https://nexa-inventory.zunkireelabs.com`
- Supabase **Session pooler** (not the direct host - servers usually lack IPv6):
  `INVENTREE_DB_HOST=<pooler host from Supabase: Connect > Session pooler>`,
  `INVENTREE_DB_PORT=5432`, `INVENTREE_DB_USER=postgres.gipnvqfyvqozdomvqcii`,
  `INVENTREE_DB_PASSWORD=<database password>`, `INVENTREE_DB_NAME=postgres`.
- `INVENTREE_AUTO_UPDATE=True` (applies new migrations on start).
- `INVENTREE_PLUGINS_ENABLED=True` (already in the example).

## 3. GitHub secrets (repo Settings > Secrets and variables > Actions)
`VPS_HOST` (169.58.62.143), `VPS_USER` (e.g. root), `VPS_SSH_KEY` (private key that can log in).
Create an environment named `production` if the workflow asks for it.

## 4. First deploy
Actions > "Deploy to Production" > Run workflow (it is manual until you restore the
`push: branches: [main]` trigger at the top of `.github/workflows/deploy.yml`).
Then check `https://nexa-inventory.zunkireelabs.com/api/system/health/` returns 200.

## 5. After the first start
- The Supabase database already holds the plugin settings, currency (NPR), demo
  medicines and pharmacy header, because it is the same database used in development.
- Create the client accounts (owner, pharmacist) and remove the development `admin`.
- Before real use: move Supabase from Free to Pro (Free pauses after inactivity, no backups).

## 6. DRAFT: cutover and rollback (hosted Supabase -> local `pg-shared`)
Not yet executed. Needs the owner's explicit go and an announced 10-20 minute window.
The image defaults to a pinned digest in `docker-compose.prod.yml` (the build of commit
`f002870`, tag `main-f00287079e72667c6aed14562aa6ab8ab484bbf9`), overridable with `NEXA_IMAGE`.
`deploy.yml` is `workflow_dispatch`-only, so nothing deploys automatically. Until Stage 2
rewrites it to export `NEXA_IMAGE=...:main-<sha>`, a manual "Deploy to Production" run will NOT
update the code and must not be used for releases. Release by hand on the VPS:
`NEXA_IMAGE=ghcr.io/zunkireelabs/pharmacy-inventory:main-<sha> docker compose -f docker-compose.prod.yml up -d`.

Prerequisites: `.env.pg` exists next to the compose file (chmod 600; see `.env.example`: superuser
`nexa_admin` for ops, and `NEXA_APP_PASSWORD`, which must equal `INVENTREE_DB_PASSWORD`; the app
connects as the non-superuser `nexa_app`, created by `scripts/pg-init` on the first start of an empty volume); volume `nexa-inventory_nexa_data` exists (it already does on the VPS);
backups cron installed (`scripts/ops/README.md`); a full safety dump of the hosted DB saved as a file.

Cutover:
1. `cp -p .env.local .env.local.hosted-backup && chmod 600 .env.local .env.local.hosted-backup .env.pg`
   (this copy IS the rollback; all three files hold passwords).
2. `docker compose -f docker-compose.maintenance.yml up -d` (nginx answering HTTP 503 for the
   same Host, Traefik priority 1000), then `docker stop nexa-app-prod nexa-worker-prod` (writes frozen).
   Verify: `curl -si https://nexa-inventory.zunkireelabs.com/ | head -1` shows 503.
3. Start only the database: `docker compose -f docker-compose.prod.yml up -d pg-shared`.
4. From a `postgres:17` container: `pg_dump --schema=public --no-owner --no-acl -Fc` the hosted DB
   (settings from `.env.local.hosted-backup`), then restore into `nexa_nexa` as `nexa_app` with `--no-owner --no-acl --exit-on-error`.
   A `--schema=public` dump contains `CREATE SCHEMA public`, which fails in any fresh database, so
   leave exactly that entry out: `pg_restore -l dump | grep -v ' SCHEMA - public ' > list` and restore
   with `-L list` (this is what `scripts/ops/restore-test.sh` does, proven with zero tolerated errors).
5. Compare exact row counts per table and sequences with the hosted DB. Stop if anything differs.
6. Edit `.env.local` to the local template in `.env.example` (host `pg-shared`, user `nexa`,
   name `nexa_nexa`, `sslmode` disable), then `docker compose -f docker-compose.prod.yml up -d`.
7. Read-only smoke test (login, stock, bill print, expiry report) on the app BEFORE reopening, then
   `docker compose -f docker-compose.maintenance.yml down` to remove the 503 page.

Rollback:
- Before reopening to users: `cp .env.local.hosted-backup .env.local` and restart app + worker.
  No data is lost; hosted Supabase was never written to.
- After real sales exist on the new DB: roll-forward only (restore from `/root/backups/nexa`).
  Keep hosted Supabase untouched as the pre-cutover snapshot for about 7 days; old containers
  stay stopped, not deleted, until then.
