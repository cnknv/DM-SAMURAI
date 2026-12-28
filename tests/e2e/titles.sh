#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of titles and temp tags on a throwaway "ZZ Titles" org: two cars come in without titles, one gets its
# title (via a lien release), is sold, leaves on a temp tag (the rooftop's number of days), the tag is voided and
# replaced, the buyer's title goes to the DMV and is issued; then a sold car is unwound and its tag dies with it.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e7101; D=00000000-0000-0000-0000-0000000e71d1
OWN=00000000-0000-0000-0000-0000000e710a; SAL=00000000-0000-0000-0000-0000000e710b
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW1=$(tok); PW2=$(tok); T1=$(tok); T2=$(tok)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e71.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
DELETE FROM platform.accounting_line WHERE entry_id IN (SELECT id FROM platform.accounting_entry WHERE dealership_id = '$D');
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D' AND reverses_entry_id IS NOT NULL;
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM sales.temp_tag WHERE dealership_id = '$D';
DELETE FROM sales.title_record WHERE dealership_id = '$D';
DELETE FROM sales.lead_interest WHERE dealership_id = '$D';
DELETE FROM sales.lead WHERE dealership_id = '$D';
DELETE FROM sales.deal WHERE dealership_id = '$D';
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZT%';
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
id() { field id; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Titles');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Titles Motors', 'America/Chicago', 'TX', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e71.example', 'Olive', 'Owner'), ('$SAL', '$ORG', 'sales@e71.example', 'Sam', 'Sales');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$SAL', '$D', id FROM platform.role WHERE code = 'sales';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$SAL', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
SQL
for p in "$T1 $PW1" "$T2 $PW2"; do set -- $p; curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$1\",\"password\":\"$2\"}" $B/api/password-link/use; done
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"owner@e71.example\",\"password\":\"$PW1\"}" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJS -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"sales@e71.example\",\"password\":\"$PW2\"}" $B/api/auth/sign-in/email
q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e71.example'" >/dev/null
TODAY=$(q "SELECT (now() AT TIME ZONE 'America/Chicago')::date")
plus() { q "SELECT ('$TODAY'::date + $1)::text"; }
CAR='"modelYear":2018,"make":"Toyota","model":"Camry","odometer":81230,"source":"auction","purchaseDate":"2026-11-20","status":"available","listPrice":"15995","purchasePrice":"10000","paidStatus":"paid"'

echo "-- cars come in without titles"
post $CJ "{\"vin\":\"ZZT00000000000001\",$CAR}" /api/inventory; U1=$(id)
post $CJ "{\"vin\":\"ZZT00000000000002\",$CAR}" /api/inventory; U2=$(id)
get $CJS /api/titles; check "both in stock, no title in hand" "$(code) $(num notInHand) $(num buyersWaiting)" "[200] 2 0"
get $CJS /api/titles/unit/$U1; check "sales sees the title, can't edit it" "$(code) $(grep -o '"canEdit":[a-z]*' <<<"$R") $(grep -o '"inbound":null' <<<"$R")" '[200] "canEdit":false "inbound":null'

echo "-- our title"
post $CJS '{"direction":"inbound","status":"in_hand"}' /api/titles/unit/$U1; check "sales can't update a title" "$(code)" "[403]"
post $CJ '{"direction":"inbound","status":"problem"}' /api/titles/unit/$U1; check "a problem needs a note" "$(code)" "[400]"
post $CJ '{"direction":"inbound","status":"issued"}' /api/titles/unit/$U1; check "not an inbound status" "$(code)" "[400]"
post $CJ '{"direction":"inbound","status":"awaiting_lien_release","titleState":"tx","titleNumber":"12345678","lienholder":"First Bank"}' /api/titles/unit/$U1
check "waiting on the seller's lien release" "$(code) $(q "SELECT status||' '||title_state||' '||coalesce(received_at::text, '-') FROM sales.title_record WHERE inventory_unit_id = '$U1'")" "[200] awaiting_lien_release TX -"
post $CJ '{"direction":"inbound","status":"in_hand","titleState":"TX","titleNumber":"12345678"}' /api/titles/unit/$U1
check "in hand today, lien gone, one record" "$(q "SELECT count(*)||' '||max(received_at)::text||' '||coalesce(max(lienholder), '-') FROM sales.title_record WHERE inventory_unit_id = '$U1'")" "1 $TODAY -"
post $CJ '{"direction":"outbound","status":"sent_to_dmv"}' /api/titles/unit/$U1; check "no buyer's title before it's sold" "$(code) $(field error)" "[409] not_sold"
get $CJ /api/titles; check "one car left without a title" "$(num notInHand)" "1"

echo "-- sold: the temp tag"
post $CJS "{\"inventoryUnitId\":\"$U1\",\"dealType\":\"cash\",\"source\":\"phone\",\"newBuyer\":{\"firstName\":\"Nia\",\"lastName\":\"Buyer\",\"phone\":\"512 555 0150\"}}" /api/deals; DL=$(id)
post $CJS "{\"tagNumber\":\"T100\",\"issuedOn\":\"$TODAY\"}" /api/deals/$DL/temp-tags; check "no tag on a quote" "$(code) $(field error)" "[409] not_sold"
DESK="{\"dealType\":\"cash\",\"sellingPrice\":\"15995\",\"discount\":\"0\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"150\"}],\"downPayment\":\"17144.69\",\"paymentMethod\":\"check\",\"contractDate\":\"$TODAY\",\"odometerOut\":81300}"
post $CJS "$DESK" /api/deals/$DL; post $CJS '{}' /api/deals/$DL/sign; check "signed" "$(code)" "[200]"
get $CJ /api/titles; check "buyer waiting, no tag yet" "$(num buyersWaiting) $(num noTag) $(num notInHand)" "1 1 1"
q "UPDATE platform.dealership SET temp_tag_days = 45 WHERE id = '$D'" >/dev/null
post $CJS "{\"tagNumber\":\"t100\",\"issuedOn\":\"$TODAY\"}" /api/deals/$DL/temp-tags
check "sales issues the tag: good for the rooftop's 45 days" "$(code) $(field expiresOn)" "[200] $(plus 45)"
check "tag number kept in capitals" "$(q "SELECT tag_number FROM sales.temp_tag WHERE deal_id = '$DL'")" "T100"
post $CJS "{\"tagNumber\":\"T101\",\"issuedOn\":\"$TODAY\"}" /api/deals/$DL/temp-tags; check "one live tag per sale" "$(code) $(field error)" "[409] live_tag_exists"
get $CJ /api/titles; check "45 days left on the list" "$(num days_left) $(num noTag)" "45 0"
TAG=$(q "SELECT id FROM sales.temp_tag WHERE deal_id = '$DL'")
post $CJS '{"reason":"lost"}' /api/temp-tags/$TAG/void; check "sales can't void a tag" "$(code)" "[403]"
post $CJ '{"reason":""}' /api/temp-tags/$TAG/void; check "voiding needs a reason" "$(code)" "[400]"
post $CJ '{"reason":"blew off on the highway"}' /api/temp-tags/$TAG/void; check "voided" "$(code)" "[200]"
post $CJ '{"reason":"again"}' /api/temp-tags/$TAG/void; check "only once" "$(code)" "[409]"
post $CJS "{\"tagNumber\":\"T100\",\"issuedOn\":\"$TODAY\"}" /api/deals/$DL/temp-tags; check "a used tag number is refused" "$(code) $(field path)" "[400] tagNumber"
post $CJS "{\"tagNumber\":\"T101\",\"issuedOn\":\"$TODAY\",\"expiresOn\":\"$TODAY\"}" /api/deals/$DL/temp-tags; check "expires after it's issued" "$(code) $(field path)" "[400] expiresOn"
post $CJS "{\"tagNumber\":\"T101\",\"issuedOn\":\"$TODAY\",\"expiresOn\":\"$(plus 30)\",\"stateReference\":\"WD-998\"}" /api/deals/$DL/temp-tags
check "replacement tag with its own expiry" "$(code) $(field expiresOn)" "[200] $(plus 30)"
get $CJ /api/titles/unit/$U1; check "the car shows the live tag and the voided one" "$(grep -o '"tag_number":"T10[01]"' <<<"$R" | paste -sd' ' -) $(grep -o '"void_reason":"[^"]*"' <<<"$R")" '"tag_number":"T101" "tag_number":"T100" "void_reason":"blew off on the highway"'

echo "-- the buyer's title"
post $CJ '{"direction":"outbound","status":"sent_to_dmv","trackingNumber":"1Z999"}' /api/titles/unit/$U1
check "sent to the DMV today" "$(code) $(q "SELECT sent_at::text||' '||coalesce(completed_at::text, '-') FROM sales.title_record WHERE inventory_unit_id = '$U1' AND direction = 'outbound'")" "[200] $TODAY -"
post $CJ '{"direction":"outbound","status":"issued","trackingNumber":"1Z999"}' /api/titles/unit/$U1
check "issued: done today, sent date kept" "$(q "SELECT sent_at::text||' '||completed_at::text FROM sales.title_record WHERE inventory_unit_id = '$U1' AND direction = 'outbound'")" "$TODAY $TODAY"
get $CJ /api/titles; check "nothing open for the sold car" "$(num buyersWaiting) $(num notInHand)" "0 1"
check "every change in the audit log" "$(q "SELECT count(*) FROM platform.audit_log WHERE dealership_id = '$D' AND table_name = 'title_record'")" "4"

echo "-- unwound: the tag dies with the sale"
post $CJ '{}' /api/deals/$DL/finalize; check "finalized" "$(code)" "[200]"
post $CJ '{"reason":"buyer brought it back"}' /api/deals/$DL/unwind; check "unwound" "$(code)" "[200]"
check "live tag voided, buyer's title cleared, ours kept" "$(q "SELECT (SELECT count(*) FROM sales.temp_tag WHERE deal_id = '$DL' AND voided_at IS NULL)||' '||(SELECT string_agg(direction, ',') FROM sales.title_record WHERE inventory_unit_id = '$U1')")" "0 inbound"
get $CJ /api/titles/unit/$U1; check "back in stock: no sale on the card" "$(grep -o '"deal":null' <<<"$R")" '"deal":null'

echo "-- rooftop setting"
get $CJ /api/admin/rooftop; check "temp tag days on the rooftop" "$(num temp_tag_days)" "45"

[ $fails -eq 0 ] && echo "ALL PASSED" || { echo "$fails FAILED"; exit 1; }
