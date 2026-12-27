#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the collections tools on a throwaway "ZZ Collect" org (state "ZY", with its own test rule: 10 days'
# right-to-cure notice, 10 days' notice of sale, deferral fee up to $25): the work list and collectors, deferring
# payments (schedule, maturity, capped fee), a repossession reinstated, then another back in stock at its value, and
# charging off the deficiency. The ledger replays to the balance after each step and every entry balances.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2e71; D=00000000-0000-0000-0000-0000000e2e7d
OWN=00000000-0000-0000-0000-0000000e2e7a; SAL=00000000-0000-0000-0000-0000000e2e7b
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW1=$(tok); PW2=$(tok); T1=$(tok); T2=$(tok); CJ=$(mktemp); CJ2=$(mktemp); PDF=$(mktemp)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2e-coll.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
-- the ledger is append-only; the database owner turns triggers off to clear test rows
SET session_replication_role = replica;
DELETE FROM bhph.loan_ledger WHERE loan_account_id IN (SELECT id FROM bhph.loan_account WHERE dealership_id = '$D');
SET session_replication_role = origin;
DELETE FROM bhph.payment_deferral WHERE loan_account_id IN (SELECT id FROM bhph.loan_account WHERE dealership_id = '$D');
DELETE FROM bhph.repossession WHERE loan_account_id IN (SELECT id FROM bhph.loan_account WHERE dealership_id = '$D');
DELETE FROM bhph.promise_to_pay WHERE loan_account_id IN (SELECT id FROM bhph.loan_account WHERE dealership_id = '$D');
DELETE FROM bhph.collection_activity WHERE loan_account_id IN (SELECT id FROM bhph.loan_account WHERE dealership_id = '$D');
DELETE FROM bhph.loan_payment WHERE loan_account_id IN (SELECT id FROM bhph.loan_account WHERE dealership_id = '$D');
DELETE FROM bhph.loan_account WHERE dealership_id = '$D';
DELETE FROM platform.accounting_line WHERE entry_id IN (SELECT id FROM platform.accounting_entry WHERE dealership_id = '$D');
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D' AND reverses_entry_id IS NOT NULL;
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM sales.lead_interest WHERE dealership_id = '$D';
DELETE FROM sales.lead WHERE dealership_id = '$D';
DELETE FROM sales.deal WHERE dealership_id = '$D';
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZC%';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id IN ('$OWN', '$SAL');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE organization_id = '$ORG';
DELETE FROM platform.organization WHERE id = '$ORG';
DELETE FROM bhph.state_rule WHERE state = 'ZY';
SQL
  rm -f "$CJ" "$CJ2" "$PDF"
}
trap cleanup EXIT
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); }
H="x-dealership-id: $D"
post() { c -b "$1" -H "$H" -X POST -H "$J" -d "$2" "$B$3"; }
get() { c -b "$1" -H "$H" "$B$2"; }
id() { sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"; }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }
field() { grep -o "\"$1\":[^,}]*" <<<"$R" | head -1 | cut -d: -f2- | tr -d '"'; }
q() { $PSQL -c "$1"; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails+1)); fi; }
pdf() { curl -sk -b $CJ -o "$PDF" -w '%{http_code}' "$B$1" > "$PDF.code"; echo "$(cat "$PDF.code") $(head -c 5 "$PDF")"; rm -f "$PDF.code"; }
assess() { q "BEGIN; SELECT set_config('app.dealership_id', '$D', true); SELECT bhph.assess_loans('$TODAY'); COMMIT;" | sed -n 3p; }

$PSQL >/dev/null <<SQL
INSERT INTO bhph.state_rule (state, max_apr, late_fee_max_amount, late_fee_grace_days, nsf_fee_max_amount, right_to_cure_days, post_repo_notice_days, deferral_fee_max_amount, notes)
  VALUES ('ZY', 30, 25, 10, 30, 10, 10, 25, 'e2e test rule');
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Collect');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Collect Motors', 'America/Chicago', 'ZY', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e2e-coll.example', 'Olive', 'Owner'), ('$SAL', '$ORG', 'cole@e2e-coll.example', 'Cole', 'Collector');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$SAL', '$D', id FROM platform.role WHERE code = 'collections';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$SAL', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T1\",\"password\":\"$PW1\"}" $B/api/password-link/use
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T2\",\"password\":\"$PW2\"}" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"owner@e2e-coll.example\",\"password\":\"$PW1\"}" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"cole@e2e-coll.example\",\"password\":\"$PW2\"}" $B/api/auth/sign-in/email
q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email LIKE '%@e2e-coll.example'" >/dev/null
TODAY=$(q "SELECT (now() AT TIME ZONE 'America/Chicago')::date")
CONTRACT=$(q "SELECT '$TODAY'::date - 30"); FIRST=$(q "SELECT '$TODAY'::date - 23")

post $CJ '{"vin":"ZZC00000000000001","modelYear":2016,"make":"Honda","model":"Civic","odometer":120400,"source":"auction","purchaseDate":"2026-10-01","status":"available","listPrice":"9000","purchasePrice":"5000","paidStatus":"paid"}' /api/inventory; U=$(id)
post $CJ "{\"inventoryUnitId\":\"$U\",\"dealType\":\"bhph\",\"newBuyer\":{\"firstName\":\"Bo\",\"lastName\":\"Borrower\",\"phone\":\"512 555 0161\"}}" /api/deals
check "BHPH deal started" "$(code)" "[200]"; DL=$(id)

# 9000 + 150 doc fee + 6.25 % tax on 9000 (562.50) = 9712.50, less 1000 down = 8712.50 financed
desk() { echo "{\"dealType\":\"bhph\",\"sellingPrice\":\"9000\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"150\"}],\"downPayment\":\"1000\",\"paymentMethod\":\"cash\",\"contractDate\":\"$CONTRACT\",\"odometerOut\":120450,\"bhph\":{\"apr\":\"$1\",\"payments\":78,\"frequency\":\"weekly\",\"firstDueDate\":\"$FIRST\",\"lateFeeAmount\":\"$2\",\"lateFeeGraceDays\":10}}"; }
post $CJ "$(desk 24.99 20)" /api/deals/$DL
post $CJ '{}' /api/deals/$DL/finalize; check "finalized" "$(code)" "[200]"; ACCT=$(field loanNumber)
L=$(q "SELECT id FROM bhph.loan_account WHERE deal_id = '$DL'")

ledger() { check "ledger replays to the balance ($1)" "$(q "SELECT sum(principal_delta)||' '||sum(interest_delta)||' '||sum(fees_delta) FROM bhph.loan_ledger WHERE loan_account_id = '$L'")" "$(q "SELECT principal_balance||' '||interest_due||' '||fees_due FROM bhph.loan_account WHERE id = '$L'")"; }
books() { check "every entry balances ($1)" "$(q "SELECT count(*) FROM (SELECT e.id FROM platform.accounting_entry e JOIN platform.accounting_line l ON l.entry_id = e.id WHERE e.dealership_id = '$D' GROUP BY e.id HAVING sum(l.debit) <> sum(l.credit)) x")" "0"; }
loan() { q "SELECT $1 FROM bhph.loan_account WHERE id = '$L'"; }
reasons() { grep -o '"follow_up":"[a-z_]*"' <<<"$R" | cut -d'"' -f4 | paste -sd, -; }
COL=$SAL
check "two late fees" "$(assess)" "2"

echo "-- work list and collector"
get $CJ "/api/loans?status=follow_up"; check "past due, never called: on the work list" "$(reasons)" "no_contact"
get $CJ2 "/api/loans?status=follow_up&mine=1"; check "not mine yet" "$R" "[] [200]"
post $CJ2 "{\"userId\":\"$OWN\"}" /api/loans/$L/collector; check "a collector assigns" "$(code)" "[200]"
post $CJ2 "{\"userId\":\"00000000-0000-0000-0000-000000000001\"}" /api/loans/$L/collector; check "someone not here refused" "$(code)" "[400]"
post $CJ2 "{\"userId\":\"$COL\"}" /api/loans/$L/collector
get $CJ2 "/api/loans?status=follow_up&mine=1"; check "now mine" "$(field account_number) $(field collector)" "$ACCT Cole Collector"
post $CJ2 "{\"activityType\":\"call_out\",\"contacted\":\"borrower\",\"outcome\":\"promise\",\"promise\":{\"amount\":\"100\",\"date\":\"$TODAY\"}}" /api/loans/$L/activities
get $CJ "/api/loans?status=follow_up"; check "a promise due today comes first" "$(reasons)" "promise_due"

echo "-- deferral"
MAT=$(loan maturity_date); FEES=$(loan fees_due)
post $CJ2 '{"installments":4}' /api/loans/$L/deferral; check "collectors can't defer" "$(code)" "[403]"
post $CJ '{"installments":4,"fee":"30"}' /api/loans/$L/deferral; check "fee over the state cap refused" "$(code) $(grep -c 'more than 25' <<<"$R")" "[400] 1"
post $CJ '{"installments":4,"fee":"25","note":"lost hours at work"}' /api/loans/$L/deferral; check "four payments deferred" "$(code)" "[200]"
check "every unpaid payment 4 weeks later, current again" "$(loan "next_due_date||' '||days_past_due||' '||maturity_date")" "$(q "SELECT ('$FIRST'::date + 28)||' 0 '||('$MAT'::date + 28)")"
check "nothing late on the schedule" "$(q "SELECT count(*) FROM bhph.payment_schedule WHERE loan_account_id = '$L' AND status = 'late'")" "0"
check "fee owed" "$(loan fees_due)" "$(q "SELECT $FEES + 25")"
check "late fees not charged again" "$(assess)" "0"
ledger deferral; books deferral

echo "-- repossession, reinstated"
post $CJ '{"step":"order"}' /api/loans/$L/repo; check "right-to-cure notice required" "$(code)" "[400]"
post $CJ "{\"step\":\"order\",\"rightToCureSentAt\":\"$(q "SELECT '$TODAY'::date - 5")\"}" /api/loans/$L/repo; check "5 of 10 days: too soon" "$(grep -o '"error":"cure_period","days":10,"waited":5' <<<"$R")" '"error":"cure_period","days":10,"waited":5'
post $CJ "{\"step\":\"order\",\"rightToCureSentAt\":\"$(q "SELECT '$TODAY'::date - 10")\",\"note\":\"Ace Recovery\"}" /api/loans/$L/repo; check "ordered after 10 days" "$(code)" "[200]"
post $CJ '{"step":"order","voluntary":true}' /api/loans/$L/repo; check "one at a time" "$(code)" "[409]"
post $CJ "{\"step\":\"recovered\",\"recoveredAt\":\"$TODAY\",\"location\":\"our lot\"}" /api/loans/$L/repo
check "recovered: loan repossessed" "$(loan status)" "repossessed"
post $CJ '{"amount":"50","method":"cash"}' /api/loans/$L/payments; check "they can still pay" "$(code) $(loan status)" "[200] repossessed"
post $CJ '{"step":"reinstate","note":"caught up"}' /api/loans/$L/repo; check "reinstated: active again" "$(loan status)" "active"
ledger reinstated; books reinstated

echo "-- repossession, back in stock, charge-off"
post $CJ '{"step":"order","voluntary":true}' /api/loans/$L/repo; check "voluntary surrender: no notice needed" "$(code)" "[200]"
post $CJ "{\"step\":\"recovered\",\"recoveredAt\":\"$TODAY\"}" /api/loans/$L/repo
post $CJ '{"step":"charge-off"}' /api/loans/$L/repo; check "unknown step refused" "$(code)" "[400]"
post $CJ '{"reason":"skipped"}' /api/loans/$L/charge-off; check "no charge-off while the car is held" "$(code)" "[409]"
post $CJ '{"step":"stock","value":"4000"}' /api/loans/$L/repo; check "notice of sale first" "$(grep -o '"error":"notice_needed"' <<<"$R")" '"error":"notice_needed"'
post $CJ "{\"step\":\"notice\",\"sentAt\":\"$TODAY\"}" /api/loans/$L/repo
post $CJ '{"step":"stock","value":"4000"}' /api/loans/$L/repo; check "then 10 days" "$(grep -o '"error":"notice_period","days":10,"waited":0' <<<"$R")" '"error":"notice_period","days":10,"waited":0'
q "UPDATE bhph.repossession SET redemption_notice_sent_at = '$TODAY'::date - 10 WHERE loan_account_id = '$L' AND status = 'recovered'" >/dev/null
OWED=$(q "SELECT principal_balance + fees_due FROM bhph.loan_account WHERE id = '$L'")
post $CJ '{"step":"stock","value":"99999"}' /api/loans/$L/repo; check "worth more than owed refused" "$(code)" "[400]"
post $CJ '{"step":"stock","value":"4000","listPrice":"6500"}' /api/loans/$L/repo; check "back in stock" "$(code)" "[200]"; STOCK=$(field stockNumber)
check "a new stock unit at its value" "$(q "SELECT iu.status||' '||iu.base_cost||' '||a.source||' '||iu.list_price FROM sales.inventory_unit iu JOIN sales.vehicle_acquisition a ON a.id = iu.acquisition_id WHERE iu.stock_number = '$STOCK' AND iu.dealership_id = '$D'")" "in_recon 4000.00 repossession 6500.00"
check "into vehicle inventory, off the loan" "$(q "SELECT string_agg(l.posting_code||':'||l.debit||'/'||l.credit, ',' ORDER BY l.posting_code) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$L' AND e.description LIKE 'Repossessed car%' AND l.posting_code = 'VEHICLE_INVENTORY'")" "VEHICLE_INVENTORY:4000.00/0.00"
check "still repossessed: the deficiency is owed" "$(loan status) $(q "SELECT (principal_balance + interest_due + fees_due) > 0 FROM bhph.loan_account WHERE id = '$L'")" "repossessed t"
ledger stocked; books stocked
LEFT=$(q "SELECT principal_balance + interest_due + fees_due FROM bhph.loan_account WHERE id = '$L'")
post $CJ2 '{"reason":"deficiency"}' /api/loans/$L/charge-off; check "collectors can't charge off" "$(code)" "[403]"
post $CJ '{"reason":"deficiency after the repo"}' /api/loans/$L/charge-off; check "charged off" "$(code) $(loan "status||' '||principal_balance||' '||interest_due||' '||fees_due")" "[200] charged_off 0.00 0.00 0.00"
check "the deficiency is a credit loss" "$(q "SELECT sum(l.debit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$L' AND l.posting_code = 'BHPH_BAD_DEBT'")" "$LEFT"
ledger charged-off; books charged-off
post $CJ '{"amount":"50","method":"cash"}' /api/loans/$L/payments; check "no payments after a charge-off" "$(code)" "[409]"
get $CJ "/api/loans?status=charged_off"; check "in the charged-off list" "$(field account_number)" "$ACCT"

echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
