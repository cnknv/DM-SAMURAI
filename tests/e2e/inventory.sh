#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the inventory API on a throwaway "ZZ Test" org. Cleans up after itself.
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
DELETE FROM sales.inventory_cost_entry WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZT%';
DELETE FROM sales.lender WHERE organization_id = '$ORG';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE id = '$D';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -f "$CJ" "$CJ2"
}
trap cleanup EXIT
pw() { printf '{"token":"%s","password":"%s"}' "$1" "$2"; }
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); printf '%s' "$R"; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Test');
INSERT INTO platform.dealership (id, organization_id, name, timezone) VALUES ('$D', '$ORG', 'ZZ Test Motors', 'America/Chicago');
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
add() { c -b $CJ -H "$H" -X POST -H "$J" -d "$1" $B/api/inventory; }
BASE='"modelYear":2018,"make":"Toyota","model":"Camry","trim":"SE","odometer":81230,"source":"auction","purchaseDate":"2026-11-20"'

echo "1 empty list:            $(c -b $CJ -H "$H" $B/api/inventory)"
echo "2 kpis empty:            $(c -b $CJ -H "$H" $B/api/inventory/kpis)"
add "{\"vin\":\"ZZT00000000000001\",$BASE,\"purchasePrice\":\"14100\",\"buyerFee\":\"395.50\",\"otherFees\":\"60\",\"paidStatus\":\"paid\",\"status\":\"in_transit\"}" >/dev/null; echo "3 add paid (auto #):     $R"
U1=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R")
add "{\"vin\":\"ZZT00000000000002\",$BASE,\"engine\":\"2.5L 4-cyl\",\"drivetrain\":\"FWD\",\"fuelType\":\"hybrid\",\"purchasePrice\":\"10000\",\"buyerFee\":\"0.10\",\"paidStatus\":\"floored\",\"floorplanLenderId\":\"$LENDER\",\"floorplanAmount\":\"9000\",\"status\":\"available\",\"listPrice\":\"13495\",\"stockNumber\":\"A-77\"}" >/dev/null; echo "4 add floored, own #:    $R"
U2=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R")
add "{\"vin\":\"ZZT00000000000001\",$BASE,\"purchasePrice\":\"1\",\"paidStatus\":\"paid\",\"status\":\"available\"}" >/dev/null; echo "5 same VIN again:        $R"
add "{\"vin\":\"ZZT00000000000003\",$BASE,\"purchasePrice\":\"1\",\"paidStatus\":\"paid\",\"status\":\"available\",\"stockNumber\":\"A-77\"}" >/dev/null; echo "6 stock # taken:         $R"
add "{\"vin\":\"ZZT00000000000004\",$BASE,\"fuelType\":\"steam\",\"purchasePrice\":\"1\",\"paidStatus\":\"paid\",\"status\":\"available\"}" >/dev/null; echo "6b unknown fuel:         $R"
add "{\"vin\":\"ZZT00000000000003\",$BASE,\"purchasePrice\":\"1\",\"paidStatus\":\"floored\",\"status\":\"available\"}" >/dev/null; echo "7 floored w/o lender:    $(printf %s "$R" | cut -c1-120)"
add "{\"vin\":\"ZZT0000000000000O\",$BASE,\"purchasePrice\":\"12.345\",\"paidStatus\":\"paid\",\"status\":\"available\"}" >/dev/null; echo "8 bad VIN / money:       $(printf %s "$R" | cut -c1-200)"
echo "9 price + arrive:        $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"status":"available","listPrice":"17495","minPrice":"16495","lotLocation":"A5","keysCount":2,"buyersGuideType":"as_is","dealerWarrantyTerms":""}' $B/api/inventory/$U1)"
echo "10 price drop:           $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"status":"available","listPrice":"16995.00","minPrice":"16495","lotLocation":"A5","keysCount":2,"buyersGuideType":"as_is"}' $B/api/inventory/$U1)"
echo "11 cost vendor bill w/o vendor: $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"costType":"recon","description":"Brakes","amount":"412.50","paid":false}' $B/api/inventory/$U1/costs | cut -c1-120)"
echo "12 cost paid:            $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"costType":"recon","description":"Brakes","amount":"412.50","paid":true}' $B/api/inventory/$U1/costs)"
echo "13 cost zero:            $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"costType":"recon","description":"x","amount":"0","paid":true}' $B/api/inventory/$U1/costs | cut -c1-120)"
c -b $CJ -H "$H" $B/api/inventory/$U1 >/dev/null; echo "14 detail (owner):       $(cut -c1-600 <<<"$R")"
echo "15 list search 'camry':  $(c -b $CJ -H "$H" "$B/api/inventory?q=camry&sort=price" | grep -o '"stock_number":"[^"]*"' | tr '\n' ' ') $(grep -o '"total":[0-9]*' <<<"$R")"
echo "16 sales list (no cost): $(c -b $CJ2 -H "$H" $B/api/inventory | grep -o 'total_cost\|potential_gross\|min_price\|"showCost":[a-z]*' | sort | uniq -c | tr '\n' ' ')"
echo "17 sales kpis:           $(c -b $CJ2 -H "$H" $B/api/inventory/kpis)"
echo "18 sales detail:         $(c -b $CJ2 -H "$H" $B/api/inventory/$U2 | grep -o 'total_cost\|base_cost\|acquisition\|"showCost":[a-z]*' | sort | uniq -c | tr '\n' ' ')"
c -b $CJ2 -H "$H" -X POST -H "$J" -d "{\"vin\":\"ZZT00000000000004\",$BASE,\"purchasePrice\":\"1\",\"paidStatus\":\"paid\",\"status\":\"available\"}" $B/api/inventory >/dev/null; echo "19 sales add:            $R"
echo "20 bad filter:           $(c -b $CJ -H "$H" "$B/api/inventory?status=nope" | cut -c1-80)"
echo "21 db: books per code:   $($PSQL -c "SELECT string_agg(posting_code||' '||(sum_d-sum_c), ', ' ORDER BY posting_code) FROM (SELECT posting_code, sum(debit) sum_d, sum(credit) sum_c FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id=l.entry_id WHERE e.dealership_id='$D' GROUP BY 1) x")"
echo "22 db: unit costs:       $($PSQL -c "SELECT string_agg(stock_number||' cost '||total_cost||' recv '||coalesce(received_date::text,'-'), '; ') FROM sales.v_inventory_list WHERE dealership_id='$D'")"
echo "23 db: price history:    $($PSQL -c "SELECT string_agg(h.list_price||' by '||coalesce(u.first_name,'-'), ', ' ORDER BY h.changed_at) FROM sales.inventory_price_history h JOIN sales.inventory_unit iu ON iu.id=h.inventory_unit_id LEFT JOIN platform.app_user u ON u.id=h.changed_by WHERE iu.dealership_id='$D'")"
echo "24 db: outbox events:    $($PSQL -c "SELECT string_agg(event_type, ', ' ORDER BY seq) FROM platform.outbox_event WHERE dealership_id='$D'")"
# VIN lookup (calls NHTSA vPIC: needs internet, unless VIN_DECODER=off)
echo "25 vin decode:           $(c -b $CJ "$B/api/vin/4T1B11HK5JU123456")"
echo "25b vin decode, EV:      $(c -b $CJ "$B/api/vin/5YJ3E1EA7KF317000")"
echo "25c vin decode, F-150:   $(c -b $CJ "$B/api/vin/1FTEW1EP5JFA12345")"
echo "25d vin decode, Prius:   $(c -b $CJ "$B/api/vin/JTDKARFU4J3061234")"
echo "28 db: engine/drive/fuel: $($PSQL -c "SELECT string_agg(coalesce(engine,'-')||' | '||coalesce(drivetrain,'-')||' | '||coalesce(fuel_type,'-'), '; ' ORDER BY vin) FROM master.vehicle WHERE vin LIKE 'ZZT%'")"
echo "26 vin, bad format:      $(c -b $CJ "$B/api/vin/4T1B11HK5JU12345O")"
echo "27 vin, not signed in:   $(c "$B/api/vin/4T1B11HK5JU123456")"

# Delete a car: purchase and costs reversed, car gone, VIN free again
R=$(c -b $CJ -H "$H" -X POST -H "$J" -d "{\"vin\":\"ZZT00000000000099\",$BASE,\"purchasePrice\":\"8000\",\"buyerFee\":\"300\",\"paidStatus\":\"paid\",\"status\":\"available\",\"listPrice\":\"11995\"}" $B/api/inventory); UD=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R")
SD=$($PSQL -c "SELECT stock_number FROM sales.inventory_unit WHERE id = '$UD'")
c -b $CJ -H "$H" -X POST -H "$J" -d '{"costType":"recon","description":"Tires","amount":"640.25","paid":true}' $B/api/inventory/$UD/costs >/dev/null
echo "29 sales deletes car:    $(c -b $CJ2 -H "$H" -X POST -H "$J" -d '{}' $B/api/inventory/$UD/delete)"
echo "30 owner deletes car:    $(c -b $CJ -H "$H" -X POST -H "$J" -d '{}' $B/api/inventory/$UD/delete)"
echo "31 delete again:         $(c -b $CJ -H "$H" -X POST -H "$J" -d '{}' $B/api/inventory/$UD/delete)"
echo "32 db: car, costs gone:  $($PSQL -c "SELECT (SELECT count(*) FROM sales.inventory_unit WHERE id = '$UD')||' units, '||(SELECT count(*) FROM sales.inventory_cost_entry WHERE inventory_unit_id = '$UD')||' costs'")"
echo "33 db: stock #$SD books:  $($PSQL -c "SELECT count(DISTINCT e.id)||' entries ('||count(DISTINCT e.id) FILTER (WHERE e.reverses_entry_id IS NOT NULL)||' reversals), net '||coalesce(sum(l.debit - l.credit) FILTER (WHERE l.posting_code = 'VEHICLE_INVENTORY'), 0)||' inventory, '||coalesce(sum(l.debit - l.credit) FILTER (WHERE l.posting_code = 'BANK'), 0)||' bank' FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE l.control_number = '$SD' AND e.dealership_id = '$D'")"
echo "34 db: audit:            $($PSQL -c "SELECT action||' '||(changed_fields->>'stock_number')||' reversed '||(changed_fields->>'reversed_entries') FROM platform.audit_log WHERE record_id = '$UD'")"
R=$(c -b $CJ -H "$H" -X POST -H "$J" -d "{\"vin\":\"ZZT00000000000099\",$BASE,\"purchasePrice\":\"8000\",\"paidStatus\":\"paid\",\"status\":\"available\",\"listPrice\":\"11995\"}" $B/api/inventory); echo "35 same VIN added again: ${R: -5}"
