#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of customers and the deal desk (cash and outside finance) on a throwaway "ZZ Test" org.
# Checks the money: deal totals, the sale posted to the books, floorplan payoff. Cleans up after itself.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2e01; D=00000000-0000-0000-0000-0000000e2ed1
OWN=00000000-0000-0000-0000-0000000e2e0a; SAL=00000000-0000-0000-0000-0000000e2e0b
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
# test passwords are random on every run: these throwaway accounts are deleted at the end
PW_OWNER=$(tok); PW_SALES=$(tok);
login() { printf '{"email":"%s","password":"%s"}' "$1" "$2"; }
T1=$(tok); T2=$(tok); CJ=$(mktemp); CJ2=$(mktemp)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2e.example';
-- on a dev machine every browser shares one address with these tests: don't leave the sign-in limiter full
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%' OR key LIKE '%/two-factor/%';
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM sales.deal WHERE dealership_id = '$D';
DELETE FROM sales.inventory_cost_entry WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM sales.lead_interest WHERE dealership_id = '$D';
DELETE FROM sales.lead WHERE dealership_id = '$D';
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZT%';
DELETE FROM sales.lender WHERE organization_id = '$ORG';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id IN (SELECT id FROM platform.dealership WHERE organization_id = '$ORG');
DELETE FROM platform.password_link WHERE user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.user_role WHERE dealership_id IN (SELECT id FROM platform.dealership WHERE organization_id = '$ORG');
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM comm.message WHERE dealership_id IN (SELECT id FROM platform.dealership WHERE organization_id = '$ORG');
DELETE FROM comm.settings WHERE dealership_id IN (SELECT id FROM platform.dealership WHERE organization_id = '$ORG');
DELETE FROM platform.dealership WHERE organization_id = '$ORG';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -f "$CJ" "$CJ2"
}
trap cleanup EXIT
pw() { printf '{"token":"%s","password":"%s"}' "$1" "$2"; }
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); printf '%s' "$R"; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Test');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Test Motors', 'America/Chicago', 'TX', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e2e.example', 'Olive', 'Owner'), ('$SAL', '$ORG', 'sam@e2e.example', 'Sam', 'Sales');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$SAL', '$D', id FROM platform.role WHERE code = 'sales';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$SAL', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
INSERT INTO sales.lender (organization_id, name, lender_type) VALUES ('$ORG', 'ZZ Floorplan', 'floorplan');
SQL
LENDER=$($PSQL -c "SELECT id FROM sales.lender WHERE organization_id = '$ORG'")
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T1 $PW_OWNER)" $B/api/password-link/use
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T2 $PW_SALES)" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "$(login owner@e2e.example $PW_OWNER)" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "$(login sam@e2e.example $PW_SALES)" $B/api/auth/sign-in/email
$PSQL -c "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e2e.example'" >/dev/null
H="x-dealership-id: $D"
TODAY=$($PSQL -c "SELECT (now() AT TIME ZONE 'America/Chicago')::date")
id() { sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"; }
post() { c -b "$1" -H "$H" -X POST -H "$J" -d "$2" "$B$3" >/dev/null; }
get() { c -b "$1" -H "$H" "$B$2" >/dev/null; }
BASE='"modelYear":2018,"make":"Toyota","model":"Camry","odometer":81230,"source":"auction","purchaseDate":"2026-11-20"'

# stock: car 1 paid 10,000; car 2 floored 9,000 of 12,000; car 3 not priced
post $CJ "{\"vin\":\"ZZT00000000000011\",$BASE,\"purchasePrice\":\"10000\",\"paidStatus\":\"paid\",\"status\":\"available\",\"listPrice\":\"15995\"}" /api/inventory; U1=$(id)
post $CJ "{\"vin\":\"ZZT00000000000012\",$BASE,\"purchasePrice\":\"12000\",\"paidStatus\":\"floored\",\"floorplanLenderId\":\"$LENDER\",\"floorplanAmount\":\"9000\",\"status\":\"available\",\"listPrice\":\"17995\"}" /api/inventory; U2=$(id)
post $CJ "{\"vin\":\"ZZT00000000000013\",$BASE,\"purchasePrice\":\"5000\",\"paidStatus\":\"paid\",\"status\":\"available\"}" /api/inventory; U3=$(id)

post $CJ2 '{"firstName":"Maria","lastName":"Lopez","phone":"(512) 555-0123","email":"Maria@Example.com","address":{"line1":"100 Main St","city":"Austin","state":"TX","postalCode":"78701"}}' /api/customers
echo "1 sales adds customer:       $R"; C1=$(id)
post $CJ2 '{"firstName":"Bad","lastName":"Phone","phone":"555-01"}' /api/customers; echo "2 bad phone:                 $R"
get $CJ2 "/api/customers?q=5550123"; echo "3 search by phone:           $(grep -o '"display_name":"[^"]*","phone":"[^"]*","email":"[^"]*"' <<<"$R") $(grep -o '\[[0-9]*\]$' <<<"$R")"
post $CJ2 "{\"inventoryUnitId\":\"$U3\",\"dealType\":\"cash\",\"buyerId\":\"$C1\"}" /api/deals; echo "4 deal on unpriced car:      $R"
post $CJ2 "{\"inventoryUnitId\":\"$U1\",\"dealType\":\"cash\",\"buyerId\":\"$C1\"}" /api/deals; echo "5 sales starts cash deal:    $R"; DL1=$(id)
post $CJ2 "{\"inventoryUnitId\":\"$U1\",\"dealType\":\"cash\",\"buyerId\":\"$C1\"}" /api/deals; echo "6 2nd deal same car:         $R"
echo "7 car 1 status:              $($PSQL -c "SELECT status FROM sales.inventory_unit WHERE id = '$U1'")"
get $CJ2 /api/deals/$DL1; echo "8 sales sees deal:           $(grep -o '"totals":{[^}]*}' <<<"$R") gross=$(grep -o '"gross":[^,]*' <<<"$R") showCost=$(grep -o '"showCost":[a-z]*' <<<"$R")"
DESK="{\"dealType\":\"cash\",\"sellingPrice\":\"15995\",\"discount\":\"500\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"150\"},{\"code\":\"title_fee\",\"amount\":\"33\"},{\"code\":\"registration_fee\",\"amount\":\"51.75\"}],\"downPayment\":\"16698.19\",\"paymentMethod\":\"check\",\"contractDate\":\"$TODAY\",\"odometerOut\":81300}"
post $CJ2 "${DESK/16698.19/16800}" /api/deals/$DL1; echo "9 down more than total:      $R"
post $CJ2 "$DESK" /api/deals/$DL1; echo "10 sales saves desk:         $R"
get $CJ /api/deals/$DL1; echo "11 owner sees:               $(grep -o '"totals":{[^}]*}' <<<"$R") gross=$(grep -o '"gross":"[^"]*"' <<<"$R") missing=$(grep -o '"missing":\[[^]]*\]' <<<"$R")"
post $CJ2 '{}' /api/deals/$DL1/finalize; echo "12 sales finalizes:          $R"
post $CJ '{}' /api/deals/$DL1/finalize; echo "13 owner finalizes:          $R"
post $CJ2 "$DESK" /api/deals/$DL1; echo "14 change after finalize:    $R"
get $CJ2 /api/inventory/$U1; echo "15b car page shows deal:    $(grep -o '"deal":{[^}]*}' <<<"$R")"
echo "15 car 1 after:              $($PSQL -c "SELECT status||' '||sold_date FROM sales.inventory_unit WHERE id = '$U1'")"

# outside finance, buyer added on the spot
post $CJ '{"name":"ZZ Credit Union","lenderType":"credit_union"}' /api/lenders; FL=$(id)
post $CJ2 "{\"inventoryUnitId\":\"$U2\",\"dealType\":\"outside_finance\",\"newBuyer\":{\"firstName\":\"Joe\",\"lastName\":\"Buyer\",\"phone\":\"512.555.0199\"}}" /api/deals; echo "16 deal + new buyer:         $R"; DL2=$(id)
post $CJ '{}' /api/deals/$DL2/finalize; echo "17 finalize, no lender yet:  $R"
FIN="{\"dealType\":\"outside_finance\",\"sellingPrice\":\"17995\",\"discount\":\"0\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"150\"}],\"downPayment\":\"2000\",\"paymentMethod\":\"card\",\"contractDate\":\"$TODAY\",\"odometerOut\":81400,\"financing\":{\"lenderId\":\"$FL\",\"apr\":\"12.9\",\"termMonths\":60,\"payment\":\"390.00\",\"lenderDiscount\":\"495\"}}"
post $CJ2 "$FIN" /api/deals/$DL2; echo "18 desk with lender:         $R"
post $CJ '{}' /api/deals/$DL2/finalize; echo "19 owner finalizes:          $R"
get $CJ /api/deals/$DL2; echo "20 financed deal:            $(grep -o '"totals":{[^}]*}' <<<"$R")"

# cancel a quote
$PSQL -c "UPDATE sales.inventory_unit SET list_price = 7995 WHERE id = '$U3'" >/dev/null
post $CJ2 "{\"inventoryUnitId\":\"$U3\",\"dealType\":\"cash\",\"buyerId\":\"$C1\"}" /api/deals; DL3=$(id)
post $CJ2 '{}' /api/deals/$DL3/cancel; echo "21 cancel quote:             $R, car 3 now $($PSQL -c "SELECT status FROM sales.inventory_unit WHERE id = '$U3'")"
get $CJ2 "/api/deals?status=all"; echo "22 deal list (sales):        $(grep -o '"deal_number":"[^"]*","deal_type":"[^"]*","status":"[^"]*"' <<<"$R" | tr '\n' ' ') front_gross=$(grep -o '"front_gross":[^,]*' <<<"$R" | sort -u | tr '\n' ' ')"
get $CJ "/api/customers/$C1"; echo "23 customer page:            $(grep -o '"phone":"[^"]*","phoneType":"[^"]*","email":"[^"]*"' <<<"$R") deals=$(grep -o '"deal_number"' <<<"$R" | wc -l | tr -d ' ')"

echo "24 db: each sale entry balances: $($PSQL -c "SELECT string_agg(e.description||' D '||sum_d||' C '||sum_c, ' | ') FROM (SELECT entry_id, sum(debit) sum_d, sum(credit) sum_c FROM platform.accounting_line GROUP BY 1) x JOIN platform.accounting_entry e ON e.id = x.entry_id WHERE e.dealership_id = '$D' AND e.journal_code = 'SALES'")"
echo "25 db: books by code:        $($PSQL -c "SELECT string_agg(posting_code||' '||(sum_d-sum_c), ', ' ORDER BY posting_code) FROM (SELECT posting_code, sum(debit) sum_d, sum(credit) sum_c FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id=l.entry_id WHERE e.dealership_id='$D' GROUP BY 1) x")"
echo "26 db: deals:                $($PSQL -c "SELECT string_agg(deal_number||' '||status||' tax '||sales_tax||' down '||total_down||' fin '||coalesce(amount_financed::text,'-')||' front '||coalesce(front_gross::text,'-')||' back '||coalesce(back_gross::text,'-'), '; ' ORDER BY deal_number) FROM sales.deal WHERE dealership_id = '$D'")"
echo "27 db: outbox:               $($PSQL -c "SELECT string_agg(event_type, ', ' ORDER BY seq) FROM platform.outbox_event WHERE dealership_id='$D' AND event_type IN ('deal.finalized','inventory.unit_sold')")"

# Admin → Rooftop
ROOF='{"name":"ZZ Test Motors","legalName":"ZZ Test Motors LLC","addressLine1":"1 Test Way","addressLine2":"","city":"Austin","state":"TX","postalCode":"78701","phone":"(512) 555-0100","dealerLicenseNo":"P12345","dealerLicenseExpires":"2027-06-30","taxId":"12-3456789","timezone":"America/Chicago","defaultDocFee":"175","salesTaxRate":"6.25"}'
get $CJ2 /api/admin/rooftop; echo "28 sales opens rooftop:      $R"
get $CJ /api/admin/rooftop; echo "29 owner opens rooftop:      $(cut -c1-120 <<<"$R")"
post $CJ "${ROOF/(512) 555-0100/555}" /api/admin/rooftop; echo "30 bad phone:                $R"
post $CJ "${ROOF/78701/7870}" /api/admin/rooftop; echo "31 bad ZIP:                  $R"
post $CJ "$ROOF" /api/admin/rooftop; echo "32 owner saves:              $R"
post $CJ2 "$ROOF" /api/admin/rooftop; echo "33 sales saves:              $R"
echo "34 db: rooftop:              $($PSQL -c "SELECT concat_ws(' | ', legal_name, phone, city, dealer_license_no, dealer_license_expires, tax_id, default_doc_fee, sales_tax_rate) FROM platform.dealership WHERE id = '$D'")"
echo "35 db: audit (changed only): $($PSQL -c "SELECT string_agg(k, ',' ORDER BY k) FROM platform.audit_log a, jsonb_object_keys(a.changed_fields::jsonb) k WHERE a.dealership_id = '$D' AND a.table_name = 'dealership'")"
post $CJ2 "{\"inventoryUnitId\":\"$U3\",\"dealType\":\"cash\",\"buyerId\":\"$C1\"}" /api/deals; DL4=$(id)
get $CJ /api/deals/$DL4; echo "36 new deal uses new doc fee: $(grep -o '"fees":\[[^]]*\]' <<<"$R" | grep -o '"amount":"[^"]*"') tax rate $(grep -o '"sales_tax_rate":"[^"]*"' <<<"$R")"

# Trade-in (rooftop now: doc fee 175, tax 6.25 %). Car 4 cost 12,000, financed; trade allowance 6,000, ACV 5,200, payoff 2,500
post $CJ "{\"vin\":\"ZZT00000000000014\",$BASE,\"purchasePrice\":\"12000\",\"paidStatus\":\"paid\",\"status\":\"available\",\"listPrice\":\"18995\"}" /api/inventory; U4=$(id)
post $CJ2 "{\"inventoryUnitId\":\"$U4\",\"dealType\":\"outside_finance\",\"buyerId\":\"$C1\"}" /api/deals; DL5=$(id)
TR='{"vin":"ZZT00000000000021","modelYear":2015,"make":"Honda","model":"Fit","odometer":120400,"allowance":"6000","acv":"9999","payoff":"2500","payoffLender":"ZZ Bank"}'
TDESK="{\"dealType\":\"outside_finance\",\"sellingPrice\":\"18995\",\"discount\":\"0\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"175\"}],\"downPayment\":\"1000\",\"paymentMethod\":\"cash\",\"contractDate\":\"$TODAY\",\"odometerOut\":81300,\"financing\":{\"lenderId\":\"$FL\",\"apr\":\"7.9\",\"termMonths\":60,\"payment\":\"313.20\"},\"tradeTaxCredit\":true,\"trade\":$TR}"
post $CJ2 "${TDESK/ZZT00000000000021/ZZT00000000000014}" /api/deals/$DL5; echo "37 trade = car being sold:   $R"
post $CJ2 "${TDESK/\"payoffLender\":\"ZZ Bank\"/\"payoffLender\":\"\"}" /api/deals/$DL5; echo "38 payoff without lender:   $R"
post $CJ2 "$TDESK" /api/deals/$DL5; echo "39 sales saves trade:        $R"
get $CJ /api/deals/$DL5; echo "40 acv from sales ignored:   $(grep -o '"acv":[^,]*' <<<"$R") missing=$(grep -o '"missing":\[[^]]*\]' <<<"$R")"
post $CJ2 '{}' /api/deals/$DL5/finalize >/dev/null; post $CJ '{}' /api/deals/$DL5/finalize; echo "41 finalize w/o ACV:         $R"
post $CJ "${TDESK/9999/5200}" /api/deals/$DL5; echo "42 manager sets ACV:         $R"
post $CJ2 "${TDESK/\"acv\":\"9999\",/}" /api/deals/$DL5; echo "43 sales saves again:        $R"
get $CJ /api/deals/$DL5; echo "44 desk:                     $(grep -o '"acv":[^,]*' <<<"$R") gross=$(grep -o '"gross":"[^"]*"' <<<"$R") $(grep -o '"totals":{[^}]*}' <<<"$R")"
post $CJ '{}' /api/deals/$DL5/finalize; echo "45 owner finalizes:          $R"
TS=$(grep -o '"tradeStockNumber":"[^"]*"' <<<"$R" | cut -d'"' -f4)
echo "46 db: trade in stock:       $($PSQL -c "SELECT iu.stock_number||' '||iu.status||' cost '||l.total_cost||' miles '||iu.odometer_in||' source '||a.source||' from '||c.customer_number FROM sales.inventory_unit iu JOIN sales.v_inventory_list l ON l.id = iu.id JOIN sales.vehicle_acquisition a ON a.id = iu.acquisition_id JOIN master.customer c ON c.id = a.seller_customer_id WHERE iu.stock_number = '$TS' AND iu.dealership_id = '$D'")"
echo "47 db: trade sale entry:     $($PSQL -c "SELECT string_agg(posting_code||' '||control_number||' D'||debit||' C'||credit, '; ' ORDER BY posting_code, debit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$DL5'") | balanced: $($PSQL -c "SELECT sum(debit) = sum(credit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$DL5'")"
# the same trade VIN again, while that car is still in stock
post $CJ "{\"dealType\":\"cash\",\"sellingPrice\":\"7995\",\"discount\":\"0\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"175\"}],\"downPayment\":\"7607.19\",\"paymentMethod\":\"cash\",\"contractDate\":\"$TODAY\",\"odometerOut\":81300,\"tradeTaxCredit\":true,\"trade\":{\"vin\":\"ZZT00000000000021\",\"modelYear\":2015,\"make\":\"Honda\",\"model\":\"Fit\",\"odometer\":120500,\"allowance\":\"1000\",\"acv\":\"1000\"}}" /api/deals/$DL4; echo "48 same trade, other deal:   $R"
post $CJ '{}' /api/deals/$DL4/finalize; echo "49 finalize: trade in stock: $R"

# Rooftops: list and add (owners only)
get $CJ2 /api/admin/rooftops; echo "50 sales lists rooftops:     $R"
post $CJ '{"name":"ZZ North","state":"TX","timezone":"America/Chicago","defaultDocFee":"150","salesTaxRate":"6.25"}' /api/admin/rooftops; echo "51 owner adds rooftop:       $R"; RT=$(id)
post $CJ '{"name":"","state":"XX","timezone":"America/Chicago","defaultDocFee":"0","salesTaxRate":"0"}' /api/admin/rooftops; echo "52 bad input:                 $(cut -c1-120 <<<"$R")"
get $CJ /api/admin/rooftops; echo "53 list:                      $(grep -o '"name":"[^"]*"' <<<"$R" | tr '\n' ' ')"
echo "54 db: owner at new rooftop: $($PSQL -c "SELECT r.code||' same group '||(d.organization_id = '$ORG') FROM platform.user_role ur JOIN platform.role r ON r.id = ur.role_id JOIN platform.dealership d ON d.id = ur.dealership_id WHERE ur.dealership_id = '$RT'")"
R=$(curl -sk -b $CJ -H "x-dealership-id: $RT" -w ' [%{http_code}]' $B/api/admin/rooftop); echo "55 owner opens new rooftop:  $(cut -c1-120 <<<"$R")"

# Home sales chart: 12 months, this month has the 3 finalized test deals
get $CJ /api/deals/monthly; echo "56 owner monthly:           months=$(grep -o '"month"' <<<"$R" | wc -l | tr -d ' ') last=$(grep -o '{"month":"[^}]*}\],"showCost":[a-z]*' <<<"$R")"
get $CJ2 /api/deals/monthly; echo "57 sales monthly:           last=$(grep -o '{"month":"[^}]*}\],"showCost":[a-z]*' <<<"$R")"

# a car that's been on a deal can't be deleted
post $CJ '{}' /api/inventory/$U1/delete; echo "58 delete sold car:          $R"
