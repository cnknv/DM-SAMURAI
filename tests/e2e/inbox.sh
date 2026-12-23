#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of the inbox: conversations per person and per unknown number, filters, unread counts, and replies through
# comm.send(). The worker is stopped while it runs, so the queued replies never reach Twilio or SendGrid.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e6001; D=00000000-0000-0000-0000-0000000e60d1; OWN=00000000-0000-0000-0000-0000000e600a
CU=00000000-0000-0000-0000-0000000e60c1; LEE=00000000-0000-0000-0000-0000000e60c2; SND=00000000-0000-0000-0000-0000000e60f1
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW=$(tok); T1=$(tok); CJ=$(mktemp)
TW_SID=AC$(openssl rand -hex 16); TW_TOKEN=$(openssl rand -hex 16)
SHOP=+15125550399; CUST=+15125550381; STRANGER=+15125550382; NOBODY=+15125550383

cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e60.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
DELETE FROM comm.message_event WHERE message_id IN (SELECT id FROM comm.message WHERE dealership_id = '$D') OR provider_event_id LIKE 'SMe6%';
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
  rm -f "$CJ"
}
cleanup
docker compose stop worker >/dev/null 2>&1
trap 'cleanup; docker compose start worker >/dev/null 2>&1' EXIT
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); }
H="x-dealership-id: $D"
post() { c -b $CJ -H "$H" -X POST -H "$J" -d "$1" "$B$2"; }
get() { c -b $CJ -H "$H" "$B$1"; }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }
q() { $PSQL -c "$1"; }
# who's listed, in order: names, or the number for someone not saved yet
who() { grep -o '"number":[^,]*,"last_at":"[^"]*","last_reply_at":[^,]*,"display_name":[^,]*' <<<"$R" \
  | sed -E 's/"number":"?([^",]*)"?,.*"display_name":"?([^",]*)"?/\2\1/; s/null//g' | paste -sd, -; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails+1)); fi; }
twilio() { # a request signed like Twilio does (see webhooks.sh)
  local path=$1 token=$2; shift 2
  local data="$PUBLIC_URL$path" args=() kv
  while IFS= read -r kv; do data+="${kv%%=*}${kv#*=}"; done < <(printf '%s\n' "$@" | LC_ALL=C sort -t= -k1,1)
  for kv in "$@"; do args+=(--data-urlencode "$kv"); done
  local sig; sig=$(printf '%s' "$data" | openssl dgst -sha1 -hmac "$token" -binary | base64)
  c -X POST -H "x-twilio-signature: $sig" "${args[@]}" "$B$path"
}

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Inbox');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, phone, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Inbox Motors', 'America/Chicago', 'TX', '+15125550300', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES ('$OWN', '$ORG', 'owner@e60.example', 'Olive', 'Owner');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour');
INSERT INTO master.customer (id, dealership_id, customer_number, first_name, last_name) VALUES
  ('$CU', '$D', 'E6-1', 'Cass', 'Customer'), ('$LEE', '$D', 'E6-2', 'Lee', 'Quiet');
INSERT INTO master.customer_contact_point (customer_id, channel, value, is_primary) VALUES ('$CU', 'mobile', '$CUST', true), ('$CU', 'email', 'cass@e60.example', true);
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T1\",\"password\":\"$PW\"}" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"owner@e60.example\",\"password\":\"$PW\"}" $B/api/auth/sign-in/email
q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e60.example'" >/dev/null
post "{\"enabled\":true,\"twilio\":{\"accountSid\":\"$TW_SID\",\"authToken\":\"$TW_TOKEN\",\"messagingServiceSid\":\"\"}}" /api/admin/integrations/sms; check "Twilio saved" "$(code)" "[200]"
post '{"enabled":true,"provider":"sendgrid","fromName":"ZZ","fromEmail":"office@zz.example","sendgrid":{"apiKey":"SG.e2etestkey00.e2etestkey00"}}' /api/admin/integrations/email
check "SendGrid saved" "$(code)" "[200]"
q "INSERT INTO comm.sender_identity (id, dealership_id, channel, label, phone_e164, a2p_campaign_status) VALUES ('$SND', '$D', 'sms', 'Main', '$SHOP', 'approved');
   UPDATE comm.settings SET default_sms_sender_id = '$SND' WHERE dealership_id = '$D'" >/dev/null

# Cass got a reminder on Nov 2 and a staff invite email went out (not a conversation); a test text went to a number nobody uses
q "INSERT INTO comm.message (dealership_id, channel, direction, provider, customer_id, from_address, to_address, category, purpose, body, status, sent_at) VALUES
   ('$D', 'sms', 'outbound', 'twilio', '$CU', '$SHOP', '$CUST', 'transactional', 'payment_reminder', 'Your payment is due', 'delivered', '2026-11-02 15:00-06'),
   ('$D', 'email', 'outbound', 'sendgrid', NULL, 'office@zz.example', 'new@e60.example', 'account', 'staff_invite', 'Join', 'sent', now()),
   ('$D', 'sms', 'outbound', 'twilio', NULL, '$SHOP', '$NOBODY', 'account', 'manual', 'Test', 'sent', now())" >/dev/null
# then Cass and a stranger text in
twilio /webhooks/twilio/sms "$TW_TOKEN" MessageSid=SMe6in1 From=$CUST To=$SHOP 'Body=Got it, thanks'; check "Cass texts in" "$(code)" "[200]"
twilio /webhooks/twilio/sms "$TW_TOKEN" MessageSid=SMe6in2 From=$STRANGER To=$SHOP 'Body=Is the Civic still for sale?'; check "a stranger texts in" "$(code)" "[200]"

get /api/inbox; check "conversations, newest first (no staff emails, test texts or quiet people)" "$(who)" "$STRANGER,Cass Customer"
check "unread counts" "$(grep -o '"unread":[0-9]*' <<<"$R" | paste -sd, -)" '"unread":1,"unread":1'
get "/api/inbox?kind=unknown"; check "not saved yet" "$(who)" "$STRANGER"
get "/api/inbox?kind=lead"; check "leads" "$(who)" "Cass Customer"
get "/api/inbox?kind=customer"; check "customers (nobody bought yet)" "$(who)" ""
get "/api/inbox?q=cass"; check "search by name" "$(who)" "Cass Customer"
get "/api/inbox?q=0382"; check "search by number" "$(who)" "$STRANGER"
get "/api/inbox?activity=sent&from=2026-11-02&to=2026-11-02"; check "sent on Nov 2" "$(who)" "Cass Customer"
get "/api/inbox?activity=received&from=2026-11-02&to=2026-11-02"; check "nothing received on Nov 2" "$(who)" ""
get "/api/inbox?from=2026-11-03"; check "a start date alone is fine" "$(code)" "[200]"
get "/api/inbox?from=nope"; check "bad date refused" "$(code)" "[400]"
get "/api/inbox?format=csv"; check "CSV download" "$(sed -n 2p <<<"$R" | cut -d, -f1-3)" "\"$STRANGER\",\"Not saved\",\"$STRANGER\""

get "/api/inbox/thread?customerId=$CU"; check "Cass's conversation, oldest first" "$(grep -o '"body":"[^"]*"' <<<"$R" | paste -sd, -)" '"body":"Your payment is due","body":"Got it, thanks"'
get "/api/inbox/thread?number=%2B15125550382"; check "the stranger's conversation" "$(grep -o '"body":"[^"]*"' <<<"$R")" '"body":"Is the Civic still for sale?"'
get "/api/inbox/thread"; check "who is required" "$(code)" "[400]"

get /api/inbox/unread; check "menu badge: 2 unread" "$R" '{"unread":2} [200]'
post "{\"customerId\":\"$CU\"}" /api/inbox/read; check "open Cass's conversation" "$(code)" "[200]"
get /api/inbox/unread; check "menu badge after opening Cass's: 1" "$R" '{"unread":1} [200]'
get /api/inbox; check "Cass is read, the stranger isn't" "$(grep -o '"unread":[0-9]*' <<<"$R" | paste -sd, -)" '"unread":1,"unread":0'

# replies
post "{\"who\":{\"number\":\"$STRANGER\"},\"channel\":\"sms\",\"body\":\"Yes it is! Want to come see it?\"}" /api/inbox/send
check "reply to the stranger (they texted first)" "$(grep -o '"status":"[a-z]*"' <<<"$R")" '"status":"queued"'
post "{\"who\":{\"number\":\"$NOBODY\"},\"channel\":\"sms\",\"body\":\"Hello\"}" /api/inbox/send
check "a number that never texted us is refused" "$(grep -o '"blockedReason":"[a-z_]*"' <<<"$R")" '"blockedReason":"no_relationship"'
post "{\"who\":{\"customerId\":\"$CU\"},\"channel\":\"email\",\"body\":\"Your title is ready.\"}" /api/inbox/send
check "email Cass" "$(grep -o '"status":"[a-z]*"' <<<"$R")" '"status":"queued"'
check "...with a subject" "$(q "SELECT subject || ' → ' || to_address FROM comm.message WHERE dealership_id = '$D' AND channel = 'email' AND purpose = 'manual'")" "Message from ZZ Inbox Motors → cass@e60.example"
post "{\"who\":{\"customerId\":\"$LEE\"},\"channel\":\"sms\",\"body\":\"Hi\"}" /api/inbox/send; check "no number for Lee" "$(code)" "[409]"
post "{\"who\":{\"customerId\":\"$CU\"},\"channel\":\"sms\",\"body\":\"\"}" /api/inbox/send; check "empty reply refused" "$(code)" "[400]"
get "/api/inbox/thread?number=%2B15125550382"; check "the reply is in the conversation, by staff" "$(grep -o '"body":"Yes it is[^"]*","media_urls":null,"status":"queued"' <<<"$R" | wc -l | tr -d ' '),$(grep -o '"sent_by_name":"Olive Owner"' <<<"$R")" '1,"sent_by_name":"Olive Owner"'

# staff save the stranger's number on a lead: the conversation becomes theirs
q "INSERT INTO master.customer_contact_point (customer_id, channel, value, is_primary) VALUES ('$LEE', 'mobile', '$STRANGER', true)" >/dev/null
get /api/inbox; check "the stranger is now Lee (Cass's email is newer)" "$(who)" "Cass Customer,Lee Quiet"
check "...and Lee's unread carries over" "$(grep -o '"unread":[0-9]*' <<<"$R" | paste -sd, -)" '"unread":0,"unread":1'
get "/api/inbox/thread?customerId=$LEE"; check "Lee's conversation has the old texts" "$(grep -c 'Is the Civic still for sale' <<<"$R")" "1"

echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
