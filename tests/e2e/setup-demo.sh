#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# First-run wizard with "Start with demo data", end to end, on a brand-new throwaway database:
# a temporary app container migrates it, /api/setup creates the owner and loads the demo, then the
# books and pictures are checked. Leaves the real database alone; drops the scratch one at the end.
# Needs the stack running and the app image built (docker compose up -d --build).
set -euo pipefail
cd "$(dirname "$0")/../.."
set -a; source .env; set +a
DB=dms_setup_demo_test; C=dms-setup-demo-test
psql() { docker compose exec -T postgres psql -U "$POSTGRES_USER" -v ON_ERROR_STOP=1 -At "$@"; }
cleanup() {
  docker rm -f $C >/dev/null 2>&1 || true
  psql -d postgres -c "DROP DATABASE IF EXISTS $DB WITH (FORCE)" >/dev/null
}
trap cleanup EXIT
cleanup
psql -d postgres -c "CREATE DATABASE $DB" >/dev/null
psql -d $DB -c "GRANT CONNECT ON DATABASE $DB TO dmsamurai_app; REVOKE CREATE ON SCHEMA public FROM PUBLIC;" >/dev/null

docker compose run -d --rm --no-deps --name $C \
  -e DATABASE_URL="postgres://dmsamurai_app:${APP_DB_PASSWORD}@postgres:5432/$DB?sslmode=disable" \
  -e MIGRATION_DATABASE_URL="postgres://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/$DB?sslmode=disable" \
  -e RUN_MIGRATIONS=true -e UPLOADS_DIR=/tmp/uploads -e PORT=3999 app >/dev/null
# GET path, or POST path with a JSON body
call() {
  docker exec -e P="$1" -e B="${2:-}" $C node -e "fetch('http://localhost:3999' + process.env.P, process.env.B
    ? { method: 'POST', headers: { 'content-type': 'application/json' }, body: process.env.B } : {})
    .then(async (r) => console.log(r.status, await r.text())).catch((e) => console.log('ERR', e.message))"
}
for i in $(seq 1 60); do call /healthz | grep -q '^200' && break; sleep 2; done
echo "1 scratch app healthy:        $(call /healthz)"

PW=$(openssl rand -base64 24)
BODY="{\"owner\":{\"firstName\":\"Demo\",\"lastName\":\"Owner\",\"email\":\"owner@example.com\",\"password\":\"$PW\"},\"dealership\":{\"name\":\"Demo Motors\",\"state\":\"TX\",\"timezone\":\"America/Chicago\",\"defaultDocFee\":\"150\",\"salesTaxRate\":\"6.25\"},\"demoData\":true}"
echo "2 setup with demo data:       $(call /api/setup "$BODY")"
echo "3 setup again:                $(call /api/setup "$BODY" | cut -c1-60)"

Q() { psql -d $DB -c "$1"; }
echo "4 loaded:                     $(Q "SELECT (SELECT count(*) FROM sales.inventory_unit)||' cars, '||(SELECT count(*) FROM master.customer)||' customers, '||(SELECT count(*) FROM sales.deal WHERE status='finalized')||' sold, '||(SELECT count(*) FROM sales.deal WHERE status='quote')||' quotes, '||(SELECT count(*) FROM sales.deal_trade_in)||' trades, '||(SELECT count(*) FROM sales.inventory_photo)||' photos'")"
echo "5 every entry balances:       $(Q "SELECT bool_and(b)||' ('||count(*)||' entries)' FROM (SELECT sum(debit) = sum(credit) b FROM platform.accounting_line GROUP BY entry_id) x")"
echo "6 GL inventory = stock cost:  $(Q "SELECT (SELECT sum(debit - credit) FROM platform.accounting_line WHERE posting_code = 'VEHICLE_INVENTORY') = (SELECT sum(total_cost) FROM sales.v_inventory_list WHERE status NOT IN ('sold','wholesaled','returned_to_auction'))")"
echo "7 photo counts match:         $(Q "SELECT bool_and(photos_count = 1) FROM sales.inventory_unit")"
echo "8 demo VINs are not the seed: $(Q "SELECT count(*) = 0 FROM master.vehicle WHERE vin = '2HGFC2F70KH512483'")"
echo "9 picture files written:      $(docker exec $C sh -c 'find /tmp/uploads -name "*.webp" | wc -l' | tr -d ' ')"
echo "10 doc fee from the wizard:   $(Q "SELECT string_agg(DISTINCT amount::text, ',') FROM sales.deal_fee WHERE fee_code = 'doc_fee'")"
echo "11 BHPH loans:                $(Q "SELECT count(*)||' loans, '||count(*) FILTER (WHERE days_past_due > 0)||' past due, '||count(*) FILTER (WHERE status = 'paid_off')||' paid off' FROM bhph.loan_account")"
echo "12 ledgers replay:            $(Q "SELECT bool_and(ok) FROM (SELECT sum(g.principal_delta) = l.principal_balance AND sum(g.fees_delta) = l.fees_due ok FROM bhph.loan_account l JOIN bhph.loan_ledger g ON g.loan_account_id = l.id GROUP BY l.id) x")"
echo "13 demo login removed:        $(Q "SELECT count(*) FROM platform.app_user WHERE email LIKE 'demo-data-%' AND (is_active OR auth_subject IS NOT NULL)")"
