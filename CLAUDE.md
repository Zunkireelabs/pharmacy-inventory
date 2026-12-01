# Nexa Inventory (pharmacy-inventory)

Pharmacy inventory built on InvenTree (`inventree-src/`, tracked in this repo, not a submodule) plus
one custom plugin and a Nexa UI layer. One deployment = one pharmacy business; branches are top-level
stock locations. Customer-facing wording is "Product" (not "Medicine"/"Part").

## Layout
- `inventree-src/nexa_inventory_plugin/` - plugin (`nexa_inventory`, API prefix `/plugin/nexainventory/`)
- `inventree-src/src/frontend/src/{pages,tables,components}/nexa/` - Nexa UI
- `docker-compose.prod.yml` (+ `docker-compose.maintenance.yml`) - production stack
- `scripts/ops/` - backups, restore test, health, smoke test (see its README); `scripts/pg-init/`, `scripts/maintenance/`
- `docs/nexa/DEPLOY.md` (deploy + cutover pack with rollback), `docs/nexa/ROADMAP.md`

## Production
- Containers: `pg-shared` (local Postgres 17, 384m), `nexa-cache` (128m), `nexa-app-prod` (768m),
  `nexa-worker-prod` (512m). Memory limits in compose must equal the VPS `container-mem-limits.conf` values.
- The DB moved from hosted Supabase to local `pg-shared`. Anything still mentioning Supabase
  (README, DEPLOY.md sections 2-5, deploy.yml placeholders) is pre-cutover and may be stale.
- App runs migrations (`INVENTREE_AUTO_UPDATE=True`); the worker has it `False`.
- Never commit secrets: runtime config lives in `.env.local` on the VPS (template: `.env.example`).
- Deliver to the VPS as an exact commit, never a working tree (DEPLOY.md section 6).
- `scripts/ops/smoke-test.sh` and `ram-watch.sh` were run on the VPS on 2026-12-01 and pass; re-run `smoke-test.sh` after changing it.

## Development
- Python 3.12 venv in `inventree-src/`; `invoke install`, `pip install -e nexa_inventory_plugin`, source `.env`.
- Plugin tests (run from `inventree-src/`):
  `INVENTREE_PLUGIN_TESTING_SETUP=True python3 src/backend/InvenTree/manage.py test nexa_inventory -v 2`
- Django tests need a Postgres that can create a temporary DB (no transaction pooler).
- macOS PDF rendering needs `brew install pango` (+ `DYLD_FALLBACK_LIBRARY_PATH=/opt/homebrew/lib`).
- Frontend strings are translated via Lingui; changing UI text touches every `locales/*/messages.po`.

## Rules
- `inventree-src/CLAUDE.md` is upstream InvenTree's: do not open PRs without human review, no AI-generated issues.
- Prefer changes in the plugin/Nexa UI over editing core InvenTree files; keep core edits minimal and deliberate.
- Commit messages follow `type(scope): summary` (feat, fix, docs, ...).
