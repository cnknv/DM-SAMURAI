#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of Admin → Integrations on a throwaway "ZZ Test" org. Cleans up after itself.
# Never calls Twilio or SendGrid: only the SMTP check runs, against a closed local port.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2f01; D=00000000-0000-0000-0000-0000000e2fd1
OWN=00000000-0000-0000-0000-0000000e2f0a; SAL=00000000-0000-0000-0000-0000000e2f0b
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
# test passwords are random on every run: these throwaway accounts are deleted at the end
PW_OWNER=$(tok); PW_SALES=$(tok);
login() { printf '{"email":"%s","password":"%s"}' "$1" "$2"; }
T1=$(tok); T2=$(tok); CJ=$(mktemp); CJ2=$(mktemp)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2f.example';
-- on a dev machine every browser shares one address with these tests: don't leave the sign-in limiter full
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%' OR key LIKE '%/two-factor/%';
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
  ('$OWN', '$ORG', 'owner@e2f.example', 'Olive', 'Owner'), ('$SAL', '$ORG', 'sam@e2f.example', 'Sam', 'Sales');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$SAL', '$D', id FROM platform.role WHERE code = 'sales';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$SAL', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour');
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T1 $PW_OWNER)" $B/api/password-link/use
curl -sk -o /dev/null -X POST -H "$J" -d "$(pw $T2 $PW_SALES)" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "$(login owner@e2f.example $PW_OWNER)" $B/api/auth/sign-in/email
curl -sk -o /dev/null -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "$(login sam@e2f.example $PW_SALES)" $B/api/auth/sign-in/email
$PSQL -c "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e2f.example'" >/dev/null
H="x-dealership-id: $D"
post() { c -b "$1" -H "$H" -X POST -H "$J" -d "$2" "$B$3" >/dev/null; }
get() { c -b "$1" -H "$H" "$B$2" >/dev/null; }

SID="AC$(openssl rand -hex 16)"; TOKEN=$(openssl rand -hex 16); MG="MG$(openssl rand -hex 16)"
get $CJ2 /api/admin/integrations; echo "1 sales opens integrations:   $R"
get $CJ /api/admin/integrations; echo "2 owner, nothing set up:      $(grep -o '"smtp":null\|"sendgrid":null\|"twilio":null\|"enabled":false' <<<"$R" | tr '\n' ' ')"
post $CJ '{"enabled":true,"twilio":{"accountSid":"AC123","messagingServiceSid":""}}' /api/admin/integrations/sms; echo "3 bad account SID:            $(cut -c1-140 <<<"$R")"
post $CJ "{\"enabled\":true,\"twilio\":{\"accountSid\":\"$SID\",\"messagingServiceSid\":\"\"}}" /api/admin/integrations/sms; echo "4 no auth token:              $R"
post $CJ "{\"enabled\":true,\"twilio\":{\"accountSid\":\"$SID\",\"authToken\":\"$TOKEN\",\"messagingServiceSid\":\"$MG\"}}" /api/admin/integrations/sms; echo "5 save Twilio:                $R"
get $CJ /api/admin/integrations; echo "6 token never returned:       hint=$(grep -o '"tokenHint":"[^"]*"' <<<"$R") token-in-response=$(grep -c "$TOKEN" <<<"$R") status=$(grep -o '"twilio":{[^}]*"status":"[^"]*"' <<<"$R" | grep -o '"status":"[^"]*"')"
echo "7 db: secret encrypted:       plaintext-in-db=$($PSQL -c "SELECT count(*) FROM platform.integration_credential WHERE dealership_id = '$D' AND (position('$TOKEN' in encode(secret_encrypted, 'escape')) > 0 OR config::text LIKE '%$TOKEN%')") key=$($PSQL -c "SELECT secret_key_id FROM platform.integration_credential WHERE dealership_id = '$D' AND provider = 'twilio'")"
post $CJ "{\"enabled\":true,\"twilio\":{\"accountSid\":\"$SID\",\"messagingServiceSid\":\"$MG\"}}" /api/admin/integrations/sms; echo "8 save again, token kept:     $R $($PSQL -c "SELECT count(*) FROM platform.integration_credential WHERE dealership_id = '$D' AND secret_encrypted IS NOT NULL")"
post $CJ '{"label":"Main line","phone":"555-01","a2pBrandStatus":"pending","a2pCampaignStatus":"not_started"}' /api/admin/integrations/sms/senders; echo "9 bad number:                 $(cut -c1-110 <<<"$R")"
post $CJ '{"label":"Main line","phone":"(512) 555-0100","a2pBrandStatus":"approved","a2pCampaignStatus":"pending","a2pUseCase":"Mixed"}' /api/admin/integrations/sms/senders; S1=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"); echo "10 add number:                $R"
post $CJ '{"label":"Service","phone":"512-555-0101","a2pBrandStatus":"approved","a2pCampaignStatus":"approved"}' /api/admin/integrations/sms/senders; S2=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R")
echo "11 db: numbers, default:      $($PSQL -c "SELECT string_agg(label||' '||phone_e164||' '||a2p_campaign_status, '; ' ORDER BY created_at) FROM comm.sender_identity WHERE dealership_id = '$D' AND channel = 'sms'") default=$($PSQL -c "SELECT s.label FROM comm.settings c JOIN comm.sender_identity s ON s.id = c.default_sms_sender_id WHERE c.dealership_id = '$D'")"
post $CJ '{"label":"Main line","phone":"(512) 555-0100","a2pBrandStatus":"approved","a2pCampaignStatus":"approved","isActive":false}' /api/admin/integrations/sms/senders/$S1; echo "12 retire default number:     $R default=$($PSQL -c "SELECT s.label FROM comm.settings c JOIN comm.sender_identity s ON s.id = c.default_sms_sender_id WHERE c.dealership_id = '$D'")"
post $CJ2 '{}' /api/admin/integrations/twilio/remove; echo "13 sales removes Twilio:      $R"
post $CJ '{"enabled":true,"provider":"sendgrid","fromName":"ZZ Motors","fromEmail":"sales@zz.example","sendgrid":{"apiKey":"not-a-key"}}' /api/admin/integrations/email; echo "14 bad SendGrid key:          $(cut -c1-130 <<<"$R")"
post $CJ '{"enabled":true,"provider":"sendgrid","fromName":"ZZ Motors","fromEmail":"sales@zz.example"}' /api/admin/integrations/email; echo "15 SendGrid without key:      $(cut -c1-130 <<<"$R")"
SMTPPW=$(tok)
post $CJ "{\"enabled\":true,\"provider\":\"smtp\",\"fromName\":\"ZZ Motors\",\"fromEmail\":\"Sales@ZZ.example\",\"replyTo\":\"\",\"smtp\":{\"host\":\"127.0.0.1\",\"port\":1,\"security\":\"starttls\",\"user\":\"mailer\",\"password\":\"$SMTPPW\"}}" /api/admin/integrations/email; echo "16 save SMTP:                 $R"
post $CJ '{}' /api/admin/integrations/smtp/test; echo "17 test SMTP (closed port):   $R"
get $CJ /api/admin/integrations; echo "18 SMTP status after test:    $(grep -o '"smtp":{[^}]*}' <<<"$R" | grep -o '"passwordHint":"[^"]*"\|"status":"[^"]*"' | tr '\n' ' ') from=$(grep -o '"email":"[^"]*"' <<<"$R" | head -1) pw-in-response=$(grep -c "$SMTPPW" <<<"$R")"
post $CJ '{}' /api/admin/integrations/quickbooks/test; echo "19 unknown provider:          $R"
post $CJ '{}' /api/admin/integrations/twilio/remove; echo "20 owner removes Twilio:      $R texting-on=$($PSQL -c "SELECT sms_enabled FROM comm.settings WHERE dealership_id = '$D'")"
echo "21 db: audit, no secrets:     $($PSQL -c "SELECT string_agg(action||' '||(changed_fields->>'provider'), ', ' ORDER BY occurred_at) FROM platform.audit_log WHERE dealership_id = '$D' AND table_name = 'integration_credential'") secrets-in-audit=$($PSQL -c "SELECT count(*) FROM platform.audit_log WHERE dealership_id = '$D' AND (changed_fields::text LIKE '%$TOKEN%' OR changed_fields::text LIKE '%$SMTPPW%')")"
