#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of BHPH loans on a throwaway "ZZ Loans" org (state "ZZ", with its own test lending rule):
# the desk checks the terms against the state rule, finalizing opens the loan (schedule, ledger, notes receivable),
# the contract and schedule print, the daily run charges late fees once and counts days past due, a payment pays
# fees → interest → principal with a balanced entry, the deal can't be unwound once the loan has activity, collections
# (calls, promises kept by payments, a bounced payment returned with a capped fee), payoff closes it and a returned payoff reopens it.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2e61; D=00000000-0000-0000-0000-0000000e2e6d
OWN=00000000-0000-0000-0000-0000000e2e6a; SAL=00000000-0000-0000-0000-0000000e2e6b
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW1=$(tok); PW2=$(tok); T1=$(tok); T2=$(tok); CJ=$(mktemp); CJ2=$(mktemp); PDF=$(mktemp)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2e-loans.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
-- the ledger is append-only; the database owner turns triggers off to clear test rows
SET session_replication_role = replica;
DELETE FROM bhph.loan_ledger WHERE loan_account_id IN (SELECT id FROM bhph.loan_account WHERE dealership_id = '$D');
SET session_replication_role = origin;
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
DELETE FROM master.vehicle WHERE vin LIKE 'ZZL%';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id IN ('$OWN', '$SAL');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE organization_id = '$ORG';
DELETE FROM platform.organization WHERE id = '$ORG';
DELETE FROM bhph.state_rule WHERE state = 'ZZ';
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
INSERT INTO bhph.state_rule (state, max_apr, late_fee_max_amount, late_fee_grace_days, nsf_fee_max_amount, notes) VALUES ('ZZ', 30, 25, 10, 30, 'e2e test rule');
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Loans');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Loan Motors', 'America/Chicago', 'ZZ', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e2e-loans.example', 'Olive', 'Owner'), ('$SAL', '$ORG', 'sam@e2e-loans.example', 'Sam', 'Sales');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$SAL', '$D', id FROM platform.role WHERE code = 'sales';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$SAL', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T1\",\"password\":\"$PW1\"}" $B/api/password-link/use
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T2\",\"password\":\"$PW2\"}" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"owner@e2e-loans.example\",\"password\":\"$PW1\"}" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"sam@e2e-loans.example\",\"password\":\"$PW2\"}" $B/api/auth/sign-in/email
q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e2e-loans.example'" >/dev/null
TODAY=$(q "SELECT (now() AT TIME ZONE 'America/Chicago')::date")
CONTRACT=$(q "SELECT '$TODAY'::date - 30"); FIRST=$(q "SELECT '$TODAY'::date - 23")

post $CJ '{"vin":"ZZL00000000000001","modelYear":2016,"make":"Honda","model":"Civic","odometer":120400,"source":"auction","purchaseDate":"2026-10-01","status":"available","listPrice":"9000","purchasePrice":"5000","paidStatus":"paid"}' /api/inventory; U=$(id)
post $CJ2 "{\"inventoryUnitId\":\"$U\",\"dealType\":\"bhph\",\"newBuyer\":{\"firstName\":\"Bo\",\"lastName\":\"Borrower\",\"phone\":\"512 555 0161\"}}" /api/deals
check "BHPH deal started" "$(code)" "[200]"; DL=$(id)

# 9000 + 150 doc fee + 6.25 % tax on 9000 (562.50) = 9712.50, less 1000 down = 8712.50 financed
desk() { echo "{\"dealType\":\"bhph\",\"sellingPrice\":\"9000\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"150\"}],\"downPayment\":\"1000\",\"paymentMethod\":\"cash\",\"contractDate\":\"$CONTRACT\",\"odometerOut\":120450,\"bhph\":{\"apr\":\"$1\",\"payments\":78,\"frequency\":\"weekly\",\"firstDueDate\":\"$FIRST\",\"lateFeeAmount\":\"$2\",\"lateFeeGraceDays\":10}}"; }
post $CJ2 "$(desk 35 30)" /api/deals/$DL; check "desk saved" "$(code)" "[200]"
get $CJ2 /api/deals/$DL
check "state rule: APR and late fee over the limit" "$(grep -o "an APR within ZZ's maximum of 30 %\|a late fee within ZZ's maximum of \$25.00" <<<"$R" | wc -l | tr -d ' ')" "2"
post $CJ '{}' /api/deals/$DL/finalize; check "can't finalize over the limits" "$(code)" "[409]"
post $CJ2 "$(desk 24.99 20)" /api/deals/$DL
get $CJ2 /api/deals/$DL; check "within the limits: nothing missing" "$(grep -o '"missing":\[[^]]*\]' <<<"$R")" '"missing":[]'
PAYMENT=$(grep -o '"loanPlan":{"payment":"[0-9.]*"' <<<"$R" | grep -o '[0-9.]*"$' | tr -d '"')
check "desk shows the payment" "$([ -n "$PAYMENT" ] && echo yes)" "yes"
check "contract PDF before finalizing" "$(pdf "/api/deals/$DL/paperwork.pdf?doc=installment_contract&dealership=$D")" "200 %PDF-"
check "schedule PDF" "$(pdf "/api/deals/$DL/paperwork.pdf?doc=payment_schedule&dealership=$D")" "200 %PDF-"
check "packet with the loan papers" "$(pdf "/api/deals/$DL/paperwork.pdf?doc=packet&dealership=$D")" "200 %PDF-"

post $CJ '{}' /api/deals/$DL/finalize; check "finalized" "$(code)" "[200]"; ACCT=$(field loanNumber)
L=$(q "SELECT id FROM bhph.loan_account WHERE deal_id = '$DL'")
check "loan opened" "$(q "SELECT account_number||' '||principal||' '||principal_balance||' '||payment_amount||' '||number_of_payments||' '||status FROM bhph.loan_account WHERE id = '$L'")" "$ACCT 8712.50 8712.50 $PAYMENT 78 active"
check "schedule and origination" "$(q "SELECT (SELECT count(*) FROM bhph.payment_schedule WHERE loan_account_id = '$L')||' '||(SELECT string_agg(txn_type||':'||principal_delta, ',') FROM bhph.loan_ledger WHERE loan_account_id = '$L')")" "78 origination:8712.50"
check "notes receivable, not contracts in transit" "$(q "SELECT string_agg(l.posting_code||':'||l.debit, ',' ORDER BY l.posting_code) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$DL' AND l.posting_code IN ('BHPH_NOTES_RECV','CONTRACTS_IN_TRANSIT')")" "BHPH_NOTES_RECV:8712.50"
get $CJ2 /api/loans; check "sales can't see loans" "$(code)" "[403]"
get $CJ /api/loans; check "owner's loan list" "$(field account_number)" "$ACCT"

# --- daily run: due -23, -16, -9, -2 days; 10 grace days → late fees on the first two only, once ---
check "daily run charges two late fees" "$(assess)" "2"
check "run again: no more" "$(assess)" "0"
check "fees owed, days past due, late installments" "$(q "SELECT fees_due||' '||days_past_due||' '||(SELECT count(*) FROM bhph.payment_schedule WHERE loan_account_id = '$L' AND status = 'late') FROM bhph.loan_account WHERE id = '$L'")" "40.00 23 4"

# --- a payment: fees, then 30 days' interest (178.95), then principal; 260 reaches the schedule: #1 paid, #2 part ---
post $CJ2 '{"amount":"300","method":"cash"}' /api/loans/$L/payments; check "sales can't take payments" "$(code)" "[403]"
post $CJ '{"amount":"99999","method":"cash"}' /api/loans/$L/payments; check "more than the payoff refused" "$(field error) $(code)" "more_than_payoff [409]"
post $CJ "{\"amount\":\"300\",\"method\":\"check\",\"reference\":\"1042\",\"effectiveDate\":\"$TODAY\"}" /api/loans/$L/payments
check "payment taken" "$(code)" "[200]"; P=$(id)
INT=$(q "SELECT round(8712.50 * 24.99 / 36500 * 30, 2)")
check "split: fees, interest, principal" "$(field fees) $(field interest) $(field principal)" "40.00 $INT $(q "SELECT 300 - 40 - $INT")"
check "balances from the ledger" "$(q "SELECT principal_balance||' '||interest_due||' '||fees_due FROM bhph.loan_account WHERE id = '$L'")" "$(q "SELECT 8712.50 - (260 - $INT)") 0.00 0.00"
check "payment entry balances, cash 300" "$(q "SELECT sum(l.debit)||' '||sum(l.credit)||' '||max(CASE WHEN l.posting_code = 'CASH' THEN l.debit END) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$P'")" "300.00 300.00 300.00"
check "interest posted to income" "$(q "SELECT sum(l.credit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$L' AND l.posting_code = 'BHPH_INTEREST_INCOME'")" "$INT"
check "first installment paid, now 16 days past due" "$(q "SELECT (SELECT status FROM bhph.payment_schedule WHERE loan_account_id = '$L' AND installment_no = 1)||' '||days_past_due FROM bhph.loan_account WHERE id = '$L'")" "paid 16"
check "receipt PDF" "$(pdf "/api/loans/$L/payments/$P/receipt.pdf?dealership=$D")" "200 %PDF-"
post $CJ "{\"amount\":\"10\",\"method\":\"cash\",\"effectiveDate\":\"$CONTRACT\"}" /api/loans/$L/payments; check "can't date a payment before the last one" "$(code)" "[400]"
post $CJ '{"reason":"customer changed mind"}' /api/deals/$DL/unwind; check "no unwind once the loan has payments" "$(field error) $(code)" "loan_has_activity [409]"

# --- collections: a call with a promise, kept by the next payment; that payment bounces and is returned ---
post $CJ2 '{"activityType":"call_out"}' /api/loans/$L/activities; check "sales can't log calls" "$(code)" "[403]"
post $CJ '{"activityType":"call_out","outcome":"promise"}' /api/loans/$L/activities; check "a promise needs amount and date" "$(code)" "[400]"
post $CJ "{\"activityType\":\"call_out\",\"outcome\":\"promise\",\"promise\":{\"amount\":\"200\",\"date\":\"$CONTRACT\"}}" /api/loans/$L/activities
check "a promise in the past refused" "$(code)" "[400]"
post $CJ "{\"activityType\":\"call_out\",\"contacted\":\"borrower\",\"outcome\":\"promise\",\"note\":\"pays today\",\"promise\":{\"amount\":\"200\",\"date\":\"$TODAY\"}}" /api/loans/$L/activities
check "call logged" "$(code)" "[200]"
promise() { q "SELECT status FROM bhph.promise_to_pay WHERE loan_account_id = '$L'"; }
check "promise open" "$(promise)" "open"
get $CJ "/api/loans?status=past_due"; check "queue shows the promise and the contact" "$(grep -o '"promise":{[^}]*}' <<<"$R" | grep -o '"status":"[a-z_]*"') $(grep -c '"last_contact_at":"' <<<"$R")" '"status":"open" 1'
get $CJ /api/loans/$L; check "loan shows the call" "$(grep -o '"activities":\[{[^]]*' <<<"$R" | grep -o '"note":"[^"]*"')" '"note":"pays today"'
BEFORE=$(q "SELECT principal_balance||' '||interest_due||' '||fees_due||' '||days_past_due||' '||next_due_date FROM bhph.loan_account WHERE id = '$L'")
SCHED=$(q "SELECT string_agg(installment_no||':'||amount_paid||':'||status, ',' ORDER BY installment_no) FROM bhph.payment_schedule WHERE loan_account_id = '$L'")
post $CJ '{"amount":"200","method":"check","reference":"1043"}' /api/loans/$L/payments; P2=$(id)
check "promise kept by the payment" "$(promise)" "kept"
post $CJ '{"reason":"NSF"}' /api/loans/$L/payments/$P/reverse; check "an older payment can't be returned" "$(field error) $(code)" "not_latest_payment [409]"
post $CJ2 '{"reason":"NSF"}' /api/loans/$L/payments/$P2/reverse; check "sales can't return payments" "$(code)" "[403]"
post $CJ '{"reason":"NSF","nsfFee":"50"}' /api/loans/$L/payments/$P2/reverse; check "fee over the state cap refused" "$(code)" "[400]"
post $CJ '{"reason":"NSF","nsfFee":"25"}' /api/loans/$L/payments/$P2/reverse; check "payment returned" "$(code)" "[200]"
check "balances back, plus the fee" "$(q "SELECT principal_balance||' '||interest_due||' '||(fees_due - 25)||' '||days_past_due||' '||next_due_date FROM bhph.loan_account WHERE id = '$L'")" "$BEFORE"
check "schedule back as it was" "$(q "SELECT string_agg(installment_no||':'||amount_paid||':'||status, ',' ORDER BY installment_no) FROM bhph.payment_schedule WHERE loan_account_id = '$L'")" "$SCHED"
check "reversing entry mirrors the payment" "$(q "SELECT sum(l.debit)||' '||sum(l.credit)||' '||max(CASE WHEN l.posting_code = 'CASH' THEN l.credit END) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$P2' AND e.reverses_entry_id IS NOT NULL")" "200.00 200.00 200.00"
check "fee posted to income" "$(q "SELECT sum(l.credit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$L' AND l.posting_code = 'BHPH_FEE_INCOME' AND e.description LIKE 'Returned payment fee%'")" "25.00"
check "payment marked returned" "$(q "SELECT reversal_reason FROM bhph.loan_payment WHERE id = '$P2' AND reversed_at IS NOT NULL")" "NSF"
check "promise open again" "$(promise)" "open"
check "ledger replays to the balance" "$(q "SELECT sum(principal_delta)||' '||sum(interest_delta)||' '||sum(fees_delta) FROM bhph.loan_ledger WHERE loan_account_id = '$L'")" "$(q "SELECT principal_balance||' '||interest_due||' '||fees_due FROM bhph.loan_account WHERE id = '$L'")"
post $CJ '{"reason":"NSF"}' /api/loans/$L/payments/$P2/reverse; check "can't return it twice" "$(field error) $(code)" "already_reversed [409]"

# --- payoff ---
get $CJ /api/loans/$L; PAYOFF=$(grep -o '"payoff":{[^}]*}' <<<"$R" | grep -o '"total":"[0-9.]*"' | grep -o '[0-9.]*')
check "payoff today = principal + fees (interest already to today)" "$PAYOFF" "$(q "SELECT principal_balance + fees_due FROM bhph.loan_account WHERE id = '$L'")"
post $CJ "{\"amount\":\"$PAYOFF\",\"method\":\"cash\"}" /api/loans/$L/payments; check "paid off" "$(field paidOff) $(code)" "true [200]"
check "loan closed, schedule done" "$(q "SELECT status||' '||principal_balance||' '||(SELECT count(*) FROM bhph.payment_schedule WHERE loan_account_id = '$L' AND status <> 'paid') FROM bhph.loan_account WHERE id = '$L'")" "paid_off 0.00 0"
check "ledger replays to the balance" "$(q "SELECT sum(principal_delta)||' '||sum(interest_delta)||' '||sum(fees_delta) FROM bhph.loan_ledger WHERE loan_account_id = '$L'")" "0.00 0.00 0.00"
post $CJ '{"amount":"5","method":"cash"}' /api/loans/$L/payments; check "no payments on a closed loan" "$(code)" "[409]"
P3=$(q "SELECT id FROM bhph.loan_payment WHERE loan_account_id = '$L' AND reversed_at IS NULL ORDER BY received_at DESC LIMIT 1")
post $CJ '{"reason":"stop payment"}' /api/loans/$L/payments/$P3/reverse; check "returned payoff reopens the loan" "$(code) $(q "SELECT status||' '||(closed_at IS NULL) FROM bhph.loan_account WHERE id = '$L'")" "[200] active true"
check "schedule open again" "$(q "SELECT count(*) > 70 FROM bhph.payment_schedule WHERE loan_account_id = '$L' AND status <> 'paid'")" "t"
check "ledger still replays" "$(q "SELECT sum(principal_delta)||' '||sum(interest_delta)||' '||sum(fees_delta) FROM bhph.loan_ledger WHERE loan_account_id = '$L'")" "$(q "SELECT principal_balance||' '||interest_due||' '||fees_due FROM bhph.loan_account WHERE id = '$L'")"

# --- reports: the loan and sales reports add up to the ledger and the deals ---
RANGE='from=2000-01-01&to=2100-12-31'
get $CJ "/api/reports/loans?$RANGE"
check "collected = the ledger's payments less returns" "$(grep -o '"collected":{[^}]*}' <<<"$R" | grep -o '"[a-z]*":"[0-9.-]*"' | cut -d'"' -f4 | paste -sd' ' -)" \
  "$(q "SELECT (-sum(principal_delta))||' '||(-sum(interest_delta))||' '||(-sum(fees_delta)) FROM bhph.loan_ledger g JOIN bhph.loan_account l ON l.id = g.loan_account_id WHERE l.dealership_id = '$D' AND txn_type IN ('payment', 'payment_reversal')")"
check "portfolio = active loans" "$(grep -o '"portfolio":{"active":[0-9]*,"principal":"[0-9.]*"' <<<"$R" | grep -o '[0-9.]*' | paste -sd' ' -)" \
  "$(q "SELECT count(*)||' '||coalesce(sum(principal_balance), 0) FROM bhph.loan_account WHERE dealership_id = '$D' AND status = 'active'")"
get $CJ "/api/reports/sales?$RANGE"
check "sales report lists every finalized deal" "$(grep -o '"deals":[0-9]*' <<<"$R" | head -1)" "\"deals\":$(q "SELECT count(*) FROM sales.deal WHERE dealership_id = '$D' AND status = 'finalized'")"
get $CJ2 "/api/reports/loans?$RANGE"; check "sales can't open reports" "$(code)" "[403]"
get $CJ "/api/reports/loans?from=2026-02-01&to=2026-01-01"; check "a backwards range is refused" "$(code)" "[400]"
get $CJ /api/reports/home
check "home: payments this month = the ledger's" "$(grep -o '"collected":{"now":"[0-9.-]*"' <<<"$R" | cut -d'"' -f6)" \
  "$(q "SELECT coalesce(-sum(principal_delta + interest_delta + fees_delta), 0) FROM bhph.loan_ledger g JOIN bhph.loan_account l ON l.id = g.loan_account_id WHERE l.dealership_id = '$D' AND txn_type IN ('payment', 'payment_reversal') AND effective_date >= date_trunc('month', (now() AT TIME ZONE (SELECT timezone FROM platform.dealership WHERE id = '$D'))::date)")"

echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
