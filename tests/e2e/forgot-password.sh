#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of "forgot password" on a throwaway "ZZ Test" org: a known email gets a reset link queued through
# comm.send(); an unknown email gets the same answer and nothing; a second request within 2 minutes makes no new link.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2f01; D=00000000-0000-0000-0000-0000000e2f0d; U=00000000-0000-0000-0000-0000000e2f0a
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW=$(tok); T=$(tok)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2e-forgot.example';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id = '$U';
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE organization_id = '$ORG';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
}
trap cleanup EXIT
q() { $PSQL -c "$1"; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails+1)); fi; }
ask() { curl -sk -X POST -H "$J" -d "{\"email\":\"$1\"}" -w ' [%{http_code}]' $B/api/password-reset; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Test');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state) VALUES ('$D', '$ORG', 'ZZ Forgot Motors', 'America/Chicago', 'TX');
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES ('$U', '$ORG', 'fay@e2e-forgot.example', 'Fay', 'Forgot');
INSERT INTO platform.user_role SELECT '$U', '$D', id FROM platform.role WHERE code = 'sales';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES ('$U', 'invite', sha256(convert_to('$T', 'UTF8')), now() + interval '1 hour');
SQL

check "invited user without a login: same answer" "$(ask fay@e2e-forgot.example)" '{"ok":true} [200]'
sleep 1
check "  ...and no reset link (the invite still works)" "$(q "SELECT count(*) FROM platform.password_link WHERE user_id = '$U' AND purpose = 'reset'")" "0"
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T\",\"password\":\"$PW\"}" $B/api/password-link/use

check "unknown email: same answer" "$(ask nobody@e2e-forgot.example)" '{"ok":true} [200]'
check "bad email refused" "$(ask not-an-email | grep -o '\[[0-9]*\]')" "[400]"
check "known email (any case)" "$(ask FAY@e2e-forgot.example)" '{"ok":true} [200]'
sleep 1
check "reset link made, 1 hour" "$(q "SELECT count(*) || ' ' || (expires_at - created_at)::text FROM platform.password_link WHERE user_id = '$U' AND purpose = 'reset' AND used_at IS NULL GROUP BY expires_at, created_at")" "1 01:00:00"
check "email queued from the user's rooftop" "$(q "SELECT count(*) || ' ' || min(to_address) FROM comm.message WHERE dealership_id = '$D' AND purpose = 'password_reset'")" "1 fay@e2e-forgot.example"
ask fay@e2e-forgot.example >/dev/null; sleep 1
check "second request within 2 minutes: no new link" "$(q "SELECT count(*) FROM platform.password_link WHERE user_id = '$U' AND purpose = 'reset'")" "1"
q "UPDATE platform.password_link SET created_at = now() - interval '3 minutes' WHERE user_id = '$U' AND purpose = 'reset'" >/dev/null
ask fay@e2e-forgot.example >/dev/null; sleep 1
check "later request: new link, the old one stops working" "$(q "SELECT count(*) FILTER (WHERE used_at IS NULL) || ' of ' || count(*) FROM platform.password_link WHERE user_id = '$U' AND purpose = 'reset'")" "1 of 2"
q "UPDATE platform.app_user SET is_active = false WHERE id = '$U'" >/dev/null
q "UPDATE platform.password_link SET created_at = now() - interval '3 minutes' WHERE user_id = '$U'" >/dev/null
ask fay@e2e-forgot.example >/dev/null; sleep 1
check "deactivated user: no link" "$(q "SELECT count(*) FROM platform.password_link WHERE user_id = '$U' AND purpose = 'reset'")" "2"
echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
