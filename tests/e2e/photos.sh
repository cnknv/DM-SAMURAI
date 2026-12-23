#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of vehicle photos on a throwaway "ZZ Test" org. Cleans up after itself (rows and files).
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2e01; D=00000000-0000-0000-0000-0000000e2ed1
OWN=00000000-0000-0000-0000-0000000e2e0a; TEC=00000000-0000-0000-0000-0000000e2e0c
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
# test passwords are random on every run: these throwaway accounts are deleted at the end
PW_OWNER=$(tok); PW_TECH=$(tok);
login() { printf '{"email":"%s","password":"%s"}' "$1" "$2"; }
T1=$(tok); T2=$(tok); W=$(mktemp -d); CJ=$W/owner; CJ2=$W/tech
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2e.example';
-- on a dev machine every browser shares one address with these tests: don't leave the sign-in limiter full
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%' OR key LIKE '%/two-factor/%';
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM sales.inventory_photo WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZT%';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D' OR user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE id = '$D';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  docker compose exec -T app rm -rf "/app/data/uploads/photos/$D"
  rm -rf "$W"
}
trap cleanup EXIT
pw() { printf '{"token":"%s","password":"%s"}' "$1" "$2"; }
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); printf '%s' "$R"; }

# a phone-style photo: stored sideways (EXIF orientation 6) with GPS coordinates; a PNG; and a non-image
docker compose exec -T -w /app/api app node --input-type=module -e "
import sharp from 'sharp';
const jpg = await sharp({ create: { width: 3000, height: 2000, channels: 3, background: '#782832' } }).jpeg()
  .withExif({ IFD0: { Make: 'TestPhone' }, IFD3: { GPSLatitudeRef: 'N', GPSLatitude: '30/1 16/1 0/1' } })
  .withMetadata({ orientation: 6 }).toBuffer();
process.stdout.write(jpg.toString('base64'));" | base64 -d > $W/car.jpg
docker compose exec -T -w /app/api app node --input-type=module -e "
import sharp from 'sharp';
process.stdout.write((await sharp({ create: { width: 800, height: 600, channels: 3, background: '#335' } }).png().toBuffer()).toString('base64'));" | base64 -d > $W/car.png
echo 'this is not an image' > $W/fake.jpg

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Test');
INSERT INTO platform.dealership (id, organization_id, name, timezone) VALUES ('$D', '$ORG', 'ZZ Test Motors', 'America/Chicago');
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e2e.example', 'Olive', 'Owner'), ('$TEC', '$ORG', 'tech@e2e.example', 'Toni', 'Tech');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$TEC', '$D', id FROM platform.role WHERE code = 'technician';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$TEC', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T1 $PW_OWNER)" $B/api/password-link/use
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T2 $PW_TECH)" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "$(login owner@e2e.example $PW_OWNER)" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "$(login tech@e2e.example $PW_TECH)" $B/api/auth/sign-in/email
$PSQL -c "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e2e.example'" >/dev/null
H="x-dealership-id: $D"
BODY='{"vin":"ZZT00000000000009","modelYear":2018,"make":"Toyota","model":"Camry","odometer":81230,"source":"auction","purchaseDate":"2026-11-20","purchasePrice":"14100","paidStatus":"paid","status":"available"}'
c -b $CJ -H "$H" -X POST -H "$J" -d "$BODY" $B/api/inventory >/dev/null; U=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R")
up() { c -b "$1" -H "$H" -F "photo=@$2;type=$3" $B/api/inventory/$U/photos; }

up $CJ $W/car.jpg image/jpeg >/dev/null;   echo "1 upload sideways phone jpeg: $R"; P1=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R")
up $CJ $W/car.png image/png >/dev/null;    echo "2 upload png:                 $R"; P2=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R")
up $CJ $W/fake.jpg image/jpeg >/dev/null;  echo "3 text file named .jpg:       $R"
up $CJ $W/car.jpg text/plain >/dev/null;   echo "4 wrong type:                 $R"
up $CJ2 $W/car.png image/png >/dev/null;   echo "5 technician uploads:         $R"
c -b $CJ -H "$H" $B/api/inventory/$U/photos >/dev/null; echo "6 list:                       $(grep -o '"id":"' <<<"$R" | wc -l | tr -d ' ') photos $(grep -o '\[[0-9]*\]$' <<<"$R")"
echo "7 thumb, header-less ?dealership: $(curl -sk -b $CJ -o $W/t.webp -w '%{http_code} %{content_type}' "$B/api/photos/$P1/thumb?dealership=$D")"
echo "8 large is upright, no metadata: $(docker compose exec -T -w /app/api app node --input-type=module -e "
import sharp from 'sharp'; const m = await sharp('/app/data/uploads/photos/$D/$U/$P1-large.webp').metadata();
console.log(m.format, m.width + 'x' + m.height, 'orientation', m.orientation ?? 'none', 'exif', m.exif ? 'PRESENT' : 'none')")"
echo "9 technician views photo:     $(curl -sk -b $CJ2 -o /dev/null -w '%{http_code}' "$B/api/photos/$P1/thumb?dealership=$D")"
echo "10 not signed in:             $(curl -sk -o /dev/null -w '%{http_code}' "$B/api/photos/$P1/thumb?dealership=$D")"
echo "11 no rooftop given:          $(curl -sk -b $CJ -o /dev/null -w '%{http_code}' "$B/api/photos/$P1/thumb")"
REAL=$($PSQL -c "SELECT id FROM platform.dealership WHERE id <> '$D' LIMIT 1")
echo "12 another rooftop's id:      $(curl -sk -b $CJ -o /dev/null -w '%{http_code}' "$B/api/photos/$P1/thumb?dealership=$REAL")"
echo "13 bad size:                  $(curl -sk -b $CJ -o /dev/null -w '%{http_code}' "$B/api/photos/$P1/original?dealership=$D")"
ONE="{\"ids\":[\"$P2\"]}"; BOTH="{\"ids\":[\"$P2\",\"$P1\"]}"
c -b $CJ -H "$H" -X POST -H "$J" -d "$ONE" $B/api/inventory/$U/photos/order >/dev/null; echo "14 reorder, missing a photo:  $R"
c -b $CJ -H "$H" -X POST -H "$J" -d "$BOTH" $B/api/inventory/$U/photos/order >/dev/null; echo "15 reorder:                   $R"
echo "16 main photo + count:        $($PSQL -c "SELECT CASE WHEN main_photo_id = '$P2' THEN 'png is main' ELSE 'WRONG' END || ', photos_count ' || photos_count FROM sales.v_inventory_list WHERE id = '$U'")"
# listing export: the car's row in vehicles.csv and its photos, in display order
EX="{\"ids\":[\"$U\"]}"
echo "16b export:                   $(curl -sk -b $CJ -H "$H" -X POST -H "$J" -d "$EX" -o $W/export.zip -w '%{http_code} %{content_type}' $B/api/inventory/export)"
echo "16c export files:             $(unzip -Z1 $W/export.zip | tr '\n' ' ')"
echo "16d csv header:               $(unzip -p $W/export.zip vehicles.csv | sed -n 1p | cut -d, -f1-8)"
echo "16e csv row:                  $(unzip -p $W/export.zip vehicles.csv | sed -n 2p | cut -d, -f1-9)"
echo "16f csv photos:               $(unzip -p $W/export.zip vehicles.csv | grep -o '[0-9]*,[0-9]*-01.jpg|[0-9]*-02.jpg')"
echo "16g photo 1 is a jpeg:        $(unzip -p $W/export.zip "$(unzip -Z1 $W/export.zip | grep -- '-01.jpg')" | head -c 3 | od -An -tx1 | tr -d ' ')"
echo "16h technician exports:       $(c -b $CJ2 -H "$H" -X POST -H "$J" -d "$EX" $B/api/inventory/export)"
echo "16i unknown car:              $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"ids":["00000000-0000-0000-0000-00000000dead"]}' $B/api/inventory/export)"
MANY=$(printf '"%s",' $(for i in $(seq 51); do printf '00000000-0000-0000-0000-%012d ' $i; done) | sed 's/,$//')
echo "16j 51 cars:                  $(c -b $CJ -H "$H" -X POST -H "$J" -d "{\"ids\":[$MANY]}" $B/api/inventory/export | grep -o '\[[0-9]*\]$')"
echo "17 technician deletes:        $(c -b $CJ2 -H "$H" -X POST -H "$J" -d '{}' $B/api/inventory/$U/photos/$P1/delete)"
echo "18 owner deletes:             $(c -b $CJ -H "$H" -X POST -H "$J" -d '{}' $B/api/inventory/$U/photos/$P1/delete)"
echo "19 files after delete:        $(docker compose exec -T app sh -c "ls /app/data/uploads/photos/$D/$U | tr '\n' ' '")"
echo "20 count after delete:        $($PSQL -c "SELECT photos_count FROM sales.inventory_unit WHERE id = '$U'")"
echo "21 deleted photo:             $(curl -sk -b $CJ -o /dev/null -w '%{http_code}' "$B/api/photos/$P1/thumb?dealership=$D")"
echo "22 outbox:                    $($PSQL -c "SELECT count(*) FROM platform.outbox_event WHERE dealership_id = '$D' AND event_type = 'inventory.photos_changed'") photos_changed events"
