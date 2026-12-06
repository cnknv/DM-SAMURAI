#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Loads a second, smaller demo lot into another (empty) rooftop of the same dealer group, for trying
# the rooftop switcher. Run ./db/seed/load-demo.sh on the first rooftop before this.
# Never run this on a real dealer's data.
#   ./db/seed/load-rooftop2.sh                 # the group's second rooftop
#   ./db/seed/load-rooftop2.sh <dealership-id>
set -euo pipefail
cd "$(dirname "$0")/../.."
set -a; source .env; set +a
psql() { docker compose exec -T postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -q "$@"; }
id="${1:-$(psql -At -c 'SELECT id FROM platform.dealership ORDER BY created_at OFFSET 1 LIMIT 1')}"
[ -n "$id" ] || { echo "No second rooftop yet: add one in Admin → Rooftops first." >&2; exit 1; }
echo "Loading the second demo lot into $(psql -At -c "SELECT name FROM platform.dealership WHERE id = '$id'")"
if [ "$(psql -At -c "SELECT count(*) FROM sales.inventory_unit WHERE dealership_id = '$id'")" = "0" ]; then
  psql -v dealership_id="$id" -o /dev/null < db/seed/demo-rooftop2.sql
else
  echo "This rooftop already has cars: second demo lot skipped."
fi
# a drawn picture for each car without photos (needs the app container running)
docker compose exec -T -w /app/api app node dist/demo-pictures.js "$id"
echo "Done."
