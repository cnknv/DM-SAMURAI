#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the Facebook vehicle catalog feed and the "Post to Marketplace" helper, on a throwaway org.
# Cleans up after itself (rows and photo files).
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2e71; D=00000000-0000-0000-0000-0000000e2e7d
OWN=00000000-0000-0000-0000-0000000e2e7a; TEC=00000000-0000-0000-0000-0000000e2e7c
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW_OWNER=$(tok); PW_TECH=$(tok)
login() { printf '{"email":"%s","password":"%s"}' "$1" "$2"; }
pw() { printf '{"token":"%s","password":"%s"}' "$1" "$2"; }
T1=$(tok); T2=$(tok); W=$(mktemp -d); CJ=$W/owner; CJ2=$W/tech
FAIL=0
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2e-fb.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%' OR key LIKE '%/two-factor/%';
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM platform.facebook_feed WHERE dealership_id = '$D';
DELETE FROM sales.inventory_photo WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZF%';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE id = '$D';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  docker compose exec -T app rm -rf "/app/data/uploads/photos/$D"
  rm -rf "$W"
}
trap cleanup EXIT
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); printf '%s' "$R"; }
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2] want [$3]"; FAIL=1; fi; }
has() { if grep -qF -- "$3" <<<"$2"; then echo "ok   $1"; else echo "FAIL $1: [$3] not in: $(cut -c1-300 <<<"$2")"; FAIL=1; fi; }

docker compose exec -T -w /app/api app node --input-type=module -e "
import sharp from 'sharp';
process.stdout.write((await sharp({ create: { width: 1200, height: 800, channels: 3, background: '#782832' } }).jpeg().toBuffer()).toString('base64'));" | base64 -d > $W/car.jpg

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ FB Test');
INSERT INTO platform.dealership (id, organization_id, name, timezone, city, state, postal_code, phone)
  VALUES ('$D', '$ORG', 'ZZ FB Motors', 'America/Chicago', 'Austin', 'TX', '78701', '+15125550123');
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e2e-fb.example', 'Olive', 'Owner'), ('$TEC', '$ORG', 'tech@e2e-fb.example', 'Toni', 'Tech');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$TEC', '$D', id FROM platform.role WHERE code = 'technician';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$TEC', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T1 $PW_OWNER)" $B/api/password-link/use
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T2 $PW_TECH)" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "$(login owner@e2e-fb.example $PW_OWNER)" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "$(login tech@e2e-fb.example $PW_TECH)" $B/api/auth/sign-in/email
$PSQL -c "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e2e-fb.example'" >/dev/null
H="x-dealership-id: $D"
code() { curl -sk -o /dev/null -w '%{http_code}' "$@"; }

# car A: priced, with a photo; car B: priced, no photos (stays out of the feed)
car() { c -b $CJ -H "$H" -X POST -H "$J" -d "{\"vin\":\"$1\",\"modelYear\":2019,\"make\":\"Toyota\",\"model\":\"Camry\",\"odometer\":45210,\"source\":\"auction\",\"purchaseDate\":\"2026-11-20\",\"purchasePrice\":\"14100\",\"paidStatus\":\"paid\",\"status\":\"available\"}" $B/api/inventory >/dev/null; sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"; }
A=$(car ZZF00000000000001); BB=$(car ZZF00000000000002)
$PSQL >/dev/null <<SQL
UPDATE sales.inventory_unit SET list_price = 17995.00 WHERE id IN ('$A', '$BB');
UPDATE master.vehicle SET trim = 'SE <b>x</b>', body_style = 'Sedan/Saloon', exterior_color = 'Silver', transmission = 'CVT', fuel_type = 'gas' WHERE vin = 'ZZF00000000000001';
SQL
c -b $CJ -H "$H" -F "photo=@$W/car.jpg;type=image/jpeg" $B/api/inventory/$A/photos >/dev/null; P1=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R")

R=$(curl -sk -b $CJ -H "$H" $B/api/admin/integrations/facebook)
has   "1 settings start off, no link"         "$R" '"enabled":false'
has   "1b no feed link yet"                   "$R" '"feedUrl":null'
check "2 technician can't open settings"      "$(code -b $CJ2 -H "$H" $B/api/admin/integrations/facebook)" 403
check "3 turning on needs the location"       "$(code -b $CJ -H "$H" -X POST -H "$J" -d '{"enabled":true,"latitude":"","longitude":"","listingUrl":"","footer":""}' $B/api/admin/integrations/facebook)" 400
check "4 bad listing url (http)"              "$(code -b $CJ -H "$H" -X POST -H "$J" -d '{"enabled":true,"latitude":"30.267153","longitude":"-97.743057","listingUrl":"http://x.example/{vin}","footer":""}' $B/api/admin/integrations/facebook)" 400
check "5 turn it on"                          "$(code -b $CJ -H "$H" -X POST -H "$J" -d '{"enabled":true,"latitude":"30.267153","longitude":"-97.743057","listingUrl":"","footer":"Financing available."}' $B/api/admin/integrations/facebook)" 200
R=$(curl -sk -b $CJ -H "$H" $B/api/admin/integrations/facebook)
has   "6 one car in the feed"                 "$R" '"listed":1'
has   "6b the other is skipped: no photos"    "$R" '"reason":"No photos"'
FEED=$(sed 's/.*"feedUrl":"\([^"]*\)".*/\1/' <<<"$R"); TOKEN=$(sed 's|.*/feeds/facebook/\([^/]*\)/.*|\1|' <<<"$FEED"); ROOT="$B/feeds/facebook/$TOKEN"

CSV=$(curl -sk "$ROOT/vehicles.csv")
check "7 feed: 1 car (rows start with the VIN)" "$(grep -c '^ZZF' <<<"$CSV")" 1
has   "7b header has Meta's columns"          "$(head -1 <<<"$CSV")" 'vehicle_id,title,description,url,make,model,year,mileage.value,mileage.unit,body_style,price,exterior_color,state_of_vehicle'
has   "7c price as Meta wants it"             "$CSV" ',17995.00 USD,Silver,Used,ZZF00000000000001,'
has   "7d mapped values"                      "$CSV" ',MI,SEDAN,'
has   "7e lot location and address"           "$CSV" '30.267153,-97.743057,Austin,TX,78701,US'
has   "7f photo link"                         "$CSV" "$ROOT/photos/$P1"
has   "7g footer in the description"          "$CSV" 'Financing available.'
check "8 wrong token"                         "$(code "$B/feeds/facebook/$(tok)/vehicles.csv")" 404
check "9 feed photo is a JPEG"                "$(curl -sk "$ROOT/photos/$P1" | head -c 2 | xxd -p)" ffd8
R=$(curl -sk "$ROOT/cars/$A")
has   "10 car page shows the car"             "$R" '17,995.00'
has   "10b car page escapes HTML"             "$R" '&#60;b&#62;x'
check "11 car page for a car not in the feed" "$(code "$ROOT/cars/$BB")" 404

R=$(curl -sk -b $CJ -H "$H" $B/api/inventory/$A/marketplace)
has   "12 helper: listing text"               "$R" '"title":"2019 Toyota Camry SE <b>x</b>"'
has   "12b helper: photos"                    "$R" "\"photos\":[\"$P1\"]"
check "13 technician can't use the helper"    "$(code -b $CJ2 -H "$H" $B/api/inventory/$A/marketplace)" 403
check "14 photo download is a JPEG"           "$(curl -sk -b $CJ "$B/api/photos/$P1/jpg?dealership=$D" | head -c 2 | xxd -p)" ffd8
has   "14b as an attachment"                  "$(curl -sk -D - -o /dev/null -b $CJ "$B/api/photos/$P1/jpg?dealership=$D")" 'attachment; filename='

curl -sk -o /dev/null -b $CJ -H "$H" -F "photo=@$W/car.jpg;type=image/jpeg" $B/api/inventory/$A/photos
curl -sk -b $CJ -o $W/photos.zip "$B/api/inventory/$A/photos.zip?dealership=$D"
check "14c all photos in one valid zip"       "$(unzip -tq $W/photos.zip >/dev/null 2>&1 && unzip -Z1 $W/photos.zip | sed 's/.*-//' | tr '\n' ' ')" "01.jpg 02.jpg "
check "14d zip for a car with no photos"      "$(code -b $CJ "$B/api/inventory/$BB/photos.zip?dealership=$D")" 404
check "14e technician can't download it"      "$(code -b $CJ2 "$B/api/inventory/$A/photos.zip?dealership=$D")" 403
$PSQL -c "UPDATE sales.inventory_unit SET status = 'hold' WHERE id = '$A'" >/dev/null
check "15 car on hold leaves the feed"        "$(curl -sk "$ROOT/vehicles.csv" | grep -c '^ZZF')" 0
check "15b and its photo link stops"          "$(code "$ROOT/photos/$P1")" 404
check "15c helper refuses it"                 "$(code -b $CJ -H "$H" $B/api/inventory/$A/marketplace)" 409
check "16 new link"                           "$(code -b $CJ -H "$H" -X POST -H "$J" -d '{}' $B/api/admin/integrations/facebook/new-link)" 200
check "16b old link stops working"            "$(code "$ROOT/vehicles.csv")" 404
check "17 turn it off"                        "$(code -b $CJ -H "$H" -X POST -H "$J" -d '{"enabled":false,"latitude":"","longitude":"","listingUrl":"","footer":""}' $B/api/admin/integrations/facebook)" 200
NEW=$(curl -sk -b $CJ -H "$H" $B/api/admin/integrations/facebook | sed 's/.*"feedUrl":"\([^"]*\)".*/\1/')
check "17b off: the link answers 404"         "$(code "${NEW/https:\/\/localhost/$B}")" 404

[ $FAIL = 0 ] && echo "all checks passed" || { echo "SOME CHECKS FAILED"; exit 1; }
