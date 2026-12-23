#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of email replies into the inbox (SendGrid Inbound Parse). Restarts the app with a test reply domain and verification
# key, posts emails signed here the way SendGrid signs them, then restarts the app with the normal settings. Never contacts SendGrid.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e7001; D=00000000-0000-0000-0000-0000000e70d1; OWN=00000000-0000-0000-0000-0000000e700a
CU=00000000-0000-0000-0000-0000000e70c1; SND=00000000-0000-0000-0000-0000000e70f1
M1=00000000-0000-0000-0000-0000000e7101; M2=00000000-0000-0000-0000-0000000e7102
DOMAIN=reply.e2e.example
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW=$(tok); T1=$(tok); CJ=$(mktemp); KEY=$(mktemp); KEY2=$(mktemp); BODY=$(mktemp)

cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e70.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
DELETE FROM comm.message_event WHERE message_id IN (SELECT id FROM comm.message WHERE dealership_id = '$D') OR provider_event_id LIKE '%e70-%';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM comm.conversation WHERE dealership_id = '$D';
UPDATE comm.settings SET default_email_sender_id = NULL WHERE dealership_id = '$D';
DELETE FROM comm.sender_identity WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id = '$OWN';
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE organization_id = '$ORG';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -f "$CJ" "$KEY" "$KEY2" "$BODY"
}
healthy() { for _ in $(seq 60); do curl -sk -o /dev/null -w '%{http_code}' $B/healthz | grep -q 200 && return; sleep 1; done; echo "app didn't come back"; }
restore() { cleanup; unset INBOUND_EMAIL_DOMAIN SENDGRID_INBOUND_PUBLIC_KEY SENDGRID_INBOUND_SECRET; docker compose up -d app >/dev/null 2>&1; healthy; }
cleanup
trap restore EXIT
openssl ecparam -name prime256v1 -genkey -noout -out "$KEY" 2>/dev/null
openssl ecparam -name prime256v1 -genkey -noout -out "$KEY2" 2>/dev/null
SECRET=$(openssl rand -hex 32)
INBOUND_EMAIL_DOMAIN=$DOMAIN SENDGRID_INBOUND_SECRET=$SECRET SENDGRID_INBOUND_PUBLIC_KEY=$(openssl ec -in "$KEY" -pubout -outform DER 2>/dev/null | base64 | tr -d '\n') \
  docker compose up -d app >/dev/null 2>&1
healthy

c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }
q() { $PSQL -c "$1"; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails+1)); fi; }
# an email as SendGrid posts it (multipart form), signed with a key file: ECDSA P-256 / SHA-256 over the timestamp + the raw body
#   mail <key file> name=value ...      (values may span lines)
mail() {
  local key=$1 kv ts sig; shift
  : > "$BODY"
  for kv in "$@"; do printf -- '--XyZ\r\nContent-Disposition: form-data; name="%s"\r\n\r\n%s\r\n' "${kv%%=*}" "${kv#*=}" >> "$BODY"; done
  printf -- '--XyZ--\r\n' >> "$BODY"
  ts=$(date +%s)
  sig=$( { printf '%s' "$ts"; cat "$BODY"; } | openssl dgst -sha256 -sign "$key" | base64 | tr -d '\n')
  c -X POST -H 'content-type: multipart/form-data; boundary=XyZ' -H "x-twilio-email-event-webhook-signature: $sig" \
    -H "x-twilio-email-event-webhook-timestamp: $ts" --data-binary @"$BODY" "$B/webhooks/sendgrid/inbound${SUFFIX:-}"
}

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Mail');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, phone, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Mail Motors', 'America/Chicago', 'TX', '+15125550400', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES ('$OWN', '$ORG', 'sam@e70.example', 'Sam', 'Sales');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'sales';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour');
INSERT INTO master.customer (id, dealership_id, customer_number, first_name, last_name) VALUES ('$CU', '$D', 'E7-1', 'Cass', 'Customer');
INSERT INTO master.customer_contact_point (customer_id, channel, value, is_primary) VALUES ('$CU', 'email', 'cass@e70.example', true);
INSERT INTO comm.sender_identity (id, dealership_id, channel, label, email_address) VALUES ('$SND', '$D', 'email', 'Office', 'office@e70.example');
-- an email we sent Cass (with her as the customer), and a password reset (no customer) someone replies to
INSERT INTO comm.message (id, dealership_id, channel, direction, provider, customer_id, sender_identity_id, from_address, to_address, category, purpose, subject, body, status, sent_at) VALUES
  ('$M1', '$D', 'email', 'outbound', 'smtp', '$CU', '$SND', 'office@e70.example', 'cass@e70.example', 'transactional', 'appointment_confirmation', 'Your visit', 'See you at 3', 'sent', now() - interval '1 hour'),
  ('$M2', '$D', 'email', 'outbound', 'sendgrid', NULL, '$SND', 'office@e70.example', 'stranger@e70.example', 'account', 'manual', 'Test', 'Test', 'sent', now() - interval '1 hour');
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T1\",\"password\":\"$PW\"}" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"sam@e70.example\",\"password\":\"$PW\"}" $B/api/auth/sign-in/email

TO="ZZ Mail Motors <m-$M1@$DOMAIN>"
REPLY=$'Sounds good, see you at 3!\r\n\r\nOn Mon, Dec 21, 2026 at 3:00 PM ZZ Mail Motors <m-x@reply.e2e.example> wrote:\r\n> See you at 3'
last() { q "SELECT coalesce(customer_id::text, '-') || '|' || from_address || '|' || coalesce(subject, '') || '|' || body FROM comm.message WHERE dealership_id = '$D' AND direction = 'inbound' ORDER BY queued_at DESC LIMIT 1"; }
inbound() { q "SELECT coalesce(customer_id::text, '-') || '|' || from_address || '|' || coalesce(subject, '') || '|' || body FROM comm.message WHERE dealership_id = '$D' AND direction = 'inbound' ORDER BY queued_at"; }

mail "$KEY2" "to=$TO" 'from=Cass <cass@e70.example>' 'subject=Re: Your visit' "text=$REPLY" 'headers=Message-ID: <e70-1@mail.example>'
check "an email signed with another key is refused" "$(code)" "[403]"
check "...and stored nowhere but the event log" "$(inbound)" ""
mail "$KEY" "to=$TO" 'from=Cass <cass@e70.example>' 'subject=Re: Your visit' "text=$REPLY" 'headers=Message-ID: <e70-1@mail.example>' \
  "envelope={\"to\":[\"m-$M1@$DOMAIN\"],\"from\":\"cass@e70.example\"}"
check "Cass's reply (to an email sent by plain SMTP) accepted" "$(code)" "[200]"
check "...in her conversation, without the quoted email" "$(inbound)" "$CU|cass@e70.example|Re: Your visit|Sounds good, see you at 3!"
mail "$KEY" "to=$TO" 'from=Cass <cass@e70.example>' 'subject=Re: Your visit' "text=$REPLY" 'headers=Message-ID: <e70-1@mail.example>'
check "SendGrid retrying the same email keeps it once" "$(q "SELECT count(*) FROM comm.message WHERE dealership_id = '$D' AND direction = 'inbound'")" "1"
check "one unread" "$(q "SELECT channel || ':' || unread_count || ':' || customer_address FROM comm.conversation WHERE dealership_id = '$D'")" "email:1:cass@e70.example"

c -b $CJ -H "x-dealership-id: $D" $B/api/inbox
check "the inbox shows it unread" "$(grep -o '"display_name":"Cass Customer"[^}]*"unread":1' <<<"$R" | wc -l | tr -d ' ')" "1"
c -b $CJ -H "x-dealership-id: $D" "$B/api/inbox/thread?customerId=$CU"
check "...after the email it answers" "$(grep -o '"body":"[^"]*"' <<<"$R" | paste -sd, -)" '"body":"See you at 3","body":"Sounds good, see you at 3!"'

# an HTML-only reply from another address of hers, with two attachments
mail "$KEY" "to=$TO" 'from=cass.work@e70.example' 'subject=Re: Your visit' 'html=<p>Here are the papers&nbsp;&amp; my license</p><blockquote>old</blockquote>' \
  'headers=Message-ID: <e70-2@mail.example>' 'attachments=2' 'attachment-info={"attachment1":{"filename":"papers.pdf"},"attachment2":{"filename":"license.jpg"}}'
check "an HTML reply with attachments" "$(last)" "$CU|cass.work@e70.example|Re: Your visit|Here are the papers & my license

(2 attachments not shown here: papers.pdf, license.jpg)"
check "two unread now" "$(q "SELECT sum(unread_count) FROM comm.conversation WHERE dealership_id = '$D'")" "2"

# replies that can't be placed: stored as events only
mail "$KEY" "to=someone@$DOMAIN" 'from=x@e70.example' 'text=hello' 'headers=Message-ID: <e70-3@mail.example>'
check "an address that isn't ours: accepted, nothing kept" "$(code)|$(q "SELECT count(*) FROM comm.message WHERE dealership_id = '$D' AND direction = 'inbound'")" "[200]|2"
mail "$KEY" "to=m-00000000-0000-0000-0000-00000000dead@$DOMAIN" 'from=x@e70.example' 'text=hello' 'headers=Message-ID: <e70-4@mail.example>'
check "an unknown message: accepted, nothing kept" "$(code)|$(q "SELECT count(*) FROM comm.message WHERE dealership_id = '$D' AND direction = 'inbound'")" "[200]|2"
mail "$KEY" "to=m-$M2@$DOMAIN" 'from=Stranger <stranger@e70.example>' 'text=Who is this?' 'headers=Message-ID: <e70-5@mail.example>'
check "a reply from someone not saved is kept (no customer)" "$(last)" "-|stranger@e70.example||Who is this?"
# plans that can't sign: the secret in the URL instead (an unsigned email, as SendGrid then sends it)
SUFFIX=/$SECRET mail "$KEY2" "to=$TO" 'from=cass@e70.example' 'text=Via the secret URL' 'headers=Message-ID: <e70-6@mail.example>'
check "the secret URL is accepted" "$(code)|$(last | cut -d'|' -f4)" "[200]|Via the secret URL"
SUFFIX=/$(openssl rand -hex 32) mail "$KEY2" "to=$TO" 'from=cass@e70.example' 'text=Forged' 'headers=Message-ID: <e70-7@mail.example>'
check "a wrong secret is refused" "$(code)" "[403]"
SUFFIX=/short mail "$KEY2" "to=$TO" 'from=cass@e70.example' 'text=Forged' 'headers=Message-ID: <e70-8@mail.example>'
check "a short secret is refused" "$(code)" "[403]"
check "the secret never reaches the logs" "$(docker compose logs app --since 5m 2>&1 | grep -c "$SECRET")" "0"
c -X POST -H 'content-type: multipart/form-data; boundary=XyZ' --data-binary 'not a form' $B/webhooks/sendgrid/inbound
check "garbage refused" "$(code)" "[400]"

echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
