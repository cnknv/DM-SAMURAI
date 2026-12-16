#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of user management against a throwaway "ZZ Test" org. Cleans up after itself.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e2e01; D=00000000-0000-0000-0000-0000000e2ed1; OWN=00000000-0000-0000-0000-0000000e2e0a
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
# test passwords are random on every run: these throwaway accounts are deleted at the end
PW_OWNER=$(tok); PW_SAM=$(tok); PW_SAM2=$(tok); PW_ADA=$(tok);
login() { printf '{"email":"%s","password":"%s"}' "$1" "$2"; }
T1=$(tok); CJ=$(mktemp); CJ2=$(mktemp); CJ3=$(mktemp)
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e2e.example';
-- on a dev machine every browser shares one address with these tests: don't leave the sign-in limiter full
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%' OR key LIKE '%/two-factor/%';
DELETE FROM platform.audit_log WHERE dealership_id = '$D';
-- invites go through comm.send(): their (blocked) emails and the rooftop's messaging settings
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE id = '$D';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -f "$CJ" "$CJ2" "$CJ3"
}
trap cleanup EXIT
pw() { printf '{"token":"%s","password":"%s"}' "$1" "$2"; }
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); printf '%s' "$R"; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Test');
INSERT INTO platform.dealership (id, organization_id, name) VALUES ('$D', '$ORG', 'ZZ Test Motors');
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES ('$OWN', '$ORG', 'owner@e2e.example', 'Olive', 'Owner');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour');
SQL

echo "1 lookup invite:            $(c -X POST -H "$J" -d "$(printf '{"token":"%s"}' "$T1")" $B/api/password-link)"
echo "2 short password:           $(c -X POST -H "$J" -d "$(pw $T1 short)" $B/api/password-link/use)"
echo "3 accept invite:            $(c -X POST -H "$J" -d "$(pw $T1 $PW_OWNER)" $B/api/password-link/use)"
echo "4 reuse invite:             $(c -X POST -H "$J" -d "$(pw $T1 $PW_OWNER)" $B/api/password-link/use)"
echo "5 sign in:                  $(c -c $CJ -X POST -H "$J" -H "origin: $B" -d "$(login owner@e2e.example $PW_OWNER)" $B/api/auth/sign-in/email)"
H="x-dealership-id: $D"
echo "6 users w/o 2FA:            $(c -b $CJ -H "$H" $B/api/admin/users)"
$PSQL -c "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e2e.example'" >/dev/null
echo "7 users list:               $(c -b $CJ -H "$H" $B/api/admin/users | cut -c1-400)"
echo "8 invite bad role:          $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"email":"sam@e2e.example","firstName":"Sam","lastName":"Sales","roles":["wizard"]}' $B/api/admin/users)"
c -b $CJ -H "$H" -X POST -H "$J" -d '{"email":"Sam@E2E.example","firstName":"Sam","lastName":"Sales","roles":["sales"]}' $B/api/admin/users >/dev/null; echo "9 invite sales:             $R"
SAM=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"); T2=$(sed 's/.*#\([A-Za-z0-9_-]*\)".*/\1/' <<<"$R")
echo "10 duplicate email:         $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"email":"sam@e2e.example","firstName":"S","lastName":"S","roles":[]}' $B/api/admin/users)"
echo "11 sam accepts:             $(c -X POST -H "$J" -d "$(pw $T2 $PW_SAM)" $B/api/password-link/use)"
echo "12 sam signs in:            $(c -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "$(login sam@e2e.example $PW_SAM)" $B/api/auth/sign-in/email)"
echo "13 sam opens dealership:    $(c -b $CJ2 -H "$H" $B/api/dealership)"
echo "14 sam lists users:         $(c -b $CJ2 -H "$H" $B/api/admin/users)"
echo "15 owner removes own owner: $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"firstName":"Olive","lastName":"Owner","roles":["manager"],"isActive":true}' $B/api/admin/users/$OWN)"
echo "16 owner deactivates self:  $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"firstName":"Olive","lastName":"Owner","roles":["owner"],"isActive":false}' $B/api/admin/users/$OWN)"
c -b $CJ -H "$H" -X POST -H "$J" -d '{}' $B/api/admin/users/$SAM/link >/dev/null; echo "17 reset link for sam:      $R"
T3=$(sed 's/.*#\([A-Za-z0-9_-]*\)".*/\1/' <<<"$R")
echo "18 sam resets password:     $(c -X POST -H "$J" -d "$(pw $T3 $PW_SAM2)" $B/api/password-link/use)"
echo "19 sam old session:         $(c -b $CJ2 $B/api/me)"
echo "20 sam old password:        $(c -X POST -H "$J" -H "origin: $B" -d "$(login sam@e2e.example $PW_SAM)" $B/api/auth/sign-in/email)"
echo "21 sam new password:        $(c -c $CJ2 -X POST -H "$J" -H "origin: $B" -d "$(login sam@e2e.example $PW_SAM2)" $B/api/auth/sign-in/email)"
echo "22 owner deactivates sam:   $(c -b $CJ -H "$H" -X POST -H "$J" -d '{"firstName":"Samuel","lastName":"Sales","roles":["sales"],"isActive":false}' $B/api/admin/users/$SAM)"
echo "23 sam session after:       $(c -b $CJ2 $B/api/me)"
echo "24 link for inactive sam:   $(c -b $CJ -H "$H" -X POST -H "$J" -d '{}' $B/api/admin/users/$SAM/link)"
echo "25 bad token lookup:        $(c -X POST -H "$J" -d '{"token":"nope"}' $B/api/password-link)"
echo "26 db: auth names / audit:  $($PSQL -c "SELECT string_agg(name, ', ' ORDER BY name) FROM auth.\"user\" WHERE email LIKE '%@e2e.example'") / $($PSQL -c "SELECT count(*) FROM platform.audit_log WHERE dealership_id = '$D'") rows"
echo "27 db: token stored hashed: $($PSQL -c "SELECT count(*) FROM platform.password_link WHERE encode(token_hash,'escape') LIKE '%$T3%'") plain copies"

# ---- dealer admin: manages the rooftop and its staff, but not integrations, rooftops or owners ----
c -b $CJ -H "$H" -X POST -H "$J" -d '{"email":"ada@e2e.example","firstName":"Ada","lastName":"Admin","roles":["admin"]}' $B/api/admin/users >/dev/null; echo "28 owner invites admin:     $R"
ADA=$(sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"); T4=$(sed 's/.*#\([A-Za-z0-9_-]*\)".*/\1/' <<<"$R")
c -X POST -H "$J" -d "$(pw $T4 $PW_ADA)" $B/api/password-link/use >/dev/null
c -c $CJ3 -X POST -H "$J" -H "origin: $B" -d "$(login ada@e2e.example $PW_ADA)" $B/api/auth/sign-in/email >/dev/null
$PSQL -c "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'ada@e2e.example'" >/dev/null
code() { curl -sk -o /dev/null -w '%{http_code}' -b $CJ3 -H "$H" "$@"; }
echo "29 admin lists users:       $(code $B/api/admin/users) (want 200)"
echo "30 admin rooftop settings:  $(code $B/api/admin/rooftop) (want 200)"
echo "31 admin paperwork:         $(code $B/api/admin/rooftop/paperwork) (want 200)"
echo "32 admin loans (manager):   $(code $B/api/loans) (want 200)"
echo "33 admin integrations:      $(code $B/api/admin/integrations) (want 403)"
echo "34 admin lists rooftops:    $(code $B/api/admin/rooftops) (want 403)"
echo "35 admin invites an owner:  $(code -X POST -H "$J" -d '{"email":"o2@e2e.example","firstName":"O","lastName":"Two","roles":["owner"]}' $B/api/admin/users) (want 403)"
echo "36 admin makes self owner:  $(code -X POST -H "$J" -d '{"firstName":"Ada","lastName":"Admin","roles":["admin","owner"],"isActive":true}' $B/api/admin/users/$ADA) (want 403)"
echo "37 admin edits the owner:   $(code -X POST -H "$J" -d '{"firstName":"Olive","lastName":"Owner","roles":["owner"],"isActive":false}' $B/api/admin/users/$OWN) (want 403)"
echo "38 admin resets owner pw:   $(code -X POST -H "$J" -d '{}' $B/api/admin/users/$OWN/link) (want 403)"
echo "39 admin invites sales:     $(code -X POST -H "$J" -d '{"email":"sid@e2e.example","firstName":"Sid","lastName":"Sales","roles":["sales"]}' $B/api/admin/users) (want 200)"
echo "40 list marks the owner:    $(curl -sk -b $CJ3 -H "$H" $B/api/admin/users | grep -o '"email":"owner@e2e.example"[^}]*"isOwner":true' | grep -c isOwner) (want 1)"
