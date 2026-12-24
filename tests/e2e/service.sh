#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the service department (and its parts shelf) on a throwaway "ZZ Service" org: a customer repair order from estimate to paid
# (approval, the 3 Cs, invoice, payments, the books) and an internal recon RO that adds its cost to a lot car.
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
DELETE FROM service.part_transaction WHERE part_id IN (SELECT id FROM service.part WHERE dealership_id = '$D');
DELETE FROM service.ro_payment WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.ro_job WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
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
DELETE FROM comm.settings WHERE dealership_id = '$D';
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
# the advisor's next save carries the technician's notes, declines B and adds C: the total goes past what was approved
get $CJA /api/service/ros/$RO
JOB_A2="${JOB_A/\"hours\"/\"cause\":\"Pads at 2 mm, rotors scored\",\"correction\":\"Replaced front pads and rotors, road tested\",\"hours\"}"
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
post $CJA '{"method":"cash","amount":"600"}' /api/service/ros/$RO/payments; echo "23 pay more than owed:       $R"
post $CJA '{"method":"cash","amount":"300"}' /api/service/ros/$RO/payments; echo "24 pay 300 cash:             $(st) $(grep -o '"balance":"[^"]*"' <<<"$R")"
post $CJA '{"method":"debit_card","amount":"253.62","reference":"4411"}' /api/service/ros/$RO/payments; echo "25 pay the rest:             $(st) $(grep -o '"balance":"[^"]*"' <<<"$R")"
echo "26 charge account nets to 0: $($PSQL -c "SELECT sum(l.debit) - sum(l.credit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' AND l.posting_code = 'CUSTOMER_CHARGE_RECV'")"
echo "27 cash in:                  $($PSQL -c "SELECT sum(l.debit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' AND l.posting_code = 'CASH'")"
echo "28 Rita is a customer now:   $($PSQL -c "SET app.dealership_id = '$D'; SELECT is_customer FROM master.v_customer_list WHERE id = '$CID'" | tail -1)"
echo "29 invoice PDF:              $(curl -sk -b $CJA -o $W/ro.pdf -w '%{http_code} %{content_type}' "$B/api/service/ros/$RO/pdf?dealership=$D") $(head -c 5 $W/ro.pdf)"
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
echo "64 entries balance:          $($PSQL -c "SELECT count(*) FILTER (WHERE d <> c) || ' unbalanced of ' || count(*) FROM (SELECT sum(debit) d, sum(credit) c FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' GROUP BY e.id) x")"
