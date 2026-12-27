#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the service department (and its parts shelf) on a throwaway "ZZ Service" org: a customer repair order from estimate to paid
# (approval, the 3 Cs, invoice, payments, the books) and an internal recon RO that adds its cost to a lot car.
# Then sublet work, a service-contract claim (deductible, short-pay) and an RO paid by an outside finance company (service never touches BHPH loans).
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e5e01; D=00000000-0000-0000-0000-0000000e5ed1
OWN=00000000-0000-0000-0000-0000000e5e0a; ADV=00000000-0000-0000-0000-0000000e5e0b; TEC=00000000-0000-0000-0000-0000000e5e0c
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
# test passwords are random on every run: these throwaway accounts are deleted at the end
PW1=$(tok); PW2=$(tok); PW3=$(tok); T1=$(tok); T2=$(tok); T3=$(tok)
login() { printf '{"email":"%s","password":"%s"}' "$1" "$2"; }
W=$(mktemp -d); CJ=$W/owner; CJA=$W/advisor; CJT=$W/tech
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e5e.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%' OR key LIKE '%/two-factor/%';
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM service.service_reminder WHERE dealership_id = '$D';
DELETE FROM service.part_transaction WHERE part_id IN (SELECT id FROM service.part WHERE dealership_id = '$D');
DELETE FROM service.ro_payment WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM sales.deal WHERE dealership_id = '$D';
DELETE FROM service.ro_job WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.service_contract_claim WHERE dealership_id = '$D';
DELETE FROM service.ro_fee WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.repair_order WHERE dealership_id = '$D';
DELETE FROM service.technician WHERE dealership_id = '$D';
DELETE FROM service.parts_purchase WHERE dealership_id = '$D';
DELETE FROM service.part WHERE dealership_id = '$D';
DELETE FROM master.vendor WHERE organization_id = '$ORG';
DELETE FROM service.labor_rate WHERE dealership_id = '$D';
DELETE FROM master.vehicle_ownership WHERE customer_id IN (SELECT id FROM master.customer WHERE dealership_id = '$D');
DELETE FROM sales.inventory_cost_entry WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZS%';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D' OR user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.password_link WHERE user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE id = '$D';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -rf "$W"
}
trap cleanup EXIT
pw() { printf '{"token":"%s","password":"%s"}' "$1" "$2"; }
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); printf '%s' "$R"; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Service');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Service Motors', 'America/Chicago', 'TX', 150, 8.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e5e.example', 'Olive', 'Owner'), ('$ADV', '$ORG', 'adv@e5e.example', 'Avery', 'Advisor'),
  ('$TEC', '$ORG', 'tech@e5e.example', 'Toni', 'Tech');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$ADV', '$D', id FROM platform.role WHERE code = 'service_advisor';
INSERT INTO platform.user_role SELECT '$TEC', '$D', id FROM platform.role WHERE code = 'technician';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$ADV', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour'),
  ('$TEC', 'invite', sha256(convert_to('$T3', 'UTF8')), now() + interval '1 hour');
SQL
for p in "$T1 $PW1" "$T2 $PW2" "$T3 $PW3"; do set -- $p; curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $1 $2)" $B/api/password-link/use; done
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "$(login owner@e5e.example $PW1)" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJA -X POST -H "$J" -H "origin: $B" -d "$(login adv@e5e.example $PW2)" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJT -X POST -H "$J" -H "origin: $B" -d "$(login tech@e5e.example $PW3)" $B/api/auth/sign-in/email
$PSQL -c "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e5e.example'" >/dev/null
H="x-dealership-id: $D"
id() { sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"; }
post() { c -b "$1" -H "$H" -X POST -H "$J" -d "$2" "$B$3" >/dev/null; }
get() { c -b "$1" -H "$H" "$B$2" >/dev/null; }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }
tot() { grep -o '"totals":{[^}]*}' <<<"$R"; }
st() { grep -o '"status":"[a-z_]*"' <<<"$R" | head -1; }

post $CJA '{"customer":"125","internal":"65"}' /api/service/rates; echo "1 advisor sets rates:        $R"
post $CJ '{"customer":"125","internal":"65"}' /api/service/rates; echo "2 owner sets rates:          $R"
NEW='{"roType":"customer","newCustomer":{"firstName":"Rita","lastName":"Repair","phone":"(512) 555-0177"},"vehicle":{"vin":"ZZS00000000000001","modelYear":2015,"make":"Honda","model":"Civic"},"mileageIn":104220,"promisedAt":"2026-12-24T17:00","concern":"Grinding from the front when braking"}'
post $CJT "$NEW" /api/service/ros; echo "3 technician opens RO:       $R"
post $CJA "$NEW" /api/service/ros; echo "4 advisor opens RO:          $R"; RO=$(id)
get $CJA /api/service/ros/$RO; echo "5 new RO:                    $(st) job A $(grep -o '"lineCode":"A","payType":"[a-z]*","status":"[a-z]*"' <<<"$R") rate $(grep -o '"rate":"[^"]*"' <<<"$R") promised $(grep -o '"promisedAt":"[^"]*"' <<<"$R")"
echo "6 promised stored as UTC:    $($PSQL -c "SELECT promised_at AT TIME ZONE 'UTC' FROM service.repair_order WHERE id = '$RO'")"
CID=$($PSQL -c "SELECT customer_id FROM service.repair_order WHERE id = '$RO'")
get $CJA "/api/service/vehicles?customerId=$CID"; echo "7 customer's cars:           $(grep -o '"name":"[^"]*"' <<<"$R")"

JOB_A="{\"payType\":\"customer\",\"status\":\"approved\",\"complaint\":\"Grinding from the front when braking\",\"hours\":\"1.8\",\"rate\":\"125\",\"technicianId\":\"$TEC\",\"parts\":[{\"partNumber\":\"D1234\",\"description\":\"Front pads\",\"quantity\":\"1\",\"unitCost\":\"38.10\",\"unitPrice\":\"64.99\"},{\"description\":\"Front rotor\",\"quantity\":\"2\",\"unitCost\":\"41.25\",\"unitPrice\":\"89.95\"}]}"
JOB_B='{"payType":"customer","status":"recommended","complaint":"Rear tires at 3/32","hours":"0.5","rate":"125","parts":[{"description":"Tire","quantity":"2","unitCost":"80","unitPrice":"129.99"}]}'
FEES='"fees":[{"code":"shop_supplies","amount":"12.50","taxable":true}]'
SAVE="{\"mileageIn\":104220,\"promisedAt\":\"2026-12-24T17:00\",\"jobs\":[$JOB_A,$JOB_B],$FEES}"
post $CJT "$SAVE" /api/service/ros/$RO; echo "8 technician saves RO:       $(code)"
post $CJA "$SAVE" /api/service/ros/$RO; echo "9 advisor saves:             $(code) $(tot)"
get $CJT /api/service/my-jobs; echo "9b technician's jobs:       $(grep -o '"line_code":"[A-Z]","complaint":"[^"]*","status":"[a-z]*"' <<<"$R") notes $(grep -o '"notes_done":[a-z]*' <<<"$R")"
get $CJA /api/service/my-jobs; echo "9c advisor's jobs:          $(grep -o '"rows":\[[^]]*\]' <<<"$R")"
post $CJA "${SAVE/\"payType\":\"customer\"/\"payType\":\"internal\"}" /api/service/ros/$RO; echo "10 internal pay on customer: $R"
post $CJA '{}' /api/service/ros/$RO/complete; echo "11 complete an estimate:     $R"
post $CJA '{}' /api/service/ros/$RO/approve; echo "12 approve, no method:       $R"
post $CJA '{"method":"phone_recorded"}' /api/service/ros/$RO/approve; echo "13 approve by phone:         $(code) $(st) $(grep -o '"authorizedAmount":"[^"]*"' <<<"$R")"
post $CJA '{}' /api/service/ros/$RO/complete; echo "14 complete, gaps:           $R"
JA=$($PSQL -c "SELECT id FROM service.ro_job WHERE repair_order_id = '$RO' AND line_code = 'A'")
post $CJT '{"cause":"Pads at 2 mm, rotors scored","correction":"Replaced front pads and rotors, road tested"}' /api/service/ros/$RO/jobs/$JA/story
echo "15 technician writes 3 Cs:   $(code) $(grep -o '"correction":"Replaced[^"]*"' <<<"$R") cost hidden: $(grep -o '"unitCost":"[^"]*"' <<<"$R" | sort -u | tr '\n' ' ')"
# photos of what was found / done: up to 5 each, real images only
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGP4z8AARwzEcQCukw/x0F8jngAAAABJRU5ErkJggg==' | base64 -d > $W/p.png
echo 'not a picture' > $W/x.png
up() { R=$(curl -sk -b "$1" -H "$H" -F "photo=@$2;type=image/png" -w ' [%{http_code}]' "$B/api/service/ros/$RO/jobs/$JA/photos/$3"); }
up $CJT $W/p.png cause; echo "15b technician adds a photo: $(code) $(grep -o '"photos":{"cause":\[[^]]*\]' <<<"$R" | head -1 | grep -o '"[0-9a-f-]\{36\}"' | wc -l | tr -d ' ') cause photo"
up $CJT $W/x.png cause; echo "15c not an image:            $R"
for n in 2 3 4 5; do up $CJT $W/p.png cause; done; up $CJT $W/p.png cause; echo "15d sixth photo:             $R"
up $CJT $W/p.png correction; echo "15e correction photo:        $(code)"
up $CJT $W/p.png wrongkind; echo "15f wrong kind:              $(code)"
PH=$($PSQL -c "SELECT id FROM service.ro_job_photo WHERE ro_job_id = '$JA' AND kind = 'cause' ORDER BY created_at LIMIT 1")
echo "15g photo file:              $(curl -sk -b $CJT -o /dev/null -w '%{http_code} %{content_type}' "$B/api/service/photos/$PH/thumb?dealership=$D")"
echo "15h from another rooftop:    $(curl -sk -b $CJT -o /dev/null -w '%{http_code}' -H "x-dealership-id: $($PSQL -c "SELECT id FROM platform.dealership WHERE id <> '$D' LIMIT 1")" "$B/api/service/photos/$PH/thumb")"
post $CJT '{}' /api/service/ros/$RO/photos/$PH/delete; echo "15i delete one:              $(code) $($PSQL -c "SELECT count(*) FILTER (WHERE kind = 'cause') || ' cause, ' || count(*) FILTER (WHERE kind = 'correction') || ' correction' FROM service.ro_job_photo WHERE ro_job_id = '$JA'")"
# the advisor's next save carries the technician's notes, declines B and adds C: the total goes past what was approved
get $CJA /api/service/ros/$RO
JOB_A2="${JOB_A/\"payType\"/\"id\":\"$JA\",\"payType\"}"; JOB_A2="${JOB_A2/\"hours\"/\"cause\":\"Pads at 2 mm, rotors scored\",\"correction\":\"Replaced front pads and rotors, road tested\",\"hours\"}"
JOB_C='{"payType":"customer","status":"approved","complaint":"Brake fluid flush","cause":"Fluid dark, 3 % moisture","correction":"Flushed brake fluid","hours":"0.4","rate":"125"}'
JOB_G='{"payType":"goodwill","status":"approved","complaint":"Wiper blades","cause":"Torn","correction":"Replaced, no charge","hours":"0.1","rate":"125","parts":[{"description":"Wiper blade","quantity":"2","unitCost":"6","unitPrice":"14.99"}]}'
SAVE2="{\"mileageIn\":104220,\"mileageOut\":104231,\"jobs\":[$JOB_A2,${JOB_B/recommended/declined},$JOB_C,$JOB_G],$FEES}"
post $CJA "$SAVE2" /api/service/ros/$RO; echo "16 advisor saves more work:  $(code) $(tot)"
post $CJA '{}' /api/service/ros/$RO/complete; echo "17 complete, over approved:  $R"
post $CJA '{"method":"text"}' /api/service/ros/$RO/approve; echo "18 approve again:            $(grep -o '"authorizedAmount":"[^"]*"' <<<"$R")"
post $CJA '{}' /api/service/ros/$RO/complete; echo "19 complete:                 $(code) $(st) jobs: $(grep -o '"lineCode":"[A-Z]","payType":"[a-z_]*","status":"[a-z]*"' <<<"$R" | sed 's/"lineCode"://;s/"payType"://;s/"status"://' | tr '\n' ' ')"
get $CJT /api/service/my-jobs; echo "19b after work done:       $(grep -o '"rows":\[[^]]*\]' <<<"$R")"
post $CJA '{}' /api/service/ros/$RO/invoice; echo "20 invoice:                  $(code) $(st) paid $(grep -o '"balance":"[^"]*"' <<<"$R")"
echo "21 books:                    $($PSQL -c "SELECT string_agg(l.posting_code || ' ' || l.debit || '/' || l.credit, ', ' ORDER BY l.debit DESC, l.posting_code) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$RO'")"
post $CJA "$SAVE2" /api/service/ros/$RO; echo "22 change after invoice:     $R"
up $CJT $W/p.png cause; echo "22b photo after invoice:     $R"
echo "22c photos kept through saves: $($PSQL -c "SELECT count(*) FROM service.ro_job_photo WHERE ro_job_id = '$JA'") on job A, files $(docker compose exec -T app sh -c "ls /app/data/uploads/ro-photos/$D/$RO | wc -l" | tr -d ' ')"
post $CJA '{"method":"cash","amount":"600"}' /api/service/ros/$RO/payments; echo "23 pay more than owed:       $R"
post $CJA '{"method":"cash","amount":"300"}' /api/service/ros/$RO/payments; echo "24 pay 300 cash:             $(st) $(grep -o '"balance":"[^"]*"' <<<"$R")"
post $CJA '{"method":"credit_card","amount":"253.62","reference":"4411"}' /api/service/ros/$RO/payments; echo "25 pay the rest:             $(st) $(grep -o '"balance":"[^"]*"' <<<"$R")"
echo "26 charge account nets to 0: $($PSQL -c "SELECT sum(l.debit) - sum(l.credit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' AND l.posting_code = 'CUSTOMER_CHARGE_RECV'")"
echo "27 cash in:                  $($PSQL -c "SELECT sum(l.debit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' AND l.posting_code = 'CASH'")"
echo "28 Rita is a customer now:   $($PSQL -c "SET app.dealership_id = '$D'; SELECT is_customer FROM master.v_customer_list WHERE id = '$CID'" | tail -1)"
echo "29 invoice PDF:              $(curl -sk -b $CJA -o $W/ro.pdf -w '%{http_code} %{content_type}' "$B/api/service/ros/$RO/pdf?dealership=$D") $(head -c 5 $W/ro.pdf)"
echo "29b photos in the PDF:      $(LC_ALL=C grep -ao '/Subtype /Image' $W/ro.pdf | wc -l | tr -d ' ') images, $(wc -c < $W/ro.pdf | tr -d ' ') bytes"
echo "30 technician's PDF:         $(curl -sk -b $CJT -o /dev/null -w '%{http_code}' "$B/api/service/ros/$RO/pdf?dealership=$D")"

# internal recon on a lot car
post $CJ '{"vin":"ZZS00000000000002","modelYear":2017,"make":"Ford","model":"Escape","odometer":91000,"source":"auction","purchaseDate":"2026-12-01","purchasePrice":"7000","paidStatus":"paid","status":"in_recon","listPrice":"11995"}' /api/inventory; U=$(id)
COST0=$($PSQL -c "SET app.dealership_id = '$D'; SELECT total_cost FROM sales.v_inventory_list WHERE id = '$U'" | tail -1)
post $CJA "{\"roType\":\"internal\",\"inventoryUnitId\":\"$U\",\"concern\":\"Safety inspection and brakes\"}" /api/service/ros; RI=$(id); echo "31 internal RO:              $(code)"
get $CJA /api/service/ros/$RI; echo "32 its job:                  $(grep -o '"payType":"[a-z]*","status":"[a-z]*"' <<<"$R") rate $(grep -o '"rate":"[^"]*"' <<<"$R")"
JOB_I='{"payType":"internal","status":"approved","complaint":"Safety inspection and brakes","cause":"Rear pads worn","correction":"Replaced rear pads","hours":"2","rate":"65","parts":[{"description":"Rear pads","quantity":"1","unitCost":"40","unitPrice":"60"}]}'
post $CJA "{\"jobs\":[$JOB_I],$FEES}" /api/service/ros/$RI; echo "33 save internal job:        $(code) $(grep -o '"shopTotal":"[^"]*"' <<<"$R") fees $(grep -o '"fees":\[[^]]*\]' <<<"$R")"
post $CJA '{}' /api/service/ros/$RI/approve; echo "34 start work:               $(st)"
post $CJA '{}' /api/service/ros/$RI/complete; post $CJA '{}' /api/service/ros/$RI/invoice; echo "35 post to the car:          $(st) $(grep -o '"invoicedAt":"[^"]*"' <<<"$R" | cut -c1-20)"
echo "36 car's cost:               $COST0 → $($PSQL -c "SET app.dealership_id = '$D'; SELECT total_cost FROM sales.v_inventory_list WHERE id = '$U'" | tail -1)"
echo "37 books:                    $($PSQL -c "SELECT string_agg(l.posting_code || ' ' || l.control_number || ' ' || l.debit || '/' || l.credit, ', ' ORDER BY l.debit DESC) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$RI'")"

# void, lists, other rooftops
V3=${NEW/ZZS00000000000001/ZZS00000000000003}; post $CJA "${V3/555-0177/555-0178}" /api/service/ros; RV=$(id)
post $CJA '{}' /api/service/ros/$RV/void; echo "38 void an estimate:         $(st)"
post $CJA '{}' /api/service/ros/$RV/approve; echo "39 approve a voided RO:      $R"
get $CJA "/api/service/ros?status=closed"; echo "40 closed list:              $(grep -o '"total":[0-9]*' <<<"$R") $(grep -o '"ro_number":"[^"]*"' <<<"$R" | tr '\n' ' ')"
get $CJT "/api/service/ros?status=all&q=rita"; echo "41 technician searches:      $(grep -o '"total":[0-9]*' <<<"$R")"
echo "42 entries balance:          $($PSQL -c "SELECT count(*) FILTER (WHERE d <> c) || ' unbalanced of ' || count(*) FROM (SELECT sum(debit) d, sum(credit) c FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' GROUP BY e.id) x")"
REAL=$($PSQL -c "SELECT id FROM platform.dealership WHERE id <> '$D' LIMIT 1")
echo "43 another rooftop's id:     $(curl -sk -b $CJA -o /dev/null -w '%{http_code}' -H "x-dealership-id: $REAL" $B/api/service/ros/$RO)"

# what the rooftop does: a repair shop that doesn't sell cars
RT='{"name":"ZZ Service Motors","legalName":"","addressLine1":"","addressLine2":"","city":"","state":"TX","postalCode":"","phone":"","dealerLicenseNo":"","dealerLicenseExpires":null,"taxId":"","timezone":"America/Chicago","defaultDocFee":"150","salesTaxRate":"8.25"'
post $CJ "$RT,\"sellsCars\":false,\"hasService\":false}" /api/admin/rooftop; echo "44 both switches off:        $R"
post $CJ "$RT,\"sellsCars\":false,\"hasService\":true}" /api/admin/rooftop; echo "45 sales off:                $R"
c -b $CJA $B/api/me >/dev/null; echo "46 menu flags:               $(grep -o '"sellsCars":[a-z]*,"hasService":[a-z]*' <<<"$R")"
post $CJ "$RT}" /api/admin/rooftop; get $CJ /api/admin/rooftop; echo "47 save without switches:    $(grep -o '"sells_cars":[a-z]*,"has_service":[a-z]*' <<<"$R")"

# parts: the catalog, receiving, shelf parts on repair orders, a shelf count
PART='{"partNumber":"ZZ-PAD","brand":"Acme","description":"Brake pads, front","category":"brakes","defaultCost":"30","defaultPrice":"70","isStocked":true,"minQty":"2","binLocation":"A-3"}'
post $CJT "$PART" /api/service/parts; echo "48 technician adds a part:   $(code)"
post $CJA "$PART" /api/service/parts; P=$(id); echo "49 advisor adds a part:      $(code)"
post $CJA "${PART/ZZ-PAD/zz-pad}" /api/service/parts; echo "50 same part again:          $R"
get $CJA "/api/service/parts?filter=low"; echo "51 low stock:                $(grep -o '"part_number":"[^"]*"' <<<"$R")"
post $CJA '{"quantity":"10","unitCost":"30","newVendor":"ZZ Parts Supply","invoiceNumber":"INV-1","paid":false}' /api/service/parts/$P/receive
VEN=$(grep -o '"preferred_vendor_id":"[^"]*"' <<<"$R" | cut -d'"' -f4); echo "52 receive 10 at 30:         $(code) $(grep -o '"on_hand":"[^"]*","min_qty":"[^"]*","bin_location":"[^"]*","avg_cost":"[^"]*"' <<<"$R")"
post $CJA "{\"quantity\":\"10\",\"unitCost\":\"40\",\"vendorId\":\"$VEN\",\"invoiceNumber\":\"INV-2\",\"paid\":true}" /api/service/parts/$P/receive
echo "53 receive 10 at 40:         $(grep -o '"on_hand":"[^"]*"' <<<"$R") $(grep -o '"avg_cost":"[^"]*"' <<<"$R")"
echo "54 receiving books:          $($PSQL -c "SELECT string_agg(l.posting_code || ' ' || coalesce(l.control_number, '-') || ' ' || l.debit || '/' || l.credit, ', ' ORDER BY e.created_at, l.debit DESC) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' AND e.source_type = 'part_transaction'")"
SHELF="{\"partId\":\"$P\",\"partNumber\":\"ZZ-PAD\",\"description\":\"Brake pads, front\",\"quantity\":\"2\",\"unitCost\":\"35\",\"unitPrice\":\"70\"}"
post $CJA "{\"roType\":\"internal\",\"inventoryUnitId\":\"$U\",\"concern\":\"Front pads\"}" /api/service/ros; RP=$(id)
post $CJA "{\"jobs\":[{\"payType\":\"internal\",\"status\":\"approved\",\"complaint\":\"Front pads\",\"cause\":\"Worn\",\"correction\":\"Replaced\",\"hours\":\"1\",\"rate\":\"65\",\"parts\":[$SHELF]}]}" /api/service/ros/$RP
echo "55 lot car RO, shelf part:   $(code) $(grep -o '"partId":"[^"]*","stocked":[a-z]*,"onHand":"[^"]*"' <<<"$R" | cut -d, -f2-)"
post $CJA '{}' /api/service/ros/$RP/approve; post $CJA '{}' /api/service/ros/$RP/complete; post $CJA '{}' /api/service/ros/$RP/invoice
echo "56 posted, on hand:          $(st) $($PSQL -c "SELECT on_hand FROM service.part WHERE id = '$P'")"
echo "57 books:                    $($PSQL -c "SELECT string_agg(l.posting_code || ' ' || l.debit || '/' || l.credit, ', ' ORDER BY l.debit DESC, l.posting_code) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$RP'")"
VID=$($PSQL -c "SELECT vehicle_id FROM service.repair_order WHERE id = '$RO'")
post $CJA "{\"roType\":\"customer\",\"customerId\":\"$CID\",\"vehicleId\":\"$VID\",\"concern\":\"Front pads\"}" /api/service/ros; RC=$(id)
post $CJA "{\"jobs\":[{\"payType\":\"customer\",\"status\":\"approved\",\"complaint\":\"Front pads\",\"cause\":\"Worn\",\"correction\":\"Replaced\",\"hours\":\"0\",\"rate\":\"125\",\"parts\":[${SHELF/\"quantity\":\"2\"/\"quantity\":\"1\"}]}]}" /api/service/ros/$RC
post $CJA '{"method":"in_person"}' /api/service/ros/$RC/approve; post $CJA '{}' /api/service/ros/$RC/complete; post $CJA '{}' /api/service/ros/$RC/invoice
echo "58 customer RO invoiced:     $(st) $(grep -o '"total":"[^"]*"' <<<"$R" | head -1) on hand $($PSQL -c "SELECT on_hand FROM service.part WHERE id = '$P'")"
echo "59 books:                    $($PSQL -c "SELECT string_agg(l.posting_code || ' ' || l.debit || '/' || l.credit, ', ' ORDER BY l.debit DESC, l.posting_code) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id = '$RC'")"
post $CJA '{"onHand":"16"}' /api/service/parts/$P/count; echo "60 count 16:                 $(grep -o '"on_hand":"[^"]*"' <<<"$R") $($PSQL -c "SELECT string_agg(l.posting_code || ' ' || l.debit || '/' || l.credit, ', ' ORDER BY l.debit DESC) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.description LIKE 'Shelf count, ZZ-PAD%' AND e.dealership_id = '$D'")"
echo "61 stock moves:              $($PSQL -c "SELECT string_agg(txn_type || ' ' || quantity || ' @' || unit_cost, ', ' ORDER BY occurred_at) FROM service.part_transaction WHERE part_id = '$P'")"
post $CJA "${PART/\"isStocked\":true/\"isStocked\":false}" /api/service/parts/$P; echo "62 unstock with 16 on hand:  $R"
get $CJT /api/service/parts; echo "63 technician sees cost:     $(grep -o '"avg_cost":[^,]*' <<<"$R") canWrite $(grep -o '"canWrite":[a-z]*' <<<"$R")"
echo "65 stock # numbered:         $($PSQL -c "SELECT stock_number FROM service.part WHERE id = '$P'")"
post $CJA '{"stockNumber":"OIL-1","partNumber":"FL-820S","brand":"Motorcraft","description":"Oil filter","defaultCost":"4.20","defaultPrice":"12.99","isStocked":true,"onHand":"25"}' /api/service/parts; P2=$(id)
echo "66 add with 25 on the shelf: $(code) $($PSQL -c "SELECT stock_number || ' ' || on_hand || ' @' || avg_cost FROM service.part WHERE id = '$P2'")"
echo "67 starting stock books:     $($PSQL -c "SELECT string_agg(l.posting_code || ' ' || l.debit || '/' || l.credit, ', ' ORDER BY l.debit DESC) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.description LIKE 'Starting shelf stock, OIL-1%' AND e.dealership_id = '$D'")"
post $CJA '{"stockNumber":"oil-1","partNumber":"FL-1A","description":"Oil filter","isStocked":true,"onHand":"3"}' /api/service/parts; echo "68 taken stock #, no cost:   $R"
get $CJA "/api/service/parts?q=oil-1"; echo "69 search by stock #:        $(grep -o '"total":[0-9]*' <<<"$R")"
ALT='{"partNumber":"ALT-220","brand":"Acme","description":"Alternator, reman","defaultCost":"110","defaultPrice":"220","coreCharge":"40","taxable":false,"upc":"0123456789012","altNumbers":"DL-9901, 400-11","warrantyMonths":12,"fits":"Ford F-150 2015-2020","newVendor":"ZZ Parts Supply"}'
post $CJA "$ALT" /api/service/parts; P3=$(id); echo "70 part with all details:   $(code) $($PSQL -c "SELECT p.core_charge || ' ' || p.taxable || ' ' || p.upc || ' ' || p.warranty_months || ' ' || v.name FROM service.part p JOIN master.vendor v ON v.id = p.preferred_vendor_id WHERE p.id = '$P3'")"
echo "71 one supplier, not two:    $($PSQL -c "SELECT count(*) FROM master.vendor WHERE organization_id = '$ORG'")"
for q in 0123456789012 dl-9901 f-150; do get $CJA "/api/service/parts?q=$q"; printf '%s ' "$(grep -o '"total":[0-9]*' <<<"$R")"; done; echo "← 72 search barcode, other #, fits"
post $CJA "${ALT/ALT-220/ALT-221}" /api/service/parts; echo "73 same barcode again:       $R"
post $CJA "{\"roType\":\"customer\",\"customerId\":\"$CID\",\"vehicleId\":\"$VID\",\"concern\":\"Battery light\"}" /api/service/ros; RA=$(id)
ALTLINE="{\"partId\":\"$P3\",\"partNumber\":\"ALT-220\",\"description\":\"Alternator, reman\",\"quantity\":\"1\",\"unitCost\":\"110\",\"unitPrice\":\"220\",\"taxable\":false}"
CORE='{"description":"Core charge: Alternator, reman","quantity":"1","unitCost":"0","unitPrice":"40","taxable":false}'
TAXED='{"description":"Belt","quantity":"1","unitCost":"10","unitPrice":"20"}'
post $CJA "{\"jobs\":[{\"payType\":\"customer\",\"status\":\"approved\",\"complaint\":\"Battery light\",\"hours\":\"1\",\"rate\":\"125\",\"parts\":[$ALTLINE,$CORE,$TAXED]}]}" /api/service/ros/$RA
echo "74 untaxed parts on an RO:   $(tot | grep -o '"parts":"[^"]*"\|"taxable":"[^"]*"\|"tax":"[^"]*"\|"total":"[^"]*"' | tr '\n' ' ') warranty $(grep -o '"warrantyMonths":[0-9a-z]*' <<<"$R" | tr '\n' ' ')"
# sublet: charged at its price, its cost owed to the shop; on a lot car the cost goes onto the car
LINES="SELECT string_agg(l.posting_code || ' ' || coalesce(l.control_number, '-') || ' ' || l.debit || '/' || l.credit, ', ' ORDER BY l.debit DESC, l.posting_code) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.source_id"
post $CJA "{\"roType\":\"customer\",\"customerId\":\"$CID\",\"vehicleId\":\"$VID\",\"concern\":\"Cracked windshield\"}" /api/service/ros; RS=$(id)
GLASS='{"vendorName":"ZZ Glass","description":"Windshield replaced","invoiceNo":"G-77","cost":"180","price":"245"}'
post $CJA "{\"jobs\":[{\"payType\":\"customer\",\"status\":\"approved\",\"complaint\":\"Cracked windshield\",\"cause\":\"Rock chip\",\"correction\":\"Sent out\",\"hours\":\"0.5\",\"rate\":\"100\",\"sublets\":[$GLASS]}]}" /api/service/ros/$RS
echo "75 sublet on an RO:          $(code) $(grep -o '"sublets":\[[^]]*\]' <<<"$R" | grep -o '"vendorName":"[^"]*"\|"vendorNumber":"[^"]*"\|"cost":"[^"]*"\|"price":"[^"]*"' | tr '\n' ' ')$(tot | grep -o '"sublet":"[^"]*"\|"tax":"[^"]*"\|"total":"[^"]*"' | tr '\n' ' ')"
post $CJA "{\"jobs\":[{\"payType\":\"customer\",\"status\":\"approved\",\"complaint\":\"x\",\"sublets\":[{\"description\":\"no shop\",\"cost\":\"1\",\"price\":\"1\"}]}]}" /api/service/ros/$RS; echo "76 sublet without a shop:    $R"
post $CJA '{"method":"in_person"}' /api/service/ros/$RS/approve; post $CJA '{}' /api/service/ros/$RS/complete; post $CJA '{}' /api/service/ros/$RS/invoice
echo "77 sublet books:             $(st) $($PSQL -c "$LINES = '$RS'")"
post $CJA "{\"roType\":\"internal\",\"inventoryUnitId\":\"$U\",\"concern\":\"Tint\"}" /api/service/ros; RI=$(id)
GV=$(grep -o '"vendorId":"[^"]*","vendorName":"ZZ Glass"' <<<"$(c -b $CJA -H "$H" $B/api/service/ros/$RS)" | cut -d'"' -f4)
post $CJA "{\"jobs\":[{\"payType\":\"internal\",\"status\":\"approved\",\"complaint\":\"Tint\",\"cause\":\"Faded\",\"correction\":\"Sent out\",\"hours\":\"0\",\"rate\":\"65\",\"sublets\":[{\"vendorId\":\"$GV\",\"description\":\"Window tint\",\"cost\":\"150\",\"price\":\"150\"}]}]}" /api/service/ros/$RI
post $CJA '{}' /api/service/ros/$RI/approve; post $CJA '{}' /api/service/ros/$RI/complete; post $CJA '{}' /api/service/ros/$RI/invoice
echo "78 lot car sublet books:     $(st) $($PSQL -c "$LINES = '$RI'") vendors $($PSQL -c "SELECT count(*) FROM master.vendor WHERE organization_id = '$ORG' AND name = 'ZZ Glass'")"

# service contract: the claim at price less the deductible; the customer pays the deductible; the company short-pays
post $CJA "{\"roType\":\"customer\",\"customerId\":\"$CID\",\"vehicleId\":\"$VID\",\"concern\":\"Transmission slipping\"}" /api/service/ros; RW=$(id)
WJOB='{"payType":"service_contract","status":"approved","complaint":"Transmission slipping","cause":"Solenoid","correction":"Replaced solenoid","hours":"3.2","rate":"110","parts":[{"description":"Shift solenoid","quantity":"1","unitCost":"210","unitPrice":"349.95"}]}'
post $CJA "{\"jobs\":[$WJOB]}" /api/service/ros/$RW; echo "79 claim job, no contract:   $R"
CLAIM='"claim":{"providerName":"ZZ Warranty Co","contractNumber":"SC-1001","authorizationNumber":"A-55","authorizedAmount":"600","deductible":"100"}'
OIL='{"payType":"customer","status":"approved","complaint":"Oil change","cause":"Due","correction":"Changed oil","hours":"0.5","rate":"125","parts":[{"description":"Oil","quantity":"5","unitCost":"4","unitPrice":"8"}]}'
post $CJA "{\"jobs\":[$WJOB,$OIL],$CLAIM}" /api/service/ros/$RW
echo "80 claim totals:             $(code) $(tot | grep -o '"claimTotal":"[^"]*"\|"deductible":"[^"]*"\|"claimNet":"[^"]*"\|"tax":"[^"]*"\|"total":"[^"]*"' | tr '\n' ' ')$(grep -o '"status":"draft"' <<<"$R")"
post $CJA '{"method":"in_person"}' /api/service/ros/$RW/approve; post $CJA '{}' /api/service/ros/$RW/complete; post $CJA '{}' /api/service/ros/$RW/invoice
echo "81 over the authorization:   $R" | grep -o '^81[^:]*: *\|over_claim_authorized\|\[[0-9]*\]$' | tr -d '\n'; echo
post $CJA '{}' /api/service/ros/$RW/reopen; post $CJA "{\"jobs\":[$WJOB,$OIL],${CLAIM/\"600\"/\"700\"}}" /api/service/ros/$RW
post $CJA '{}' /api/service/ros/$RW/complete; post $CJA '{}' /api/service/ros/$RW/invoice
echo "82 claim invoiced:           $(st) claim $(grep -o '"status":"submitted"' <<<"$R")"
echo "83 claim books:              $($PSQL -c "$LINES = '$RW'")"
get $CJA "/api/service/ros?status=claims"; echo "84 claims unpaid list:       $(grep -o '"total":[0-9]*' <<<"$R")"
post $CJA '{"amount":"550","method":"check","reference":"CK-9"}' /api/service/ros/$RW/claim-payment; echo "85 short-pay without why:    $R"
post $CJA '{"amount":"550","method":"check","reference":"CK-9","note":"Labor paid at 2.8 h"}' /api/service/ros/$RW/claim-payment
CLID=$($PSQL -c "SELECT id FROM service.service_contract_claim WHERE repair_order_id = '$RW'")
echo "86 claim short-paid:         $(grep -o '"status":"short_paid"\|"paidAmount":"[^"]*"' <<<"$R" | tr '\n' ' ')$($PSQL -c "$LINES = '$CLID'")"

for r in $RW $RS; do printf '%s ' "$(curl -sk -b $CJA -o $W/c.pdf -w '%{http_code}' "$B/api/service/ros/$r/pdf?dealership=$D") $(head -c 5 $W/c.pdf)"; done; echo "← 86b claim and sublet PDFs"

# payment methods: cash, credit card or an outside finance company; never a buy-here-pay-here loan
post $CJA "{\"roType\":\"customer\",\"customerId\":\"$CID\",\"vehicleId\":\"$VID\",\"concern\":\"Struts\"}" /api/service/ros; RL=$(id)
post $CJA '{"jobs":[{"payType":"customer","status":"approved","complaint":"Struts","cause":"Leaking","correction":"Replaced","hours":"2","rate":"125","parts":[{"description":"Strut pair","quantity":"1","unitCost":"150","unitPrice":"300"}]}]}' /api/service/ros/$RL
post $CJA '{"method":"in_person"}' /api/service/ros/$RL/approve; post $CJA '{}' /api/service/ros/$RL/complete; post $CJA '{}' /api/service/ros/$RL/invoice
BAL=$(grep -o '"balance":"[^"]*"' <<<"$R" | cut -d'"' -f4)
for m in check debit_card ach; do post $CJA "{\"method\":\"$m\",\"amount\":\"10\"}" /api/service/ros/$RL/payments; printf '%s ' "$m $(code)"; done; echo "← 87 old methods refused"
post $CJ '{"amount":"200"}' /api/service/ros/$RL/add-to-loan; echo "88 no add-to-loan route:     $(code)"
post $CJA "{\"method\":\"financing\",\"amount\":\"$BAL\",\"reference\":\"Acme Credit A-77\"}" /api/service/ros/$RL/payments
echo "89 financed in full:         $(code) $(st) $(grep -o '"method":"financing","amount":"[^"]*","processor_ref":"[^"]*"' <<<"$R")"
echo "90 no loan entries:          $($PSQL -c "SELECT count(*) FROM platform.accounting_entry WHERE dealership_id = '$D' AND journal_code = 'BHPH'")"
# suppliers: parts sellers, shops and individuals, one list for the group
post $CJA '{"name":"Joe Smith","vendorType":"individual","phone":"(512) 555-0199","email":"Joe@Example.com","paymentTerms":"Cash","is1099":true,"notes":"Mobile mechanic"}' /api/service/suppliers
SUP=$(id); echo "91 add an individual:        $(code) $(grep -o '"vendorNumber":"[^"]*"' <<<"$R")"
post $CJA '{"name":"joe smith","vendorType":"parts"}' /api/service/suppliers; echo "92 same name again:          $R"
post $CJA '{"name":"Bad","vendorType":"parts","phone":"12","email":"nope"}' /api/service/suppliers; echo "93 bad phone and email:      $R"
post $CJA '{"name":"Bad","vendorType":"plumber"}' /api/service/suppliers; echo "94 unknown kind:             $(code)"
post $CJA '{"name":"Joe Smith","vendorType":"individual","phone":"512-555-0199","paymentTerms":"Net 15","is1099":true}' /api/service/suppliers/$SUP; echo "95 edit:                      $(code) $($PSQL -c "SELECT phone || ' ' || payment_terms || ' ' || coalesce(email, 'no email') FROM master.vendor WHERE id = '$SUP'")"
get $CJA "/api/service/suppliers?type=individuals"; echo "96 individuals filter:       $(grep -o '"total":[0-9]*' <<<"$R") $(grep -o '"name":"[^"]*"' <<<"$R" | tr '\n' ' ')"
get $CJA "/api/service/suppliers?type=shops"; echo "97 shops, used for:          $(grep -o '"total":[0-9]*' <<<"$R") $(grep -o '"name":"[^"]*"\|"sublets":[0-9]*' <<<"$R" | tr '\n' ' ')"
get $CJA "/api/service/suppliers?q=555-0199"; echo "98 search by phone:          $(grep -o '"total":[0-9]*' <<<"$R")"
post $CJT '{"name":"Tech Shop","vendorType":"mechanic"}' /api/service/suppliers; echo "99 technician adds one:      $(code)"
get $CJT /api/service/suppliers; echo "100 technician reads:        $(code) $(grep -o '"canWrite":[a-z]*' <<<"$R")"
# customers by what they come for, and repairs on a customer's page and a car's page
get $CJA /api/customers/$CID; echo "101 Rita is a:                $(grep -o '"customerKind":"[a-z]*"' <<<"$R")"
get $CJA "/api/customers?kind=customer&customerKind=service"; echo "102 service customers:        $(grep -o '"total":[0-9]*' <<<"$R") $(grep -o '"customer_kind":"[a-z]*"' <<<"$R" | sort -u | tr '\n' ' ')"
get $CJA "/api/customers?kind=customer&customerKind=sales"; echo "103 sales customers:          $(grep -o '"total":[0-9]*' <<<"$R")"
$PSQL -c "INSERT INTO sales.deal (dealership_id, deal_number, deal_type, status, inventory_unit_id, buyer_id, selling_price) VALUES ('$D', 'ZZ-D1', 'cash', 'finalized', '$U', '$CID', 6000)" >/dev/null
get $CJA /api/customers/$CID; echo "104 after buying a car:       $(grep -o '"customerKind":"[a-z]*"' <<<"$R")"
get $CJA "/api/service/ros?status=all&customerId=$CID"; echo "105 Rita's repairs:           $(grep -o '"total":[0-9]*' <<<"$R") others: $(grep -o '"customer_name":"[^"]*"' <<<"$R" | sort -u | tr '\n' ' ')"
UV=$($PSQL -c "SELECT vehicle_id FROM sales.inventory_unit WHERE id = '$U'")
get $CJA /api/inventory/$U; echo "106 car page has vehicle id:  $(grep -c "\"vehicle_id\":\"$UV\"" <<<"$R")"
get $CJA "/api/service/ros?status=all&vehicleId=$UV"; echo "107 the car's repairs:        $(grep -o '"total":[0-9]*' <<<"$R") $(grep -o '"ro_type":"[a-z]*"' <<<"$R" | sort | uniq -c | tr -s ' ' | tr '\n' ' ')"
get $CJA "/api/service/ros?status=all&vehicleId=nope"; echo "108 bad vehicle id:           $(code)"
echo "64 entries balance:          $($PSQL -c "SELECT count(*) FILTER (WHERE d <> c) || ' unbalanced of ' || count(*) FROM (SELECT sum(debit) d, sum(credit) c FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' GROUP BY e.id) x")"
