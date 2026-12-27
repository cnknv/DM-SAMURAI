#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# The shared demo login (DS_DEMO_EMAIL / DS_DEMO_PASSWORD), on a throwaway database: create-demo-user makes it,
# it signs in without two-factor, sees admin screens but not Integrations, and can't change its own password,
# two-factor, name or roles. Leaves the real database alone. Needs the app image built.
set -euo pipefail
cd "$(dirname "$0")/../.."
set -a; source .env; set +a
DB=dms_demo_account_test; C=dms-demo-account-test
EMAIL=demo@demo-account.example; PW=$(openssl rand -base64 18)  # ggignore
psql() { docker compose exec -T postgres psql -U "$POSTGRES_USER" -v ON_ERROR_STOP=1 -At "$@"; }
cleanup() { docker rm -f $C >/dev/null 2>&1 || true; psql -d postgres -c "DROP DATABASE IF EXISTS $DB WITH (FORCE)" >/dev/null; }
trap cleanup EXIT
cleanup
psql -d postgres -c "CREATE DATABASE $DB" >/dev/null
psql -d $DB -c "GRANT CONNECT ON DATABASE $DB TO dmsamurai_app; REVOKE CREATE ON SCHEMA public FROM PUBLIC;" >/dev/null
# not secrets: every password here comes from .env or openssl at run time (the ggignore marks are for GitGuardian)
APP_URL="postgres://dmsamurai_app:${APP_DB_PASSWORD}@postgres:5432/$DB?sslmode=disable"  # ggignore
OWNER_URL="postgres://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/$DB?sslmode=disable"  # ggignore
docker compose run -d --rm --no-deps --name $C -e DATABASE_URL="$APP_URL" -e MIGRATION_DATABASE_URL="$OWNER_URL" \
  -e RUN_MIGRATIONS=true -e UPLOADS_DIR=/tmp/uploads -e PORT=3999 -e BETTER_AUTH_URL=http://localhost:3999 \
  -e DS_DEMO_EMAIL="$EMAIL" -e DS_DEMO_PASSWORD="$PW" app >/dev/null  # ggignore
# call METHOD path [json]: one cookie jar for the whole script, the rooftop in $D; prints "status body"
D=
call() {
  docker exec -e M="$1" -e P="$2" -e B="${3:-}" -e D="$D" $C node -e "
    const fs = require('fs'); const jar = '/tmp/jar'; const cookie = fs.existsSync(jar) ? fs.readFileSync(jar, 'utf8') : '';
    fetch('http://localhost:3999' + process.env.P, { method: process.env.M, headers: { 'content-type': 'application/json',
      origin: 'http://localhost:3999', cookie, 'x-dealership-id': process.env.D }, body: process.env.B || undefined })
      .then(async (r) => { const c = r.headers.getSetCookie().map((s) => s.split(';')[0]).join('; '); if (c) fs.writeFileSync(jar, c);
        console.log(r.status, (await r.text()).slice(0, 100)); })"
}
for i in $(seq 1 60); do call GET /healthz 2>/dev/null | grep -q '^200' && break; sleep 2; done
OWNER_PW=$(openssl rand -base64 24)  # ggignore
call POST /api/setup "{\"owner\":{\"firstName\":\"Real\",\"lastName\":\"Owner\",\"email\":\"owner@demo-account.example\",\"password\":\"$OWNER_PW\"},\"dealership\":{\"name\":\"Demo Motors\",\"state\":\"TX\",\"timezone\":\"America/Chicago\",\"defaultDocFee\":\"150\",\"salesTaxRate\":\"6.25\"},\"demoData\":false}" >/dev/null  # ggignore
D=$(psql -d $DB -c "SELECT id FROM platform.dealership")

# JSON bodies live in variables: macOS bash 3.2 brace-expands {a,b} inside "$(...)"
SIGNIN="{\"email\":\"$EMAIL\",\"password\":\"$PW\"}"  # ggignore
NEWPW="{\"currentPassword\":\"$PW\",\"newPassword\":\"x$PW\"}"  # ggignore
RENAME='{"firstName":"Hacked","lastName":"X"}'
ROLES='{"firstName":"Demo","lastName":"User","isActive":true,"roles":["sales"]}'
OWNER_IN="{\"email\":\"owner@demo-account.example\",\"password\":\"$OWNER_PW\"}"  # ggignore
echo "1 create-demo-user:          $(docker exec -w /app/api $C node dist/cli.js create-demo-user)"
echo "2 again (refresh):           $(docker exec -w /app/api $C node dist/cli.js create-demo-user)"
echo "3 sign in:                   $(call POST /api/auth/sign-in/email "$SIGNIN" | cut -c1-3)"
echo "4 me (demo, no 2FA needed):  $(call GET /api/me | grep -o '"demo":true\|"requiresTwoFactor":[a-z]*' | tr '\n' ' ')"
echo "5 inventory (200):           $(call GET /api/inventory | cut -c1-3)"
echo "6 users screen (200):        $(call GET /api/admin/users | cut -c1-3)"
echo "7 integrations (403):        $(call GET /api/admin/integrations)"
echo "8 change password (403):     $(call POST /api/auth/change-password "$NEWPW")"  # ggignore
echo "9 enable 2FA (403):          $(call POST /api/auth/two-factor/enable "{\"password\":\"$PW\"}")"  # ggignore
echo "10 rename self (403):        $(call POST /api/me/profile "$RENAME")"
ME=$(psql -d $DB -c "SELECT id FROM platform.app_user WHERE email = '$EMAIL'")
echo "11 drop own roles (403):     $(call POST /api/admin/users/$ME "$ROLES")"
echo "12 reset link (403):         $(call POST /api/admin/users/$ME/link '{}')"
echo "13 revoke sessions (403):    $(call POST /api/auth/revoke-sessions '{}')"
echo "14 still signs in:           $(call POST /api/auth/sign-in/email "$SIGNIN" | cut -c1-3)"
# the owner is not the demo: two-factor still required
call POST /api/auth/sign-in/email "$OWNER_IN" >/dev/null
echo "15 owner without 2FA (403):  $(call GET /api/inventory)"
