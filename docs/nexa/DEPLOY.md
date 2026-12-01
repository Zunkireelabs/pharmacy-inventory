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
A push to main deploys automatically (section 7), or run it by hand: Actions > "Deploy to Production" > Run workflow.
Then check `https://nexa-inventory.zunkireelabs.com/api/system/health/` returns 200.

## 5. After the first start
- The Supabase database already holds the plugin settings, currency (NPR), demo
  medicines and pharmacy header, because it is the same database used in development.
- Create the client accounts (owner, pharmacist) and remove the development `admin`.
- Before real use: move Supabase from Free to Pro (Free pauses after inactivity, no backups).

## 6. Cutover pack: hosted Supabase -> local `pg-shared` (same domain, same containers, same image)
Goal: nothing changes for users except where the database lives. Changes in this branch versus the live setup:
the database host (Supabase pooler -> `pg-shared`), memory ceilings (app 768m, worker 512m, cache 128m, pg 384m), a
`pg-shared` container, the stale-queue purge, and `INVENTREE_AUTO_UPDATE=False` on the worker (the app migrates). The
image is the live pinned digest (no Dockerfile/src/plugin change; `git diff f002870..HEAD` shows compose, scripts, env, docs only).
Deliberately NOT in this cutover: `INVENTREE_BACKGROUND_WORKERS` (image default stays) and DB keepalive/timeout options
(never tested against a real Postgres).

### Delivery: an exact commit, never a working tree
On the Mac the tree must be clean (`git status --short` empty). Then:
```
SHA=<full sha>   # recorded in the go message
git archive $SHA | ssh kangchenjunga "mkdir -p /root/cutover/$SHA && tar -x -C /root/cutover/$SHA"
```
On the VPS, compose runs from `/root/cutover/$SHA` with the project name fixed, so volumes, network and container names are
the live ones; the live env files stay the single source (symlinked), and nothing is checked out or pulled in
`/root/devprojects/nexa-inventory`:
```
SHA=<full sha>; LIVE=/root/devprojects/nexa-inventory; CUT=/root/cutover/$SHA
DC="docker compose -p nexa-inventory -f $CUT/docker-compose.prod.yml"
ln -s $LIVE/.env.local $CUT/.env.local; ln -s $LIVE/.env.pg $CUT/.env.pg
```
(Superseded: `deploy.yml` now deploys on push to main. This cutover is done by hand, from a branch, and must happen BEFORE the
auto-deploy workflow reaches main.) WARNING: after cutover `.env.local` points to `pg-shared`,
which the OLD compose in the live checkout does not define. Until main contains the new compose AND the live checkout has been
updated, nobody may run the "Deploy to Production" workflow or `docker compose` from the live checkout (the app would boot against a
host that does not exist). After success: merge the branch to main properly (the owner's decision), then update the live checkout.

### Credentials: created on the VPS, never printed
```
umask 077; cd $LIVE
cp -p .env.local .env.local.hosted-backup                       # the rollback copy
APP_PW=$(openssl rand -hex 24); ADMIN_PW=$(openssl rand -hex 24)
printf 'POSTGRES_USER=nexa_admin\nPOSTGRES_DB=postgres\nPOSTGRES_PASSWORD=%s\nNEXA_APP_PASSWORD=%s\n' "$ADMIN_PW" "$APP_PW" > .env.pg
grep -vE '^INVENTREE_DB_(ENGINE|NAME|HOST|PORT|USER|PASSWORD|OPTIONS)=' .env.local.hosted-backup > .env.local.new
printf 'INVENTREE_DB_ENGINE=postgresql\nINVENTREE_DB_NAME=nexa_nexa\nINVENTREE_DB_HOST=pg-shared\nINVENTREE_DB_PORT=5432\nINVENTREE_DB_USER=nexa_app\nINVENTREE_DB_PASSWORD=%s\nINVENTREE_DB_OPTIONS={"sslmode":"disable"}\n' "$APP_PW" >> .env.local.new
unset APP_PW ADMIN_PW; chmod 600 .env.pg .env.local.new .env.local.hosted-backup
diff <(cut -d= -f1 .env.local.hosted-backup | sort) <(cut -d= -f1 .env.local.new | sort) && echo "same variable names"
```
(`INVENTREE_DB_CONN_MAX_AGE` and every other variable carry over unchanged.) Also build a temporary hosted-read env from the backup
copy (`PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDATABASE`, `PGSSLMODE=require`) in `/root/cutover/hosted.env`, mode 600, passed only with
`docker run --env-file`, and shred it at the end.

### Order of operations (plan 20 min; expect 8-12). ABORT before reopening = roll back as below, at once.
0. (2 min) Preflight, read-only. `free -m` (abort under 300 MB available), `df -h /` (abort over 85%), live health 200, container IDs
   and StartedAt noted, `ls /root/cutover/$SHA` matches the sha. ABORT: nothing changed yet, just stop.
1. (2 min) Safety dump BEFORE anything is frozen: `pg_dump -Fc` of hosted to `/root/backups/nexa/hosted-precutover-<ts>.dump`
   (dir 700, file 600; postgres:17.11 container, `--env-file`). ABORT if rc is not 0 or `pg_restore -l` shows fewer than 100 `TABLE DATA`
   entries (rehearsal: 164). Nothing is changed yet.
2. (1 min) Freeze. 503 page FIRST: `docker compose -f $CUT/docker-compose.maintenance.yml up -d`; `curl -si https://nexa-inventory.zunkireelabs.com/ | head -1`
   must show 503. Then check for sales in progress (hosted, read-only): `select usename, state, count(*) from pg_stat_activity where datname=current_database() and pid<>pg_backend_pid() group by 1,2`
   and wait until no `active` nexa session remains (a bill is one transaction: it is either in the final dump or not saved).
   Then `docker stop nexa-worker-prod nexa-app-prod` (10 s grace). ABORT (rollback R0: start the app again, remove the 503 page) if the page does
   not answer 503, or a session is still `active` after 3 minutes.
3. (1 min) Take the hosted snapshot with writes frozen: `psql -qAt -f scripts/ops/snap.sql` against hosted -> `/root/cutover/hosted-snap.txt`.
   Note the three counts for the smoke test: `awk '$1=="part_part"{print $2}'`, `stock_stockitem`, `nexa_inventory_salebill`.
4. (1 min) `$DC up -d pg-shared`; wait for healthy. ABORT if not healthy in 2 minutes or `nexa_app` / `nexa_nexa` do not exist.
5. (1.5 min) Final dump and restore. `pg_dump --schema=public --no-owner --no-acl -Fc` of hosted to `/root/backups/nexa/hosted-public-<ts>.dump`; restore into
   `nexa_nexa` as `nexa_app`: `pg_restore -l dump | grep -v ' SCHEMA - public ' > list`, then `pg_restore -U nexa_app -d nexa_nexa --no-owner --no-acl --exit-on-error -L list dump`
   inside the pg-shared container; then `ANALYZE`. ABORT on any error (rehearsal: restore 2.5 s, zero errors) or a dump under 500 KB (rehearsal: 1.1 MB).
6. (0.5 min) Compare, writes frozen: `psql -qAt -f scripts/ops/snap.sql` on the new DB as `nexa_app` -> `new-snap.txt`, then
   `diff <(sed -n '/== public tables/,$p' hosted-snap.txt) <(sed -n '/== public tables/,$p' new-snap.txt) && echo IDENTICAL`.
   Every table count, sequence, index count and constraint count must be IDENTICAL, with no tolerance. ABORT on any output from diff.
7. (instant) `TRUNCATE django_q_ormq;` in the NEW database only (`docker exec pg-shared psql -U nexa_app -d nexa_nexa -c 'TRUNCATE django_q_ormq'`).
   Hosted keeps its copy. ABORT if it errors.
8. (3 min) `mv $LIVE/.env.local.new $LIVE/.env.local`; `$DC up -d` (recreates app, worker and cache; the worker starts only after the app is healthy). In a second
   terminal `$CUT/scripts/ops/ram-watch.sh 600` (stops the worker below 300 MB available). Expect `There are 0 pending migrations` in `docker logs nexa-app-prod`.
   NOTHING about this boot has been tested before this moment (no Mac or rehearsal boot), so it is a real gate. ABORT if the app is not healthy in 5 minutes,
   it logs pending migrations or a database error, or ram-watch trips (exit 1).
9. (2 min) Smoke test, still behind the 503 page:
   `EXPECT_PARTS=<n> EXPECT_STOCK_ITEMS=<n> EXPECT_BILLS=<n> $CUT/scripts/ops/smoke-test.sh` with the counts from step 3. Part, stock and bill counts must equal the
   hosted snapshot taken with writes frozen. smoke-test.sh passed 11/11 on the VPS on 2026-12-01: if it fails on its own mechanics rather than on a count, repeat its checks by hand
   (health URL through the Docker network, counts via `manage.py shell`) before deciding. ABORT on any count mismatch or any failed check.
10. (0.5 min) ROLLBACK DECISION POINT. Reopen only if steps 0-9 all passed: `docker compose -f $CUT/docker-compose.maintenance.yml down`; the public URL must return 200 and
    `docker logs` must show no database errors. After this point rollback is roll-forward only (see below).
11. After: `$CUT/scripts/ops/backup-nexa.sh all`, then `restore-test.sh`; shred `/root/cutover/hosted.env`; keep every dump; leave hosted Supabase untouched for about 7 days.

### Rollback (exact commands), valid until step 10
R0 (steps 0-3, app only stopped): `docker start nexa-app-prod nexa-worker-prod` (they were never recreated), then `docker compose -f $CUT/docker-compose.maintenance.yml down`; about 1 minute.
R1 (steps 4-10, containers possibly recreated), about 2-3 minutes:
```
$DC stop nexa-worker-prod nexa-app-prod
cp -p $LIVE/.env.local.hosted-backup $LIVE/.env.local
$DC up -d --no-deps nexa-app-prod nexa-worker-prod
# healthy? then: docker compose -f $CUT/docker-compose.maintenance.yml down ; curl the public URL (200)
docker exec nexa-app-prod printenv INVENTREE_DB_HOST      # the pooler host, not pg-shared
```
Hosted Supabase was never written to, so no data is lost. After reopening (step 10) and once any real sale exists on the new database, rolling back to hosted
would lose that sale: from then on only roll forward (fix on `pg-shared`, restore from `/root/backups/nexa`).

### Notice for the shop (optional: the owner says nobody is using the system right now)
English: "Nexa Inventory will be unavailable for about 10-20 minutes for maintenance. Please do not enter sales during this time."
Nepali: "नेक्सा इन्भेन्टरी मर्मतका लागि करिब १०-२० मिनेट बन्द रहनेछ। कृपया यस अवधिमा बिक्री प्रविष्ट नगर्नुहोस्।"

## 7. Pushing straight to the VPS (pre-launch)
While production doubles as the test environment (test purchases only, nobody else using it), follow this on every push:

1. Build the image in GitHub Actions (`.github/workflows/deploy.yml` builds and pushes to ghcr.io). The VPS only pulls and restarts. Never build the frontend or image on the VPS: the containers are memory-capped and it will run out of RAM.
2. Deliver an exact commit, never a working tree (section 6).
3. Run `scripts/ops/backup-nexa.sh db` immediately before each deploy. The app runs migrations on start (`INVENTREE_AUTO_UPDATE=True`), and redeploying the old image does not undo a migration.
4. Check `free -m` before and after the deploy. Use the abort criteria and rollback commands from section 6.
5. Tag test purchases (a known test supplier, product or note) so they can be found and removed before real use.
6. Run the plugin tests in CI, not on a laptop (they need a Postgres that can create a temporary database).
7. Backups are on the same host only (no off-site target yet). `smoke-test.sh` and `ram-watch.sh` were run on the VPS on 2026-12-01 and work, but they only check what they check: they do not replace a fresh backup.
8. Once real stock and sales go in, stop using production for tests and set up a staging environment.

### Auto-deploy on push to main
`.github/workflows/deploy.yml` runs on every push to main that changes `inventree-src/**`, `docker-compose.prod.yml`, `scripts/ops/**`
or the workflow itself (docs-only pushes do nothing). No approval step: the `production` environment has no protection rules.
1. `test`: plugin tests against a Postgres service container. A failure stops everything.
2. `build-push`: image built in Actions, tagged `main-<sha>` only (`:main` is no longer overwritten), digest captured.
3. `deploy`: `git archive <sha>` to `/root/cutover/<sha>` (the old live checkout is never touched; only `.env.local` / `.env.pg` are
   symlinked from it), then `scripts/ops/deploy-remote.sh` from that same commit:
   preflight (>= 300 MB available, disk <= 85%, app healthy: aborts with nothing changed) -> pull the image -> `backup-nexa.sh db`
   -> record part/stock/bill counts -> `compose up -d` with `NEXA_IMAGE=<repo>@<digest>` -> wait healthy -> `smoke-test.sh`
   -> keep the 3 newest `/root/cutover/<sha>` folders.
   Any failure after the containers were touched rolls back to the previous image reference and the run turns red.
4. `health-check`: the public health URL must return 200.

Limits to know:
- An image rollback does not undo migrations (the app runs them on start). The backup taken in step 3 is the recovery for that.
- The smoke test compares counts taken just before the deploy, so a sale entered during the ~2 minutes of a deploy can fail it and trigger a rollback.
- The deploy briefly restarts the app and worker (no maintenance page).
- Backups are still on the same host only.
- Prerequisite: the new compose and the cutover to `pg-shared` must be on main before this workflow is. Merging it onto the old compose would boot the app against a host that does not exist.
