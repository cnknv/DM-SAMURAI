#!/bin/sh
# Runs once, the first time the Postgres volume is created.
# Creates the runtime role the API/worker use. It is NOT the owner and NOT a superuser,
# so row-level security policies apply to it. Table grants come from the migrations.
set -eu

: "${APP_DB_USER:?APP_DB_USER is not set}"
: "${APP_DB_PASSWORD:?APP_DB_PASSWORD is not set}"

psql -v ON_ERROR_STOP=1 \
     -v app_user="$APP_DB_USER" -v app_password="$APP_DB_PASSWORD" -v db="$POSTGRES_DB" \
     --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS',
              :'app_user', :'app_password')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'app_user') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO %I', :'db', :'app_user') \gexec
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
SQL

echo "dmsamurai: created runtime role $APP_DB_USER"
