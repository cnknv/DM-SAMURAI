#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Loads demo inventory into a dealership, for trying the app. Never run this on a real dealer's data.
#   ./db/seed/load-demo.sh                 # the only (or first) dealership
#   ./db/seed/load-demo.sh <dealership-id>
set -euo pipefail
cd "$(dirname "$0")/../.."
set -a; source .env; set +a
psql() { docker compose exec -T postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -q "$@"; }
id="${1:-$(psql -At -c 'SELECT id FROM platform.dealership ORDER BY created_at LIMIT 1')}"
[ -n "$id" ] || { echo "No dealership yet: finish the /setup wizard first." >&2; exit 1; }
echo "Loading demo data into $(psql -At -c "SELECT name FROM platform.dealership WHERE id = '$id'")"
psql -v dealership_id="$id" -o /dev/null < db/seed/demo.sql
echo "Done."
