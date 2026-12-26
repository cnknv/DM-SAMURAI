#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the lead → deal flow on a throwaway "ZZ Test" org: a deal links the buyer's lead and the car,
# signing locks the desk and makes them a customer, funding moves contracts in transit to the bank, unwinding
# reverses the books and takes an untouched trade-in out of stock. Also: salesperson, lost reason. Cleans up.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2e51; D=00000000-0000-0000-0000-0000000e2e5d
OWN=00000000-0000-0000-0000-0000000e2e5a; SAL=00000000-0000-0000-0000-0000000e2e5b
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW1=$(tok); PW2=$(tok); T1=$(tok); T2=$(tok); CJ=$(mktemp); CJ2=$(mktemp); PNG=$(mktemp); PDF=$(mktemp)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2e-flow.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
DELETE FROM platform.accounting_line WHERE entry_id IN (SELECT id FROM platform.accounting_entry WHERE dealership_id = '$D');
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D' AND reverses_entry_id IS NOT NULL;
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id IN (SELECT id FROM platform.dealership WHERE organization_id = '$ORG');
DELETE FROM comm.settings WHERE dealership_id IN (SELECT id FROM platform.dealership WHERE organization_id = '$ORG');
DELETE FROM sales.document_text WHERE dealership_id = '$D';
DELETE FROM sales.custom_document WHERE dealership_id = '$D';
DELETE FROM sales.lead_interest WHERE dealership_id = '$D';
DELETE FROM sales.lead WHERE dealership_id = '$D';
DELETE FROM sales.deal WHERE dealership_id = '$D';
DELETE FROM sales.inventory_cost_entry WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZF%';
DELETE FROM sales.lender WHERE organization_id = '$ORG';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id IN ('$OWN', '$SAL');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE organization_id = '$ORG';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -f "$CJ" "$CJ2" "$PNG" "$PDF"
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

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Test');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Flow Motors', 'America/Chicago', 'TX', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e2e-flow.example', 'Olive', 'Owner'), ('$SAL', '$ORG', 'sam@e2e-flow.example', 'Sam', 'Sales');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$SAL', '$D', id FROM platform.role WHERE code = 'sales';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$SAL', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
INSERT INTO sales.lender (organization_id, name, lender_type) VALUES ('$ORG', 'ZZ Floorplan', 'floorplan'), ('$ORG', 'ZZ Bank', 'bank');
SQL
FP=$(q "SELECT id FROM sales.lender WHERE organization_id = '$ORG' AND lender_type = 'floorplan'")
BANK=$(q "SELECT id FROM sales.lender WHERE organization_id = '$ORG' AND lender_type = 'bank'")
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T1\",\"password\":\"$PW1\"}" $B/api/password-link/use
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T2\",\"password\":\"$PW2\"}" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"owner@e2e-flow.example\",\"password\":\"$PW1\"}" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"sam@e2e-flow.example\",\"password\":\"$PW2\"}" $B/api/auth/sign-in/email
q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e2e-flow.example'" >/dev/null
TODAY=$(q "SELECT (now() AT TIME ZONE 'America/Chicago')::date")
CAR='"modelYear":2018,"make":"Toyota","model":"Camry","odometer":81230,"source":"auction","purchaseDate":"2026-11-20","status":"available","listPrice":"15995"'
post $CJ "{\"vin\":\"ZZF00000000000001\",$CAR,\"purchasePrice\":\"10000\",\"paidStatus\":\"floored\",\"floorplanLenderId\":\"$FP\",\"floorplanAmount\":\"8000\"}" /api/inventory; U1=$(id)
post $CJ "{\"vin\":\"ZZF00000000000002\",$CAR,\"purchasePrice\":\"11000\",\"paidStatus\":\"paid\"}" /api/inventory; U2=$(id)
post $CJ "{\"vin\":\"ZZF00000000000003\",$CAR,\"purchasePrice\":\"9000\",\"paidStatus\":\"paid\"}" /api/inventory; U3=$(id)

# --- a deal brings the buyer's lead along ---
post $CJ2 "{\"inventoryUnitId\":\"$U1\",\"dealType\":\"cash\",\"source\":\"phone\",\"newBuyer\":{\"firstName\":\"Nia\",\"lastName\":\"Buyer\",\"phone\":\"512 555 0150\"}}" /api/deals
check "deal with a new buyer" "$(code)" "[200]"; DL1=$(id); NIA=$(q "SELECT buyer_id FROM sales.deal WHERE id = '$DL1'")
check "new buyer got a lead from the phone" "$(q "SELECT source||' '||status FROM sales.lead WHERE customer_id = '$NIA'")" "phone new"
get $CJ2 "/api/inventory/$U1/interested"; check "car lists its buyer" "$(field display_name) $(field deal_status)" "Nia Buyer quote"
get $CJ2 "/api/customers?kind=lead&q=Nia"; check "a quote keeps them a lead" "$(field display_name)" "Nia Buyer"
post $CJ2 "{\"customer\":{\"firstName\":\"Ola\",\"lastName\":\"Other\"},\"lead\":{\"source\":\"website\",\"inventoryUnitId\":\"$U1\"}}" /api/leads; OLA=$(id)
get $CJ2 "/api/customers/$OLA"; check "other lead sees it's on someone else's deal" "$(field deal_status) $(field their_deal)" "quote false"

# --- sign ---
post $CJ2 '{}' /api/deals/$DL1/sign; check "can't sign an incomplete deal" "$(code)" "[409]"
DESK="{\"dealType\":\"cash\",\"sellingPrice\":\"15995\",\"discount\":\"0\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"150\"}],\"downPayment\":\"17144.69\",\"paymentMethod\":\"check\",\"contractDate\":\"$TODAY\",\"odometerOut\":81300}"
post $CJ2 "$DESK" /api/deals/$DL1; check "desk saved" "$(code)" "[200]"
post $CJ2 '{}' /api/deals/$DL1/sign; check "sales marks it signed" "$(code)" "[200]"
check "signed deal, sold lead" "$(q "SELECT d.status||' '||l.status FROM sales.deal d JOIN sales.lead l ON l.customer_id = d.buyer_id WHERE d.id = '$DL1'")" "contracted sold"
get $CJ2 "/api/customers?kind=customer&q=Nia"; check "signing makes a customer" "$(field display_name)" "Nia Buyer"
post $CJ2 "$DESK" /api/deals/$DL1; check "signed desk is locked" "$(code)" "[409]"
post $CJ2 '{}' /api/deals/$DL1/reopen; check "sales can't reopen" "$(code)" "[403]"
post $CJ '{}' /api/deals/$DL1/reopen; check "manager reopens" "$(q "SELECT status FROM sales.deal WHERE id = '$DL1'")" "quote"
post $CJ2 '{}' /api/deals/$DL1/sign; post $CJ '{}' /api/deals/$DL1/finalize; check "finalize a signed deal" "$(code)" "[200]"
get $CJ2 "/api/customers/$OLA"; R=$(grep -o '"interests":.*' <<<"$R"); check "other lead: sold to someone else" "$(field status) $(field deal_status) $(field their_deal)" "sold finalized false"

# --- outside finance: funded ---
post $CJ2 "{\"inventoryUnitId\":\"$U2\",\"dealType\":\"outside_finance\",\"buyerId\":\"$OLA\"}" /api/deals; DL2=$(id)
check "Ola's lead now has the second car too" "$(q "SELECT count(*) FROM sales.lead_interest li JOIN sales.lead l ON l.id = li.lead_id WHERE l.customer_id = '$OLA'")" "2"
FIN="{\"dealType\":\"outside_finance\",\"sellingPrice\":\"15995\",\"discount\":\"0\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"150\"}],\"downPayment\":\"2000\",\"paymentMethod\":\"card\",\"contractDate\":\"$TODAY\",\"odometerOut\":81300,\"financing\":{\"lenderId\":\"$BANK\",\"apr\":\"9.9\",\"termMonths\":48,\"payment\":\"380.00\",\"lenderDiscount\":\"300\"}}"
post $CJ2 "$FIN" /api/deals/$DL2; post $CJ '{}' /api/deals/$DL2/funded; check "can't fund before finalizing" "$(code)" "[409]"
post $CJ '{}' /api/deals/$DL2/finalize; check "finalize financed deal" "$(code)" "[200]"
post $CJ2 '{}' /api/deals/$DL2/funded; check "sales can't mark funded" "$(code)" "[403]"
post $CJ '{}' /api/deals/$DL2/funded; check "funded: lender paid 15144.69 - 300" "$(field amount)" "14844.69"
post $CJ '{}' /api/deals/$DL2/funded; check "funded only once" "$(code)" "[409]"
check "contracts in transit cleared" "$(q "SELECT sum(l.debit - l.credit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$DL2' AND l.posting_code = 'CONTRACTS_IN_TRANSIT'")" "0.00"

# --- unwind (with a trade-in, on the floored car's deal we make next) ---
post $CJ2 "{\"inventoryUnitId\":\"$U3\",\"dealType\":\"cash\",\"buyerId\":\"$NIA\"}" /api/deals; DL3=$(id)
TR='{"vin":"ZZF00000000000009","modelYear":2012,"make":"Ford","model":"Focus","odometer":150000,"allowance":"3000","acv":"2500","payoff":"0"}'
post $CJ "{\"dealType\":\"cash\",\"sellingPrice\":\"15995\",\"discount\":\"0\",\"taxRatePercent\":\"6.25\",\"fees\":[],\"downPayment\":\"13807.19\",\"paymentMethod\":\"cash\",\"contractDate\":\"$TODAY\",\"odometerOut\":81300,\"tradeTaxCredit\":true,\"trade\":$TR}" /api/deals/$DL3
check "trade deal saved" "$(code)" "[200]"
post $CJ '{}' /api/deals/$DL3/finalize; check "trade deal finalized" "$(code)" "[200]"; TU=$(q "SELECT resulting_inventory_unit_id FROM sales.deal_trade_in WHERE deal_id = '$DL3'")
post $CJ2 '{"reason":"changed their mind"}' /api/deals/$DL3/unwind; check "sales can't unwind" "$(code)" "[403]"
post $CJ '{"reason":"x"}' /api/deals/$DL3/unwind; check "unwind needs a reason" "$(code)" "[400]"
q "INSERT INTO sales.inventory_cost_entry (inventory_unit_id, cost_type, amount, description) VALUES ('$TU', 'recon', 50, 'tires')" >/dev/null
post $CJ '{"reason":"changed their mind"}' /api/deals/$DL3/unwind; check "trade worked on: unwind refused" "$(code) $(field error)" "[409] trade_has_history"
q "DELETE FROM sales.inventory_cost_entry WHERE inventory_unit_id = '$TU'" >/dev/null
post $CJ '{"reason":"changed their mind"}' /api/deals/$DL3/unwind; check "unwind" "$(code)" "[200]"
check "deal unwound, car available, trade gone" "$(q "SELECT d.status||' '||u.status||' '||coalesce(u.sold_date::text,'-')||' '||(SELECT count(*) FROM sales.inventory_unit WHERE id = '$TU') FROM sales.deal d JOIN sales.inventory_unit u ON u.id = d.inventory_unit_id WHERE d.id = '$DL3'")" "unwound available - 0"
check "the deal's books net to zero" "$(q "SELECT count(*) FROM (SELECT l.posting_code FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$DL3' GROUP BY 1 HAVING sum(l.debit - l.credit) <> 0) x")" "0"
check "Nia keeps her other purchase: still sold" "$(q "SELECT status FROM sales.lead WHERE customer_id = '$NIA' ORDER BY received_at DESC LIMIT 1")" "sold"
post $CJ2 "{\"inventoryUnitId\":\"$U3\",\"dealType\":\"cash\",\"buyerId\":\"$OLA\"}" /api/deals; check "car can go on a new deal" "$(code)" "[200]"
# unwind the floored car's sale: the floorplan is owed again
post $CJ '{"reason":"financing fell through"}' /api/deals/$DL1/unwind
check "floorplan owed again" "$(q "SELECT floorplan_amount FROM sales.inventory_unit WHERE id = '$U1'")" "8000.00"
check "Nia back to visited (no other deal stands)" "$(q "SELECT string_agg(status, ',' ORDER BY received_at) FROM sales.lead WHERE customer_id = '$NIA'")" "shown,shown"
check "every entry still balances" "$(q "SELECT count(*) FROM (SELECT entry_id FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' GROUP BY 1 HAVING sum(debit) <> sum(credit)) x")" "0"

# --- salesperson, lost reason ---
get $CJ2 /api/staff; check "staff list" "$(grep -o '"name":"[^"]*"' <<<"$R" | cut -d'"' -f4 | paste -sd, -)" "Olive Owner,Sam Sales"
post $CJ2 "{\"userId\":\"$OWN\"}" /api/customers/$OLA/lead/assign; get $CJ2 "/api/customers?q=Ola"
check "salesperson on the list" "$(field salesperson)" "Olive Owner"
post $CJ2 '{"userId":"00000000-0000-0000-0000-000000000001"}' /api/customers/$OLA/lead/assign; check "assign a stranger refused" "$(code)" "[400]"
post $CJ2 "{\"customer\":{\"firstName\":\"Lou\",\"lastName\":\"Lost\"},\"lead\":{\"source\":\"phone\"}}" /api/leads; LOU=$(id)
post $CJ2 '{"status":"lost","lostReason":"bought elsewhere"}' /api/customers/$LOU/lead
check "lost reason kept" "$(q "SELECT status||' '||lost_reason FROM sales.lead WHERE customer_id = '$LOU'")" "lost bought elsewhere"
post $CJ2 '{"source":"cargurus"}' /api/customers/$LOU/lead/source
check "lead source changed" "$(q "SELECT source FROM sales.lead WHERE customer_id = '$LOU'")" "cargurus"
post $CJ2 '{"source":"myspace"}' /api/customers/$LOU/lead/source; check "unknown lead source refused" "$(code)" "[400]"
post $CJ2 '{"source":"phone"}' /api/customers/$LOU/lead/source # back, for the home pies below
# a car with leads can still be deleted (interests go with it)
post $CJ "{\"vin\":\"ZZF00000000000004\",$CAR,\"purchasePrice\":\"5000\",\"paidStatus\":\"paid\"}" /api/inventory; U4=$(id)
post $CJ2 "{\"inventoryUnitId\":\"$U4\"}" /api/customers/$LOU/interests
post $CJ '{}' /api/inventory/$U4/delete; check "delete a car with interested leads" "$(code)" "[200]"

get $CJ2 /api/deals/pipeline
check "home pies: deals by status" "$(grep -o '"dealStatus":\[[^]]*\]' <<<"$R" | grep -o '"key":"[a-z]*","n":[0-9]*' | sort | tr -d '"' | paste -sd' ' -)" "key:finalized,n:1 key:quote,n:1 key:unwound,n:2"
check "home pies: lead sources" "$(grep -o '"leadSource":\[[^]]*\]' <<<"$R" | grep -o '"key":"[a-z_]*","n":[0-9]*' | sort | tr -d '"' | paste -sd' ' -)" "key:phone,n:2 key:walk_in,n:2 key:website,n:1"

# --- paperwork: logo, wording, PDFs ---
base64 -d > "$PNG" <<<'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEUlEQVR4nGM4YGCAFTEMLQkARmxIAeJ265UAAAAASUVORK5CYII='
c -b $CJ2 -H "$H" -F "logo=@$PNG;type=image/png" $B/api/admin/rooftop/logo; check "sales can't change the logo" "$(code)" "[403]"
c -b $CJ -H "$H" -F "logo=@$PNG;type=image/png" $B/api/admin/rooftop/logo; check "logo uploaded" "$(code)" "[200]"
c -b $CJ -H "$H" -F "logo=@$CJ;type=image/png" $B/api/admin/rooftop/logo; check "not an image refused" "$(code)" "[415]"
c -o /dev/null -b $CJ -H "$H" $B/api/admin/rooftop/logo; check "logo served" "$(code)" "[200]"
post $CJ '{"html":"<p onclick=\"x()\">Sold <strong>as shown</strong><script>alert(1)</script></p><img src=x>"}' /api/admin/rooftop/paperwork/sale_terms
check "wording cleaned" "$(field html)" "<p>Sold <strong>as shown</strong></p>"
post $CJ '{"html":"<ul><li>3 days</li></ul>"}' /api/admin/rooftop/paperwork/return_policy
post $CJ '{"html":"<p> </p>"}' /api/admin/rooftop/paperwork/return_policy
check "empty wording removed" "$(q "SELECT string_agg(kind, ',') FROM sales.document_text WHERE dealership_id = '$D'")" "sale_terms"
post $CJ2 '{"html":"<p>x</p>"}' /api/admin/rooftop/paperwork/privacy_notice; check "sales can't change wording" "$(code)" "[403]"
for doc in packet bill_of_sale buyers_guide privacy_notice; do
  curl -sk -b $CJ2 -o "$PDF" -w '%{http_code} %{content_type}' "$B/api/deals/$DL3/paperwork.pdf?doc=$doc&dealership=$D" > "$PNG.out"
  check "$doc PDF" "$(cat "$PNG.out") $(head -c 5 "$PDF")" "200 application/pdf %PDF-"
done
rm -f "$PNG.out"
# the rooftop's own documents
post $CJ2 '{"title":"We owe","html":"<p>x</p>","inPacket":true,"signatures":true}' /api/admin/rooftop/documents; check "sales can't add a document" "$(code)" "[403]"
post $CJ '{"title":"We owe","html":"<p>{{buyer.ssn}}</p>","inPacket":true,"signatures":true}' /api/admin/rooftop/documents
check "unknown field refused" "$(field error) $(field field) $(code)" "unknown_field buyer.ssn [400]"
post $CJ '{"title":"We owe","html":"<p>We owe {{buyer.name}} a detail on <b>{{vehicle.vin}}</b>.</p>","inPacket":true,"signatures":true}' /api/admin/rooftop/documents
DOC=$(id); check "document added" "$(code)" "[200]"
post $CJ "{\"id\":\"$DOC\",\"title\":\"We Owe\",\"html\":\"<p>We owe {{buyer.name}}.</p>\",\"inPacket\":true,\"signatures\":false}" /api/admin/rooftop/documents
check "document updated" "$(q "SELECT title || ' ' || signatures FROM sales.custom_document WHERE id = '$DOC'")" "We Owe false"
get $CJ2 /api/deals/$DL3; check "deal lists the document" "$(grep -o "\"documents\":\[{\"id\":\"$DOC\",\"title\":\"We Owe\"}\]" <<<"$R" | wc -l | tr -d ' ')" "1"
curl -sk -b $CJ2 -o "$PDF" -w '%{http_code}' "$B/api/deals/$DL3/paperwork.pdf?doc=$DOC&dealership=$D" > "$PNG.out"
check "document PDF" "$(cat "$PNG.out") $(head -c 5 "$PDF")" "200 %PDF-"
post $CJ '{}' /api/admin/rooftop/documents/$DOC/delete; check "document deleted" "$(code)" "[200]"
curl -sk -b $CJ2 -o /dev/null -w '%{http_code}' "$B/api/deals/$DL3/paperwork.pdf?doc=$DOC&dealership=$D" > "$PNG.out"
check "deleted document 404" "$(cat "$PNG.out")" "404"
rm -f "$PNG.out"
curl -sk -b $CJ2 -o "$PDF" -w '%{http_code}' "$B/api/inventory/$U2/buyers-guide.pdf?dealership=$D" > /dev/null
check "Buyers Guide from inventory, marked printed" "$(head -c 5 "$PDF") $(q "SELECT buyers_guide_printed_at IS NOT NULL FROM sales.inventory_unit WHERE id = '$U2'")" "%PDF- t"
post $CJ '{}' /api/admin/rooftop/logo/delete; get $CJ /api/admin/rooftop/logo; check "logo removed" "$(code)" "[404]"
echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
