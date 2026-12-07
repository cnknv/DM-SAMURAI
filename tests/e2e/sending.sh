#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of sending: comm.send() → the worker → an SMTP server. Never contacts Twilio, SendGrid or any
# real mail server: a tiny fake SMTP server runs inside the worker container and keeps what it receives.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e3001; D=00000000-0000-0000-0000-0000000e30d1
OWN=00000000-0000-0000-0000-0000000e300a; SAL=00000000-0000-0000-0000-0000000e300b
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
# test passwords are random on every run: these throwaway accounts are deleted at the end
PW_OWNER=$(tok); PW_SALES=$(tok);
login() { printf '{"email":"%s","password":"%s"}' "$1" "$2"; }
T1=$(tok); T2=$(tok); CJ=$(mktemp); CJ2=$(mktemp)
SINK_LOG=/tmp/e2e-smtp-sink.txt
# the fake SMTP server: accepts everything on 127.0.0.1:2525 (inside the worker container), appends each mail to $SINK_LOG
SINK=$(cat <<'JS'
const fs = require('fs');
require('net').createServer((s) => {
  let data = false, buf = '';
  s.write('220 sink\r\n');
  s.on('data', (d) => {
    buf += d;
    if (data) {
      const end = buf.indexOf('\r\n.\r\n');
      if (end < 0) return;
      fs.appendFileSync(process.argv[1], buf.slice(0, end) + '\n=====\n');
      buf = buf.slice(end + 5); data = false; s.write('250 OK queued\r\n');
    }
    let i;
    while (!data && (i = buf.indexOf('\r\n')) >= 0) {
      const line = buf.slice(0, i); buf = buf.slice(i + 2);
      const cmd = line.slice(0, 4).toUpperCase();
      if (cmd === 'EHLO') s.write('250-sink\r\n250 8BITMIME\r\n');
      else if (cmd === 'DATA') { data = true; s.write('354 go\r\n'); }
      else if (cmd === 'QUIT') { s.end('221 bye\r\n'); }
      else s.write('250 OK\r\n');
    }
  });
}).listen(2525, '127.0.0.1');
JS
)
# no pkill in the slim image: find the fake server by its command line (but not this shell, whose line matches too)
sink_stop() { docker compose exec -T worker sh -c "for p in /proc/[0-9]*; do tr '\\0' ' ' < \$p/cmdline 2>/dev/null | grep -q '$SINK_LOG' && [ \${p#/proc/} != \$\$ ] && kill \${p#/proc/}; done; true"; }
sink_start() { sink_stop; docker compose exec -T worker rm -f $SINK_LOG; docker compose exec -d worker node -e "$SINK" "$SINK_LOG"; sleep 1; }
# what the server received, with quoted-printable soft line breaks undone (long lines are wrapped in transit)
sink_mail() { docker compose exec -T worker sh -c "cat $SINK_LOG 2>/dev/null" | perl -0pe 's/=\r?\n//g'; }

cleanup() {
  sink_stop
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e30.example';
-- on a dev machine every browser shares one address with these tests: don't leave the sign-in limiter full
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%' OR key LIKE '%/two-factor/%';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM comm.suppression WHERE dealership_id = '$D';
UPDATE comm.settings SET default_sms_sender_id = NULL, default_email_sender_id = NULL WHERE dealership_id = '$D';
DELETE FROM comm.sender_identity WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM platform.integration_credential WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE id = '$D';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -f "$CJ" "$CJ2"
}
cleanup
trap cleanup EXIT
pw() { printf '{"token":"%s","password":"%s"}' "$1" "$2"; }
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); printf '%s' "$R"; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Test');
INSERT INTO platform.dealership (id, organization_id, name, timezone) VALUES ('$D', '$ORG', 'ZZ Test Motors', 'America/Chicago');
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@e30.example', 'Olive', 'Owner'), ('$SAL', '$ORG', 'sam@e30.example', 'Sam', 'Sales');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$SAL', '$D', id FROM platform.role WHERE code = 'sales';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$SAL', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T1 $PW_OWNER)" $B/api/password-link/use
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T2 $PW_SALES)" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "$(login owner@e30.example $PW_OWNER)" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "$(login sam@e30.example $PW_SALES)" $B/api/auth/sign-in/email
$PSQL -c "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e30.example'" >/dev/null
H="x-dealership-id: $D"
post() { c -b "$1" -H "$H" -X POST -H "$J" -d "$2" "$B$3" >/dev/null; }
id_of() { sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$1"; }
# waits (up to 30 s) for the worker to finish with a message; prints status, attempts and error
wait_msg() {
  for _ in $(seq 1 30); do
    S=$($PSQL -c "SELECT status||' attempts='||attempts||coalesce(' error='||error_message, '') FROM comm.message WHERE id = '$1'")
    case "$S" in queued*error=*|sent*|failed*|blocked*) break;; esac; sleep 1
  done; printf '%s' "$S"
}

post $CJ2 '{"to":"x@e30.example"}' /api/admin/integrations/email/send-test; echo "1 sales sends a test:          $R"
post $CJ '{"to":"not an address"}' /api/admin/integrations/email/send-test; echo "2 bad address:                 $(cut -c1-110 <<<"$R")"
post $CJ '{"to":"owner@e30.example"}' /api/admin/integrations/email/send-test; echo "3 email not set up yet:        $R"
post $CJ '{"to":"512-555-0100"}' /api/admin/integrations/sms/send-test; echo "4 texting not set up yet:      $R"

sink_start
post $CJ '{"enabled":true,"provider":"smtp","fromName":"ZZ Motors","fromEmail":"sales@zz.example","replyTo":"desk@zz.example","smtp":{"host":"127.0.0.1","port":2525,"security":"none","user":""}}' /api/admin/integrations/email
echo "5 save SMTP (fake server):     $R"
post $CJ '{"to":"Owner@E30.example"}' /api/admin/integrations/email/send-test; M1=$(id_of "$R"); echo "6 send a test email:           $R"
echo "7 outbox event in same tx:     $($PSQL -c "SELECT event_type FROM platform.outbox_event WHERE aggregate_id = '$M1'")"
echo "8 worker sends it:             $(wait_msg $M1)"
MAIL=$(sink_mail)
echo "9 the mail server got it:      to=$(grep -ci '^To: owner@e30.example' <<<"$MAIL") from=$(grep -c '^From: ZZ Motors <sales@zz.example>' <<<"$MAIL") reply-to=$(grep -c '^Reply-To: desk@zz.example' <<<"$MAIL") subject=$(grep -c '^Subject: DM Samurai test email' <<<"$MAIL") body=$(grep -c 'If you got this, email works' <<<"$MAIL")"
c -b $CJ -H "$H" $B/api/admin/integrations/messages/$M1 >/dev/null; echo "10 status for the screen:      $(cut -c1-60 <<<"$R")"

post $CJ '{"email":"newbie@e30.example","firstName":"Nia","lastName":"New","roles":["sales"]}' /api/admin/users
LINK=$(sed 's/.*"link":"\([^"]*\)".*/\1/' <<<"$R"); TOKEN=${LINK#*#}
echo "11 invite a user:              emailed=$(grep -o '"emailed":[a-z]*' <<<"$R" | cut -d: -f2)"
M2=$($PSQL -c "SELECT id FROM comm.message WHERE dealership_id = '$D' AND purpose = 'staff_invite'")
echo "12 invite email sent:          $(wait_msg $M2)"
MAIL=$(sink_mail)
echo "13 email has the full link:    $(grep -c "$PUBLIC_URL/set-password#$TOKEN" <<<"$MAIL") greeting=$(grep -c 'Hi Nia,' <<<"$MAIL") inviter=$(grep -c 'Olive Owner invited you to ZZ Test Motors' <<<"$MAIL")"
echo "14 db keeps no link after:     token-in-db=$($PSQL -c "SELECT count(*) FROM comm.message WHERE dealership_id = '$D' AND body LIKE '%$TOKEN%'") $($PSQL -c "SELECT body LIKE '%(link removed after sending)%' FROM comm.message WHERE id = '$M2'")"

$PSQL -c "INSERT INTO comm.suppression (dealership_id, channel, address, reason) VALUES ('$D', 'email', 'blocked@e30.example', 'bounce')" >/dev/null
post $CJ '{"to":"blocked@e30.example"}' /api/admin/integrations/email/send-test; echo "15 bounced address:            $R"

sink_stop
post $CJ '{"to":"owner@e30.example"}' /api/admin/integrations/email/send-test; M3=$(id_of "$R")
echo "16 mail server down: retry:    $(wait_msg $M3 | cut -c1-80) next-try-in-future=$($PSQL -c "SELECT scheduled_for > now() FROM comm.message WHERE id = '$M3'")"

post $CJ '{"email":"blocked@e30.example","firstName":"Bo","lastName":"Bounce","roles":["sales"]}' /api/admin/users
echo "17 invite, address bounced:    $(grep -o '"emailed":[a-z]*\|"error":"[^"]*"' <<<"$R" | head -1)"
