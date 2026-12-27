#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the accounting export and the service report on a throwaway "ZZ Books" org: a car bought on
# account from a supplier and a customer repair order write journal entries; the owner names a QuickBooks
# account, makes the QuickBooks journal-entry CSV, undoes it, makes it again and marks it imported.
# The file must balance, carry the supplier and customer names on A/P and A/R lines, and stay under 1,000 rows.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e8a01; D=00000000-0000-0000-0000-0000000e8ad1
OWN=00000000-0000-0000-0000-0000000e8a0a; SAL=00000000-0000-0000-0000-0000000e8a0b; TEC=00000000-0000-0000-0000-0000000e8a0c
VEN=00000000-0000-0000-0000-0000000e8a0f
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW1=$(tok); PW2=$(tok); T1=$(tok); T2=$(tok)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e8a.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
DELETE FROM platform.accounting_line WHERE entry_id IN (SELECT id FROM platform.accounting_entry WHERE dealership_id = '$D');
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.accounting_export_batch WHERE dealership_id = '$D';
DELETE FROM platform.gl_account_map WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM service.service_reminder WHERE dealership_id = '$D';
DELETE FROM service.ro_job_technician WHERE ro_job_id IN (SELECT j.id FROM service.ro_job j JOIN service.repair_order r ON r.id = j.repair_order_id WHERE r.dealership_id = '$D');
DELETE FROM service.part_line WHERE ro_job_id IN (SELECT j.id FROM service.ro_job j JOIN service.repair_order r ON r.id = j.repair_order_id WHERE r.dealership_id = '$D');
DELETE FROM service.ro_payment WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.ro_job WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.ro_fee WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.repair_order WHERE dealership_id = '$D';
DELETE FROM service.labor_rate WHERE dealership_id = '$D';
DELETE FROM service.technician WHERE dealership_id = '$D';
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM master.vehicle_ownership WHERE customer_id IN (SELECT id FROM master.customer WHERE dealership_id = '$D');
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZB%';
DELETE FROM master.vendor WHERE organization_id = '$ORG';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D' OR user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.password_link WHERE user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE id = '$D';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -rf "${W:-}"
}
cleanup   # leftovers from an interrupted run
W=$(mktemp -d); CJ=$W/owner; CJS=$W/sales
trap cleanup EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails + 1)); fi; }
q() { $PSQL -c "$1"; }
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); }
H="x-dealership-id: $D"
post() { c -b "$1" -H "$H" -X POST -H "$J" -d "$2" "$B$3"; }
get() { c -b "$1" -H "$H" "$B$2"; }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }
field() { grep -o "\"$1\":\"[^\"]*\"" <<<"$R" | head -1 | cut -d'"' -f4; }
num() { grep -o "\"$1\":[0-9]*" <<<"$R" | head -1 | cut -d: -f2; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Books');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Books Motors', 'America/Chicago', 'TX', 150, 8.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e8a.example', 'Olive', 'Owner'), ('$SAL', '$ORG', 'sales@e8a.example', 'Sam', 'Sales'),
  ('$TEC', '$ORG', 'tech@e8a.example', 'Toni', 'Tech');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$SAL', '$D', id FROM platform.role WHERE code = 'sales';
INSERT INTO platform.user_role SELECT '$TEC', '$D', id FROM platform.role WHERE code = 'technician';
INSERT INTO master.vendor (id, organization_id, vendor_number, name, vendor_type) VALUES ('$VEN', '$ORG', 'V1001', 'Lone Star Auto Auction', 'auction');
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$SAL', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
SQL
for p in "$T1 $PW1" "$T2 $PW2"; do set -- $p; curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$1\",\"password\":\"$2\"}" $B/api/password-link/use; done
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"owner@e8a.example\",\"password\":\"$PW1\"}" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJS -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"sales@e8a.example\",\"password\":\"$PW2\"}" $B/api/auth/sign-in/email
q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e8a.example'" >/dev/null
TODAY=$(q "SELECT (now() AT TIME ZONE 'America/Chicago')::date")

echo "-- business that writes entries"
post $CJ "{\"vin\":\"ZZB00000000000001\",\"modelYear\":2017,\"make\":\"Ford\",\"model\":\"Escape\",\"odometer\":98000,\"source\":\"auction\",\"sellerVendorId\":\"$VEN\",\"purchaseDate\":\"$TODAY\",\"status\":\"available\",\"purchasePrice\":\"6000\",\"buyerFee\":\"250\",\"paidStatus\":\"unpaid\"}" /api/inventory
check "car bought on account" "$(code)" "[200]"
post $CJ '{"customer":"100","internal":"60"}' /api/service/rates
post $CJ '{"roType":"customer","newCustomer":{"firstName":"Rosa","lastName":"Repair","phone":"(512) 555-0177"},"vehicle":{"vin":"ZZB00000000000002","modelYear":2016,"make":"Toyota","model":"Corolla"},"mileageIn":88000,"concern":"Brakes squeal"}' /api/service/ros
RO=$(field id)
JOB="{\"payType\":\"customer\",\"status\":\"approved\",\"complaint\":\"Brakes squeal\",\"hours\":\"1.5\",\"rate\":\"100\",\"technicianId\":\"$TEC\",\"parts\":[{\"description\":\"Pads\",\"quantity\":\"1\",\"unitCost\":\"30\",\"unitPrice\":\"50\"}]}"
post $CJ "{\"mileageIn\":88000,\"jobs\":[$JOB],\"fees\":[]}" /api/service/ros/$RO; check "RO with a job for Toni" "$(code)" "[200]"
JOBA=$(q "SELECT id FROM service.ro_job WHERE repair_order_id = '$RO'")
post $CJ '{"cause":"Pads worn","correction":"Replaced front pads"}' /api/service/ros/$RO/jobs/$JOBA/story
post $CJ '{"method":"phone_recorded"}' /api/service/ros/$RO/approve
post $CJ '{}' /api/service/ros/$RO/complete; post $CJ '{}' /api/service/ros/$RO/invoice; check "RO invoiced" "$(code)" "[200]"

echo "-- service report and home"
get $CJ "/api/reports/service?from=$TODAY&to=$TODAY"
# $150 labor + $50 pads; tax only on the pads
check "customer RO: labor, parts, total" "$(grep -o '"roType":"customer","ros":1,"labor":"[0-9.]*","parts":"[0-9.]*"' <<<"$R" | grep -o '[0-9]*\.[0-9]*' | paste -sd' ' -)" "150.00 50.00"
check "Toni's flagged hours" "$(grep -o '"name":"Toni Tech","jobs":1,"hours":"[0-9.]*"' <<<"$R" | grep -o '[0-9.]*"$' | tr -d '"')" "1.50"
get $CJ /api/reports/home
check "home: service sales this month, before tax" "$(grep -o '"serviceSales":{"now":"[0-9.]*"' <<<"$R" | cut -d'"' -f6)" "200.00"
get $CJS "/api/reports/service?from=$TODAY&to=$TODAY"; check "sales can't open the service report" "$(code)" "[403]"

echo "-- account names"
get $CJS /api/accounting/exports; check "sales can't export the books" "$(code)" "[403]"
post $CJ '{"accounts":[{"code":"VEHICLE_INVENTORY","account":"Inventory:Vehicles"},{"code":"BANK","account":null}]}' /api/accounting/accounts; check "account name saved" "$(code)" "[200]"
get $CJ /api/accounting/accounts
check "shown with the code" "$(grep -o '"code":"VEHICLE_INVENTORY",[^}]*' <<<"$R" | grep -o '"account":"[^"]*"')" '"account":"Inventory:Vehicles"'

echo "-- the QuickBooks file"
ENTRIES=$(q "SELECT count(*) FROM platform.accounting_entry WHERE dealership_id = '$D'")
LINES=$(q "SELECT count(*) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D'")
get $CJ /api/accounting/exports; check "all entries waiting" "$(grep -o '"pending":{"entries":[0-9]*,"lines":[0-9]*' <<<"$R" | grep -o '[0-9]*' | paste -sd' ' -)" "$ENTRIES $LINES"
post $CJ '{"through":"2000-01-01"}' /api/accounting/exports; check "nothing dated that early" "$(code)" "[409]"
post $CJ "{\"through\":\"$TODAY\"}" /api/accounting/exports; BATCH=$(field id)
check "file made with every entry" "$(code) $(num entries) $(num left)" "[200] $ENTRIES 0"
post $CJ "{\"through\":\"$TODAY\"}" /api/accounting/exports; check "nothing left to export" "$(code)" "[409]"
curl -sk -b $CJ -o $W/je.csv "$B/api/accounting/exports/$BATCH/csv?dealership=$D"
check "header, then one row per line" "$(head -1 $W/je.csv | tr -d '\r')|$(($(wc -l < $W/je.csv) - 1))" "Journal No,Journal Date,Account Name,Debits,Credits,Description,Name|$LINES"
TOT=$(q "SELECT sum(l.debit) FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D'")
check "debits = credits = the books" "$(python3 -c "
import csv,sys; from decimal import Decimal as D
r=list(csv.DictReader(open(sys.argv[1], newline='')))
print(sum(D(x['Debits'] or 0) for x in r), sum(D(x['Credits'] or 0) for x in r))" $W/je.csv)" "$TOT $TOT"
check "each journal number balances" "$(python3 -c "
import csv,sys; from decimal import Decimal as D; from collections import defaultdict
t=defaultdict(D)
for x in csv.DictReader(open(sys.argv[1], newline='')): t[x['Journal No']]+=D(x['Debits'] or 0)-D(x['Credits'] or 0)
print(len(t), all(v==0 for v in t.values()))" $W/je.csv)" "$ENTRIES True"
check "the dealer's account name is used" "$(grep -c '^DS[0-9]*,[0-9/]*,Inventory:Vehicles,' $W/je.csv)" "1"
names() { python3 -c "
import csv,sys
print(','.join(sorted({x['Name'] for x in csv.DictReader(open(sys.argv[1], newline='')) if x['Account Name'] == sys.argv[2]})))" $W/je.csv "$1"; }
check "A/P line names the auction" "$(names 'Auction / wholesaler payable')" "Lone Star Auto Auction"
check "A/R lines name the customer" "$(names 'Customer charge accounts')" "Rosa Repair"
check "no name on other lines" "$(names 'Inventory:Vehicles')" ""
check "dates as MM/DD/YYYY" "$(cut -d, -f2 $W/je.csv | sed -n 2p)" "$(q "SELECT to_char('$TODAY'::date, 'MM/DD/YYYY')")"

echo "-- undo, again, imported"
post $CJ '{}' /api/accounting/exports/$BATCH/undo; check "undone" "$(code) $(q "SELECT count(*) FROM platform.accounting_entry WHERE dealership_id = '$D' AND batch_id IS NULL")" "[200] $ENTRIES"
post $CJ "{\"through\":\"$TODAY\"}" /api/accounting/exports; BATCH=$(field id); check "made again" "$(num entries)" "$ENTRIES"
post $CJ '{}' /api/accounting/exports/$BATCH/imported; check "marked imported" "$(code)" "[200]"
post $CJ '{}' /api/accounting/exports/$BATCH/undo; check "an imported file can't be undone" "$(code)" "[409]"
get $CJ /api/accounting/exports; check "listed as imported" "$(grep -o '"status":"[a-z]*"' <<<"$R" | head -1)" '"status":"acknowledged"'
check "the books still balance" "$(q "SELECT count(*) FROM (SELECT entry_id FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id WHERE e.dealership_id = '$D' GROUP BY entry_id HAVING sum(debit) <> sum(credit)) x")" "0"

echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
