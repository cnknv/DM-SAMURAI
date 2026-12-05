#!/bin/sh
# Starts the API or the worker. The API container also runs database migrations first.
set -eu

fail() { echo "dmsamurai: $*" >&2; exit 1; }

# --- refuse to start with missing or weak secrets ---------------------------
[ -n "${DATABASE_URL:-}" ]       || fail "DATABASE_URL is not set (run ./setup.sh)"
[ -n "${BETTER_AUTH_SECRET:-}" ] || fail "BETTER_AUTH_SECRET is not set (run ./setup.sh)"
[ -n "${DS_MASTER_KEY:-}" ]      || fail "DS_MASTER_KEY is not set (run ./setup.sh)"
key_len=$(printf '%s' "$DS_MASTER_KEY" | base64 -d 2>/dev/null | wc -c | tr -d ' ')
[ "$key_len" = "32" ] || fail "DS_MASTER_KEY must be 32 bytes, base64-encoded (got $key_len bytes)"

role="${1:-api}"

case "$role" in
  api)
    if [ "${RUN_MIGRATIONS:-false}" = "true" ]; then
      [ -n "${MIGRATION_DATABASE_URL:-}" ] || fail "MIGRATION_DATABASE_URL is not set"
      echo "dmsamurai: applying database migrations"
      cd /app/api
      # dbmate must be a production dependency of apps/api (npm package "dbmate")
      DATABASE_URL="$MIGRATION_DATABASE_URL" ./node_modules/.bin/dbmate \
        --migrations-dir /app/db/migrations --no-dump-schema --wait up \
        || fail "migrations failed — the app will not start on an out-of-date schema"
    fi
    cd /app/api
    exec node dist/server.js
    ;;
  worker)
    cd /app/worker
    exec node dist/worker.js
    ;;
  *)
    # anything else, e.g. `docker compose run app node dist/cli.js reset-owner-password`
    cd /app/api
    exec "$@"
    ;;
esac
