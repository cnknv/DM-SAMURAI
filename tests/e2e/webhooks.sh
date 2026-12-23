#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the provider webhooks: Twilio delivery updates and incoming texts (STOP / START / HELP), SendGrid
# events (delivered, bounce, spam report), each signed here the way the provider signs it, plus forged and
# replayed requests. Never contacts Twilio or SendGrid: the requests come from this script.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e5001; D=00000000-0000-0000-0000-0000000e50d1; OWN=00000000-0000-0000-0000-0000000e500a
CU=00000000-0000-0000-0000-0000000e50c1; SND=00000000-0000-0000-0000-0000000e50f1
M1=00000000-0000-0000-0000-0000000e5101; M2=00000000-0000-0000-0000-0000000e5102; M3=00000000-0000-0000-0000-0000000e5103
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW=$(tok); T1=$(tok); CJ=$(mktemp); KEY=$(mktemp); KEY2=$(mktemp)
TW_SID=AC$(openssl rand -hex 16); TW_TOKEN=$(openssl rand -hex 16)
SHOP=+15125550299; CUST=+15125550281; STRANGER=+15125550282

cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e50.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
DELETE FROM comm.message_event WHERE message_id IN (SELECT id FROM comm.message WHERE dealership_id = '$D')
   OR provider_event_id LIKE 'SMe5%' OR provider_event_id LIKE 'e5-%' OR provider_event_id ~ '^invalid:[^:]+:(SMe5|e5-)';
DELETE FROM comm.suppression WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM comm.conversation WHERE dealership_id = '$D';
UPDATE comm.settings SET default_sms_sender_id = NULL, default_email_sender_id = NULL WHERE dealership_id = '$D';
DELETE FROM comm.sender_identity WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM platform.integration_credential WHERE dealership_id = '$D';
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id = '$OWN';
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE organization_id = '$ORG';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -f "$CJ" "$KEY" "$KEY2"
}
cleanup
trap cleanup EXIT
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); }
H="x-dealership-id: $D"
post() { c -b $CJ -H "$H" -X POST -H "$J" -d "$1" "$B$2"; }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }
q() { $PSQL -c "$1"; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails+1)); fi; }

# a request signed like Twilio does: HMAC-SHA1 of the public URL + each field name and value, sorted by name
#   twilio <path> <token> name=value ...
twilio() {
  local path=$1 token=$2; shift 2
  local data="$PUBLIC_URL$path" args=() kv
  while IFS= read -r kv; do data+="${kv%%=*}${kv#*=}"; done < <(printf '%s\n' "$@" | LC_ALL=C sort -t= -k1,1)
  for kv in "$@"; do args+=(--data-urlencode "$kv"); done
  local sig; sig=$(printf '%s' "$data" | openssl dgst -sha1 -hmac "$token" -binary | base64)
  c -X POST -H "x-twilio-signature: $sig" "${args[@]}" "$B$path"
}
# a batch signed like SendGrid does: ECDSA P-256 / SHA-256 over the timestamp + the raw body
#   sendgrid <key file> <json>
sendgrid() {
  local ts; ts=$(date +%s)
  local sig; sig=$(printf '%s%s' "$ts" "$2" | openssl dgst -sha256 -sign "$1" | base64 | tr -d '\n')
  c -X POST -H "$J" -H "x-twilio-email-event-webhook-signature: $sig" -H "x-twilio-email-event-webhook-timestamp: $ts" --data-binary "$2" "$B/webhooks/sendgrid/events"
}
openssl ecparam -name prime256v1 -genkey -noout -out "$KEY" 2>/dev/null
openssl ecparam -name prime256v1 -genkey -noout -out "$KEY2" 2>/dev/null
PUB=$(openssl ec -in "$KEY" -pubout -outform DER 2>/dev/null | base64 | tr -d '\n')

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Hooks');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, phone, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Hook Motors', 'America/Chicago', 'TX', '+15125550200', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES ('$OWN', '$ORG', 'owner@e50.example', 'Olive', 'Owner');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour');
INSERT INTO master.customer (id, dealership_id, customer_number, first_name, last_name) VALUES ('$CU', '$D', 'E5-1', 'Cass', 'Customer');
INSERT INTO master.customer_contact_point (customer_id, channel, value, is_primary) VALUES ('$CU', 'mobile', '$CUST', true), ('$CU', 'email', 'cass@e50.example', true);
INSERT INTO master.customer_consent (customer_id, consent_type, granted) VALUES ('$CU', 'sms_transactional', true);
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T1\",\"password\":\"$PW\"}" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"owner@e50.example\",\"password\":\"$PW\"}" $B/api/auth/sign-in/email
q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e50.example'" >/dev/null

# --- setup: Twilio (saved, never called), a number with an approved campaign, SendGrid's verification key ---
post "{\"enabled\":true,\"twilio\":{\"accountSid\":\"$TW_SID\",\"authToken\":\"$TW_TOKEN\",\"messagingServiceSid\":\"\"}}" /api/admin/integrations/sms; check "Twilio saved" "$(code)" "[200]"
q "INSERT INTO comm.sender_identity (id, dealership_id, channel, label, phone_e164, a2p_campaign_status) VALUES ('$SND', '$D', 'sms', 'Main', '$SHOP', 'approved');
   UPDATE comm.settings SET default_sms_sender_id = '$SND', quiet_hours_start = '00:00', quiet_hours_end = '00:00' WHERE dealership_id = '$D'" >/dev/null
post '{"enabled":true,"provider":"sendgrid","fromName":"ZZ","fromEmail":"office@zz.example","sendgrid":{"apiKey":"SG.e2etestkey00.e2etestkey00","webhookPublicKey":"not a key"}}' /api/admin/integrations/email
check "a bad verification key refused" "$(code)" "[400]"
post "{\"enabled\":true,\"provider\":\"sendgrid\",\"fromName\":\"ZZ\",\"fromEmail\":\"office@zz.example\",\"sendgrid\":{\"apiKey\":\"SG.e2etestkey00.e2etestkey00\",\"webhookPublicKey\":\"$PUB\"}}" /api/admin/integrations/email
check "SendGrid key saved" "$(code)" "[200]"
c -b $CJ -H "$H" $B/api/admin/integrations
check "key shown back" "$(grep -c "\"webhookPublicKey\":\"$PUB\"" <<<"$R")" "1"

# three messages already sent: two texts, one email
q "INSERT INTO comm.message (id, dealership_id, channel, direction, provider, customer_id, from_address, to_address, category, purpose, body, status, provider_message_id, sent_at) VALUES
   ('$M1', '$D', 'sms', 'outbound', 'twilio', '$CU', '$SHOP', '$CUST', 'transactional', 'payment_reminder', 'Hi', 'sent', 'SMe5out1', now()),
   ('$M2', '$D', 'sms', 'outbound', 'twilio', '$CU', '$SHOP', '$CUST', 'transactional', 'payment_reminder', 'Hi', 'sent', 'SMe5out2', now()),
   ('$M3', '$D', 'email', 'outbound', 'sendgrid', '$CU', 'office@zz.example', 'cass@e50.example', 'transactional', 'payment_receipt', 'Thanks', 'sent', 'e5xmsg', now())" >/dev/null
st() { q "SELECT status||coalesce(':'||error_code, '') FROM comm.message WHERE id = '$1'"; }

# --- Twilio delivery updates ---
twilio /webhooks/twilio/status wrong-token MessageSid=SMe5out1 MessageStatus=delivered
check "forged update refused" "$(code)" "[403]"
check "...and changes nothing" "$(st $M1)" "sent"
check "...but is stored, marked invalid" "$(q "SELECT signature_valid FROM comm.message_event WHERE provider_event_id LIKE 'invalid:%:SMe5out1:delivered'")" "f"
twilio /webhooks/twilio/status "$TW_TOKEN" MessageSid=SMe5out1 MessageStatus=sent AccountSid=$TW_SID
twilio /webhooks/twilio/status "$TW_TOKEN" MessageSid=SMe5out1 MessageStatus=delivered AccountSid=$TW_SID
check "delivered" "$(code) $(st $M1)" "[200] delivered"
check "delivered time recorded" "$(q "SELECT delivered_at IS NOT NULL FROM comm.message WHERE id = '$M1'")" "t"
twilio /webhooks/twilio/status "$TW_TOKEN" MessageSid=SMe5out1 MessageStatus=sent AccountSid=$TW_SID
check "a late 'sent' doesn't undo 'delivered'" "$(st $M1)" "delivered"
twilio /webhooks/twilio/status "$TW_TOKEN" MessageSid=SMe5out2 MessageStatus=undelivered ErrorCode=21610 AccountSid=$TW_SID
check "Twilio's 'they replied STOP' error" "$(st $M2)" "undelivered:21610"
check "...puts the number on do-not-contact" "$(q "SELECT reason FROM comm.suppression WHERE dealership_id = '$D' AND address = '$CUST' AND lifted_at IS NULL")" "stop_keyword"
q "UPDATE comm.suppression SET lifted_at = now() WHERE dealership_id = '$D'" >/dev/null

# --- incoming texts ---
twilio /webhooks/twilio/sms "$TW_TOKEN" MessageSid=SMe5in1 From=$CUST To=$SHOP Body="Running late, will pay Friday" NumMedia=0
check "a reply is accepted" "$(code)" "[200]"
check "...kept, matched to the customer" "$(q "SELECT direction||':'||status||':'||(customer_id = '$CU') FROM comm.message WHERE provider_message_id = 'SMe5in1'")" "inbound:received:true"
check "...in a conversation with one unread" "$(q "SELECT unread_count||':'||(customer_id = '$CU') FROM comm.conversation WHERE dealership_id = '$D' AND customer_address = '$CUST'")" "1:true"
twilio /webhooks/twilio/sms "$TW_TOKEN" MessageSid=SMe5in1 From=$CUST To=$SHOP Body="Running late, will pay Friday" NumMedia=0
check "Twilio retrying the same text: kept once" "$(q "SELECT count(*)||':'||max(c.unread_count) FROM comm.message m JOIN comm.conversation c ON c.id = m.conversation_id WHERE m.provider_message_id = 'SMe5in1'")" "1:1"
twilio /webhooks/twilio/sms wrong-token MessageSid=SMe5in2 From=$CUST To=$SHOP Body=STOP
check "forged STOP refused" "$(code)" "[403]"
check "...nobody suppressed" "$(q "SELECT count(*) FROM comm.suppression WHERE dealership_id = '$D' AND lifted_at IS NULL")" "0"

twilio /webhooks/twilio/sms "$TW_TOKEN" MessageSid=SMe5in3 From=$CUST To=$SHOP Body=" Stop " NumMedia=0
check "STOP: on do-not-contact" "$(q "SELECT channel||':'||scope||':'||reason FROM comm.suppression WHERE dealership_id = '$D' AND address = '$CUST' AND lifted_at IS NULL")" "sms:all:stop_keyword"
check "STOP: consent withdrawn" "$(q "SELECT string_agg(consent_type||'='||granted, ',' ORDER BY consent_type) FROM (SELECT DISTINCT ON (consent_type) consent_type, granted FROM master.customer_consent WHERE customer_id = '$CU' ORDER BY consent_type, captured_at DESC, id) x")" "sms_marketing=false,sms_transactional=false"
check "STOP: customer marked do not contact" "$(q "SELECT do_not_contact FROM master.customer WHERE id = '$CU'")" "t"
check "unread: both texts" "$(q "SELECT unread_count FROM comm.conversation WHERE dealership_id = '$D' AND customer_address = '$CUST'")" "2"

twilio /webhooks/twilio/sms "$TW_TOKEN" MessageSid=SMe5in4 From=$CUST To=$SHOP Body=START NumMedia=0
check "START: lifted" "$(q "SELECT count(*) FROM comm.suppression WHERE dealership_id = '$D' AND address = '$CUST' AND lifted_at IS NULL")" "0"
check "START: account texts allowed again" "$(q "SELECT granted FROM master.customer_consent WHERE customer_id = '$CU' AND consent_type = 'sms_transactional' ORDER BY captured_at DESC, id LIMIT 1")" "t"
check "START: marketing still off" "$(q "SELECT granted FROM master.customer_consent WHERE customer_id = '$CU' AND consent_type = 'sms_marketing' ORDER BY captured_at DESC LIMIT 1")" "f"

twilio /webhooks/twilio/sms "$TW_TOKEN" MessageSid=SMe5in5 From=$STRANGER To=$SHOP Body=help NumMedia=0
check "HELP: an answer is queued" "$(q "SELECT status||':'||to_address FROM comm.message WHERE dealership_id = '$D' AND direction = 'outbound' AND purpose = 'manual' ORDER BY queued_at DESC LIMIT 1")" "queued:$STRANGER"
check "HELP: it gives the rooftop's name and phone" "$(q "SELECT body FROM comm.message WHERE dealership_id = '$D' AND purpose = 'manual' ORDER BY queued_at DESC LIMIT 1")" "ZZ Hook Motors: for help call +15125550200. Reply STOP to stop texts."
q "UPDATE comm.message SET status = 'canceled' WHERE dealership_id = '$D' AND status = 'queued'" >/dev/null # never reaches the worker's Twilio
check "a stranger's text: kept, no customer" "$(q "SELECT customer_id IS NULL FROM comm.message WHERE provider_message_id = 'SMe5in5'")" "t"
twilio /webhooks/twilio/sms "$TW_TOKEN" MessageSid=SMe5in6 From=$CUST To=+15125550000 Body=STOP
check "a text to a number no rooftop has: refused" "$(code)" "[403]"

# --- SendGrid ---
EV1="[{\"event\":\"delivered\",\"sg_event_id\":\"e5-1\",\"sg_message_id\":\"e5xmsg.filter001\",\"email\":\"cass@e50.example\",\"timestamp\":1766400000,\"ds_message_id\":\"$M3\"}]"
sendgrid "$KEY2" "$EV1"
check "signed with another key: refused" "$(code) $(st $M3)" "[403] sent"
sendgrid "$KEY" "$EV1"
check "delivered" "$(code) $(st $M3)" "[200] delivered"
sendgrid "$KEY" "[{\"event\":\"open\",\"sg_event_id\":\"e5-2\",\"sg_message_id\":\"e5xmsg.filter001\",\"email\":\"cass@e50.example\",\"timestamp\":1766400060}]"
check "opened (found by SendGrid's message id)" "$(st $M3)" "opened"
sendgrid "$KEY" "[{\"event\":\"spamreport\",\"sg_event_id\":\"e5-3\",\"email\":\"Cass@E50.example\",\"timestamp\":1766400120,\"ds_message_id\":\"$M3\"},{\"event\":\"spamreport\",\"sg_event_id\":\"e5-3\",\"email\":\"cass@e50.example\",\"timestamp\":1766400120,\"ds_message_id\":\"$M3\"}]"
check "spam report: status" "$(st $M3)" "spam_report"
check "spam report: email on do-not-contact once" "$(q "SELECT count(*)||':'||max(reason) FROM comm.suppression WHERE dealership_id = '$D' AND channel = 'email' AND address = 'cass@e50.example'")" "1:spam_report"
check "each event stored once" "$(q "SELECT count(*) FROM comm.message_event WHERE provider = 'sendgrid' AND provider_event_id LIKE 'e5-%' AND signature_valid")" "3"
c -X POST -H "$J" --data-binary 'nope' "$B/webhooks/sendgrid/events"
check "not JSON: 400" "$(code)" "[400]"

echo
[ $fails = 0 ] && echo "all checks passed" || { echo "$fails check(s) failed"; exit 1; }
