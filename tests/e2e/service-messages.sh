#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the automatic service messages on a throwaway "ZZ Service Msgs" org: the advisor sends the estimate,
# the customer approves one job and declines the other from the link (public, signed), "your car is ready" goes out
# when the work is done, and invoicing books a maintenance reminder that the worker sends when its day comes.
# Nothing is set up for sending, so every message is recorded as "not sent: not set up", with its body rendered.
# The rooftop's time zone is picked so it's midday there (reminders only go out 10:00–18:00).
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e5f01; D=00000000-0000-0000-0000-0000000e5fd1
OWN=00000000-0000-0000-0000-0000000e5f0a; ADV=00000000-0000-0000-0000-0000000e5f0b
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW1=$(tok); PW2=$(tok); T1=$(tok); T2=$(tok)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e5f.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM service.service_reminder WHERE dealership_id = '$D';
DELETE FROM service.ro_payment WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.ro_job WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.ro_fee WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.repair_order WHERE dealership_id = '$D';
DELETE FROM service.labor_rate WHERE dealership_id = '$D';
DELETE FROM master.vehicle_ownership WHERE customer_id IN (SELECT id FROM master.customer WHERE dealership_id = '$D');
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZM%';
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
W=$(mktemp -d); CJ=$W/owner; CJA=$W/advisor
trap cleanup EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails + 1)); fi; }
q() { $PSQL -c "$1"; }
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); }
H="x-dealership-id: $D"
post() { c -b "$1" -H "$H" -X POST -H "$J" -d "$2" "$B$3"; }
get() { c -b "$1" -H "$H" "$B$2"; }
pub() { if [ $# = 2 ]; then c -X POST -H "$J" -d "$2" "$B$1"; else c "$B$1"; fi; }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }
field() { grep -o "\"$1\":\"[^\"]*\"" <<<"$R" | head -1 | cut -d'"' -f4; }
msgs() { q "SELECT string_agg(channel||':'||coalesce(blocked_reason, status), ',' ORDER BY channel) FROM comm.message WHERE dealership_id = '$D' AND purpose = '$1'"; }
body() { q "SELECT body FROM comm.message WHERE dealership_id = '$D' AND purpose = '$1' AND channel = '$2'"; }

# a time zone where it's midday now, so the maintenance reminder goes out whenever this runs
TZ_NOON=$(q "SELECT CASE WHEN o > 0 THEN 'Etc/GMT-'||o WHEN o < 0 THEN 'Etc/GMT+'||(-o) ELSE 'UTC' END
  FROM (SELECT ((12 - extract(hour FROM now() AT TIME ZONE 'UTC')::int + 36) % 24) - 12 AS o) x")
$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Service Msgs');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate, phone)
  VALUES ('$D', '$ORG', 'ZZ Msg Motors', '$TZ_NOON', 'TX', 150, 8.25, '+15125550100');
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e5f.example', 'Olive', 'Owner'), ('$ADV', '$ORG', 'adv@e5f.example', 'Avery', 'Advisor');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$ADV', '$D', id FROM platform.role WHERE code = 'service_advisor';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$ADV', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
SQL
for p in "$T1 $PW1" "$T2 $PW2"; do set -- $p; curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$1\",\"password\":\"$2\"}" $B/api/password-link/use; done
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"owner@e5f.example\",\"password\":\"$PW1\"}" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJA -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"adv@e5f.example\",\"password\":\"$PW2\"}" $B/api/auth/sign-in/email
q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e5f.example'" >/dev/null

post $CJ '{"customer":"100","internal":"60"}' /api/service/rates
post $CJA '{"roType":"customer","newCustomer":{"firstName":"Rosa","lastName":"Repair","phone":"(512) 555-0188","email":"rosa@e5f.example"},"vehicle":{"vin":"ZZM00000000000001","modelYear":2016,"make":"Toyota","model":"Corolla"},"mileageIn":88000,"concern":"Brakes squeal"}' /api/service/ros
RO=$(field id); check "RO opened" "$(code)" "[200]"
JA='{"payType":"customer","status":"recommended","complaint":"Brakes squeal","hours":"1","rate":"100","parts":[{"description":"Pads","quantity":"1","unitCost":"30","unitPrice":"50"}]}'
JB='{"payType":"customer","status":"recommended","complaint":"Wipers streak","hours":"0.2","rate":"100","parts":[]}'
post $CJA "{\"mileageIn\":88000,\"jobs\":[$JA,$JB],\"fees\":[]}" /api/service/ros/$RO; check "two jobs to approve" "$(code)" "[200]"

echo "-- the estimate"
post $CJA '{"notice":"vehicle_ready","channels":["sms"]}' /api/service/ros/$RO/notify; check "not ready before the work" "$(code) $(grep -c not_done <<<"$R")" "[409] 1"
get $CJA /api/service/ros/$RO/notify; check "card: both reachable" "$(grep -o '"reachable":{[^}]*}' <<<"$R")" '"reachable":{"sms":true,"email":true}'
post $CJA '{"notice":"ro_estimate_approval","channels":["sms","email"]}' /api/service/ros/$RO/notify; check "estimate sent" "$(code)" "[200]"
check "a text and an email, recorded" "$(msgs ro_estimate_approval)" "email:not_configured,sms:not_configured"
TXT=$(body ro_estimate_approval sms)
# $50 pads + $100 labor, $50 taxed at 8.25% = $4.13; wipers $20: everything $174.13
check "the text gives the total if all approved" "$(grep -o '\$174.13' <<<"$TXT")" '$174.13'
LINK=$(grep -o "/estimate/$RO\.[A-Za-z0-9_-]*" <<<"$TXT"); TOKEN=${LINK#/estimate/}
check "with the customer's link" "${TOKEN%%.*}" "$RO"

echo "-- the customer's page"
pub "/api/public/estimates/${TOKEN%?}x"; check "a tampered link is refused" "$(code)" "[404]"
pub /api/public/estimates/$TOKEN; check "the page opens" "$(code) $(grep -o '"canApprove":true' <<<"$R")" '[200] "canApprove":true'
check "no costs on it" "$(grep -c 'unitCost\|cost' <<<"$R")" "0"
JOBA=$(q "SELECT id FROM service.ro_job WHERE repair_order_id = '$RO' AND line_code = 'A'"); JOBB=$(q "SELECT id FROM service.ro_job WHERE repair_order_id = '$RO' AND line_code = 'B'")
pub /api/public/estimates/$TOKEN/approve "{\"approve\":[\"$JOBA\"],\"decline\":[],\"name\":\"Rosa Repair\"}"; check "each job needs an answer" "$(code)" "[400]"
pub /api/public/estimates/$TOKEN/approve "{\"approve\":[\"$JOBA\"],\"decline\":[\"$JOBB\"],\"name\":\" \"}"; check "a name is needed" "$(code)" "[400]"
pub /api/public/estimates/$TOKEN/approve "{\"approve\":[\"$JOBA\"],\"decline\":[\"$JOBB\"],\"name\":\"Rosa Repair\"}"; check "approved A, declined B" "$(code)" "[200]"
check "RO open with what they approved, signed online" "$(q "SELECT status||' '||authorized_amount||' '||authorization_method||' '||authorized_by_name FROM service.repair_order WHERE id = '$RO'")" "open 154.13 online Rosa Repair"
check "B declined online" "$(q "SELECT status||' '||declined_reason FROM service.ro_job WHERE id = '$JOBB'")" "declined Declined online"
pub /api/public/estimates/$TOKEN/approve "{\"approve\":[\"$JOBA\"],\"decline\":[\"$JOBB\"],\"name\":\"Rosa Repair\"}"; check "can't answer twice" "$(code)" "[409]"
post $CJA '{"notice":"ro_estimate_approval","channels":["sms"]}' /api/service/ros/$RO/notify; check "nothing left to send" "$(code)" "[409]"

echo "-- vehicle ready, then the maintenance reminder"
post $CJA '{"cause":"Pads worn","correction":"Replaced front pads"}' /api/service/ros/$RO/jobs/$JOBA/story
post $CJA '{}' /api/service/ros/$RO/complete; check "work done" "$(code)" "[200]"
check "ready text and email, on by default" "$(msgs vehicle_ready)" "email:not_configured,sms:not_configured"
check "with the balance due" "$(grep -o '\$154.13' <<<"$(body vehicle_ready sms)")" '$154.13'
post $CJA '{}' /api/service/ros/$RO/invoice; check "invoiced" "$(code)" "[200]"
check "a reminder 6 months out" "$(q "SELECT status||' '||(due_date = (now() AT TIME ZONE '$TZ_NOON')::date + interval '6 months') FROM service.service_reminder WHERE dealership_id = '$D'")" "pending true"
q "UPDATE service.service_reminder SET due_date = (now() AT TIME ZONE '$TZ_NOON')::date WHERE dealership_id = '$D'" >/dev/null
docker compose restart worker >/dev/null 2>&1   # the hourly run also runs at start
for _ in $(seq 1 20); do [ "$(q "SELECT status FROM service.service_reminder WHERE dealership_id = '$D'")" != pending ] && break; sleep 1; done
check "the worker sent it (recorded; nothing set up, so not delivered)" "$(msgs maintenance_reminder)" "email:not_configured,sms:not_configured"
check "online booking off: it says to call" "$(grep -ci 'call +15125550100\|call us at +15125550100' <<<"$(body maintenance_reminder sms)$(body maintenance_reminder email)")" "2"
check "not sent anywhere: dismissed, not retried" "$(q "SELECT status FROM service.service_reminder WHERE dealership_id = '$D'")" "dismissed"

echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
