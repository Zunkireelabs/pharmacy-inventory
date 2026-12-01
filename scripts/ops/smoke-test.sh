#!/usr/bin/env bash
# TESTED 2026-12-01 on the production VPS (read-only): 11/11 checks PASS; fails (exit 1) on a wrong
# expected count and exits 2 when an EXPECT_* variable is missing.
# Read-only smoke test of the Nexa app + worker, run on the Docker host (cutover step 8).
# Goes through the Docker network, not the public URL (the maintenance page owns the
# hostname while this runs). Exit 0 only if every check passes.
#
#   EXPECT_PARTS=6 EXPECT_STOCK_ITEMS=6 EXPECT_BILLS=6 scripts/ops/smoke-test.sh
#
# The three EXPECT_* values are the counts taken from the source database (snap.sql
# snapshot or psql) and are REQUIRED: a smoke test without expected numbers proves little.
#
# As read-only as it can be: the app is queried with DRF force_authenticate (no login, no
# session row, no API token); the views are called directly with GET requests; no model is saved. What is NOT guaranteed read-only: the
# app itself may write on a request (for example a cache or a log row).
#
# Other env: APP_CONTAINER (nexa-app-prod), WORKER_CONTAINER (nexa-worker-prod),
# DOCKER_NETWORK (hosting), CURL_IMAGE (curlimages/curl:8.10.1), BILL_ID (default: newest bill),
# SKIP_WORKER=1 (skip the worker check while it is deliberately stopped).
set -uo pipefail

APP="${APP_CONTAINER:-nexa-app-prod}"
WORKER="${WORKER_CONTAINER:-nexa-worker-prod}"
NETWORK="${DOCKER_NETWORK:-hosting}"
CURL_IMAGE="${CURL_IMAGE:-curlimages/curl:8.10.1}"
BILL_ID="${BILL_ID:-}"
SKIP_WORKER="${SKIP_WORKER:-0}"

for v in EXPECT_PARTS EXPECT_STOCK_ITEMS EXPECT_BILLS; do
  if [ -z "${!v:-}" ]; then echo "usage error: $v must be set (expected count from the source DB)" >&2; exit 2; fi
done

fails=0
ok()   { printf 'PASS  %s\n' "$*"; }
bad()  { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
check_eq() {  # name actual expected
  if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1: got '$2', expected '$3'"; fi
}

# 1. health through the Docker network
code="$(docker run --rm --network "$NETWORK" "$CURL_IMAGE" -s -o /dev/null -w '%{http_code}' --max-time 15 "http://$APP:8000/api/system/health/" 2>/dev/null)"
check_eq "health http://$APP:8000/api/system/health/ (via network $NETWORK)" "${code:-none}" "200"

# 2. no pending migrations (showmigrations is read-only; the log line "There are N pending
#    migrations" does not exist in every InvenTree version, so the log is not used)
plan="$(docker exec -w /home/inventree/src/backend/InvenTree -e INVENTREE_LOG_LEVEL=ERROR "$APP" python3 manage.py showmigrations --plan 2>/dev/null)"
if [ -z "$plan" ]; then
  bad "pending migrations: showmigrations printed nothing (cannot tell)"
else
  check_eq "pending migrations (showmigrations --plan)" "$(printf '%s\n' "$plan" | grep -c '\[ \]')" "0"
fi

# 3. read-only checks inside the app
out="$(docker exec -i -w /home/inventree/src/backend/InvenTree -e INVENTREE_LOG_LEVEL=ERROR "$APP" python3 manage.py shell 2>/dev/null <<PY
import json
from django.contrib.auth import get_user_model
from django.db import connection
from django.urls import reverse, resolve
from rest_framework.test import APIRequestFactory, force_authenticate
from part.models import Part
from stock.models import StockItem
from nexa_inventory.models import SaleBill

def emit(k, v):
    print('SMOKE', k, v)

U = get_user_model()
user = (U.objects.filter(is_active=True, is_superuser=True).order_by('id').first()
        or U.objects.filter(is_active=True, is_staff=True).order_by('id').first())
emit('db', '%s/%s' % (connection.settings_dict['HOST'], connection.settings_dict['NAME']))
emit('user', 'found' if user else 'none')
emit('parts', Part.objects.count())
emit('stock_items', StockItem.objects.count())
emit('bills', SaleBill.objects.count())
def call(name, *args):
    # Call the resolved view function directly: AuthRequiredMiddleware (which runs before DRF)
    # would answer 401 to a client request, and force_authenticate only works at the view level.
    path = reverse(name, args=list(args))
    match = resolve(path)
    req = APIRequestFactory().get(path)
    force_authenticate(req, user=user)
    return match.func(req, *match.args, **match.kwargs)

if user:
    bill_id = '${BILL_ID}' or (SaleBill.objects.order_by('-id').values_list('id', flat=True).first() or '')
    if bill_id:
        r = call('plugin:nexainventory:bill-detail', bill_id)
        d = r.data if r.status_code == 200 else {}
        emit('bill_detail_status', r.status_code)
        emit('bill_detail_fields', 'ok' if all(d.get(k) not in (None, '') for k in ('reference', 'net_amount', 'amount_in_words')) and d.get('lines') else 'missing')
        emit('bill_reference', d.get('reference'))
    else:
        emit('bill_detail_status', 'no bill')
    r = call('plugin:nexainventory:reports-expiry')
    emit('expiry_report_status', r.status_code)
PY
)"
get() { printf '%s\n' "$out" | sed -n "s/^SMOKE $1 //p" | head -1; }

if [ -z "$out" ] || [ -z "$(get db)" ]; then
  bad "could not run the read-only checks inside $APP (no output)"
else
  ok "app database is $(get db)"
  check_eq "an active staff user exists" "$(get user)" "found"
  check_eq "parts" "$(get parts)" "$EXPECT_PARTS"
  check_eq "stock items" "$(get stock_items)" "$EXPECT_STOCK_ITEMS"
  check_eq "bills" "$(get bills)" "$EXPECT_BILLS"
  check_eq "bill-detail print payload status ($(get bill_reference))" "$(get bill_detail_status)" "200"
  check_eq "bill-detail has reference, net_amount, amount_in_words, lines" "$(get bill_detail_fields)" "ok"
  check_eq "expiry report status" "$(get expiry_report_status)" "200"
fi

# 4. worker heartbeat (invoke worker-health fails when the heartbeat file is older than 3 min)
if [ "$SKIP_WORKER" = "1" ]; then
  ok "worker check skipped (SKIP_WORKER=1)"
else
  wh="$(docker exec "$WORKER" invoke worker-health 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | tail -1)"
  if docker exec "$WORKER" invoke worker-health >/dev/null 2>&1; then ok "worker heartbeat fresh ($wh)"; else bad "worker heartbeat: $wh"; fi
fi

echo
if [ "$fails" -eq 0 ]; then echo "SMOKE TEST PASS"; exit 0; else echo "SMOKE TEST FAIL: $fails check(s) failed"; exit 1; fi
