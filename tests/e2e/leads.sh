#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of leads vs customers on a throwaway "ZZ Test" org. A person is a customer once they sign for a car
# (deal contracted, funded or finalized); everyone else is a lead, even after a showroom visit. Cleans up after itself.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2e41; D=00000000-0000-0000-0000-0000000e2e4d; D2=00000000-0000-0000-0000-0000000e2e4e
SAL=00000000-0000-0000-0000-0000000e2e4b
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW=$(tok); T=$(tok); CJ=$(mktemp)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2e-leads.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
DELETE FROM platform.outbox_event WHERE dealership_id IN ('$D', '$D2');
DELETE FROM sales.lead_interest WHERE dealership_id IN ('$D', '$D2');
DELETE FROM sales.lead WHERE dealership_id IN ('$D', '$D2');
DELETE FROM sales.deal WHERE dealership_id IN ('$D', '$D2');
DELETE FROM sales.inventory_cost_entry WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id IN ('$D', '$D2'));
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id IN ('$D', '$D2'));
DELETE FROM sales.inventory_unit WHERE dealership_id IN ('$D', '$D2');
DELETE FROM sales.vehicle_acquisition WHERE dealership_id IN ('$D', '$D2');
DELETE FROM platform.accounting_entry WHERE dealership_id IN ('$D', '$D2');
DELETE FROM comm.message WHERE dealership_id IN ('$D', '$D2');
DELETE FROM master.customer WHERE dealership_id IN ('$D', '$D2');
DELETE FROM master.vehicle WHERE vin LIKE 'ZZL%';
DELETE FROM platform.document_counter WHERE dealership_id IN ('$D', '$D2');
DELETE FROM platform.audit_log WHERE dealership_id IN ('$D', '$D2');
DELETE FROM platform.password_link WHERE user_id = '$SAL';
DELETE FROM platform.user_role WHERE user_id = '$SAL';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM comm.settings WHERE dealership_id IN ('$D', '$D2');
DELETE FROM platform.dealership WHERE organization_id = '$ORG';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -f "$CJ"
}
trap cleanup EXIT
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); }
H="x-dealership-id: $D"
post() { c -b $CJ -H "${3:-$H}" -X POST -H "$J" -d "$1" "$B$2"; }
get() { c -b $CJ -H "${2:-$H}" "$B$1"; }
id() { sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"; }
names() { grep -o '"display_name":"[^"]*"' <<<"$R" | cut -d'"' -f4 | sort | paste -sd, -; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails+1)); fi; }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Test');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate) VALUES
  ('$D', '$ORG', 'ZZ Lead Motors', 'America/Chicago', 'TX', 150, 6.25), ('$D2', '$ORG', 'ZZ Other Lot', 'America/Chicago', 'TX', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES ('$SAL', '$ORG', 'sam@e2e-leads.example', 'Sam', 'Sales');
INSERT INTO platform.user_role SELECT '$SAL', d, id FROM platform.role, unnest(ARRAY['$D', '$D2']::uuid[]) d WHERE code IN ('sales', 'office');
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$SAL', 'invite', sha256(convert_to('$T', 'UTF8')), now() + interval '1 hour');
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T\",\"password\":\"$PW\"}" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"sam@e2e-leads.example\",\"password\":\"$PW\"}" $B/api/auth/sign-in/email

CAR='"modelYear":2019,"make":"Honda","model":"Civic","odometer":50000,"source":"auction","purchaseDate":"2026-11-20","purchasePrice":"9000","paidStatus":"paid","status":"available","listPrice":"13995"'
post "{\"vin\":\"ZZL00000000000001\",$CAR}" /api/inventory; U1=$(id)
post "{\"vin\":\"ZZL00000000000002\",$CAR}" /api/inventory "x-dealership-id: $D2"; OTHER=$(id)
post "{\"vin\":\"ZZL00000000000003\",${CAR/Civic/Accord}}" /api/inventory; U2=$(id)

person() { printf '{"customer":{"firstName":"%s","lastName":"Test","phone":"(512) 555-01%s"},"lead":{"source":"%s"%s}}' "$1" "$2" "$3" "${4:-}"; }
post "$(person Ann 01 website ",\"inventoryUnitId\":\"$U1\"")" /api/leads; check "add a lead with a car" "$(code)" "[200]"; ANN=$(id)
post "$(person Ben 02 phone ',"appointmentAt":"2026-12-12T10:00:00-06:00"')" /api/leads; check "add a lead with a visit" "$(code)" "[200]"; BEN=$(id)
post "$(person Cat 03 walk_in)" /api/leads; CAT=$(id)
post "$(person Dan 04 facebook)" /api/leads; DAN=$(id)
post "$(person Eve 05 walk_in ",\"inventoryUnitId\":\"$OTHER\"")" /api/leads; check "car from another rooftop refused" "$(code)" "[400]"
post '{"customer":{"firstName":"Fay","lastName":"Test"},"lead":{"source":"carrier_pigeon"}}' /api/leads; check "unknown source refused" "$(code)" "[400]"
# a phone or email belongs to one person per rooftop
post "$(person Gus 01 walk_in)" /api/leads; check "Ann's phone on someone else refused" "$(code)" "[400]"
check "it says who has it" "$(grep -o '"path":"phone","message":"already used by Ann Test (C[0-9]*)"' <<<"$R" | wc -l | tr -d ' ')" "1"
post '{"firstName":"Ann","lastName":"Test","phone":"512-555-0101","email":"ann@e2e-leads.example"}' /api/customers/$ANN; check "Ann keeps her own phone and adds an email" "$(code)" "[200]"
post '{"firstName":"Hal","lastName":"Test","email":"ANN@e2e-leads.example"}' /api/customers/$DAN; check "Ann's email on Dan refused (any case)" "$(code)" "[400]"

get "/api/customers?kind=lead"; check "all new people are leads" "$(names)" "Ann Test,Ben Test,Cat Test,Dan Test"
get "/api/customers?kind=customer"; check "no customers yet" "$(names)" ""
get "/api/customers/$ANN"; check "lead knows the car" "$(grep -o '"interested_in":"[^"]*"' <<<"$R")" '"interested_in":"2019 Honda Civic"'
# one lead, several cars; one car, several leads
post "{\"inventoryUnitId\":\"$U2\"}" /api/customers/$ANN/interests; check "Ann adds a second car" "$(code)" "[200]"
post "{\"inventoryUnitId\":\"$U2\"}" /api/customers/$ANN/interests; check "adding it again is harmless" "$(code)" "[200]"
get "/api/customers/$ANN"; check "Ann's cars" "$(grep -o '"model":"[A-Za-z]*"' <<<"$R" | sort | paste -sd, -)" '"model":"Accord","model":"Civic"'
post "{\"inventoryUnitId\":\"$U1\"}" /api/customers/$BEN/interests
get "/api/inventory/$U1/interested"; check "Civic's interested leads" "$(names)" "Ann Test,Ben Test"
post "{\"inventoryUnitId\":\"$OTHER\"}" /api/customers/$BEN/interests; check "other rooftop's car refused" "$(code)" "[400]"
post '{}' /api/customers/$BEN/interests/$U1/delete; get "/api/inventory/$U1/interested"; check "remove Ben from the Civic" "$(names)" "Ann Test"
get "/api/inventory/$U1/interested" "x-dealership-id: $D2"; check "other rooftop can't see the interest" "$(names)" ""
get "/api/customers/$BEN"; check "visit scheduled" "$(grep -o '"status":"appointment"' <<<"$R")" '"status":"appointment"'

post '{"status":"appointment"}' /api/customers/$CAT/lead; check "scheduling needs a time" "$(code)" "[400]"
post '{"status":"appointment","appointmentAt":"2026-12-13T15:00:00Z"}' /api/customers/$CAT/lead; check "schedule a visit" "$(code)" "[200]"
post '{"status":"shown"}' /api/customers/$BEN/lead; check "Ben came in" "$(code)" "[200]"
post '{"status":"lost"}' /api/customers/$DAN/lead
# Ann signs for the car (contracted) without a visit being marked
post "{\"inventoryUnitId\":\"$U1\",\"dealType\":\"cash\",\"buyerId\":\"$ANN\"}" /api/deals; DL=$(id)
get "/api/customers?kind=customer"; check "a quote or a visit alone doesn't make a customer" "$(names)" ""
$PSQL -c "UPDATE sales.deal SET status = 'contracted' WHERE id = '$DL'" >/dev/null
get "/api/customers?kind=customer"; check "signed = customer" "$(names)" "Ann Test"
get "/api/customers?kind=lead"; check "visited, scheduled and lost stay leads" "$(names)" "Ben Test,Cat Test,Dan Test"
get "/api/customers?q=Test"; check "buyer search finds everyone" "$(names)" "Ann Test,Ben Test,Cat Test,Dan Test"
get "/api/customers/$ANN"; check "customer flag on the person" "$(grep -o '"isCustomer":true' <<<"$R")" '"isCustomer":true'
get "/api/customers?kind=lead" "x-dealership-id: $D2"; check "other rooftop sees none of them" "$(names)" ""
post "$(person Gus 01 walk_in)" /api/leads "x-dealership-id: $D2"; check "the same phone at another rooftop is fine" "$(code)" "[200]"
post '{"status":"contacted"}' /api/customers/$DAN/lead; check "reopen a lost lead" "$($PSQL -c "SELECT status FROM sales.lead WHERE customer_id = '$DAN'")" "contacted"

echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
