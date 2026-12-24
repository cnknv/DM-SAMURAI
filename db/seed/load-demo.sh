#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Loads demo inventory, customers, deals, trade-ins, BHPH loans and the service department (repair orders, parts)
# into a dealership, for trying the app.
# Never run this on a real dealer's data. Safe to run again: parts already loaded are skipped.
#   ./db/seed/load-demo.sh                 # the only (or first) dealership
#   ./db/seed/load-demo.sh <dealership-id>
set -euo pipefail
cd "$(dirname "$0")/../.."
set -a; source .env; set +a
psql() { docker compose exec -T postgres psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -q "$@"; }
id="${1:-$(psql -At -c 'SELECT id FROM platform.dealership ORDER BY created_at LIMIT 1')}"
[ -n "$id" ] || { echo "No dealership yet: finish the /setup wizard first." >&2; exit 1; }
echo "Loading demo data into $(psql -At -c "SELECT name FROM platform.dealership WHERE id = '$id'")"
if [ -z "$(psql -At -c "SELECT 1 FROM master.vehicle WHERE vin = '2HGFC2F70KH512483'")" ]; then
  psql -v dealership_id="$id" -o /dev/null < db/seed/demo.sql
else
  echo "Demo inventory already loaded."
fi
if [ -z "$(psql -At -c "SELECT 1 FROM master.customer WHERE dealership_id = '$id' AND customer_number = 'C1001'")" ]; then
  psql -v dealership_id="$id" -o /dev/null < db/seed/demo-deals.sql
else
  echo "Demo customers and deals already loaded."
fi
if [ -z "$(psql -At -c "SELECT 1 FROM master.vehicle WHERE vin = '2HGFB2F59CH512340'")" ]; then
  psql -v dealership_id="$id" -o /dev/null < db/seed/demo-trades.sql
else
  echo "Demo trade-ins already loaded."
fi
# buy-here-pay-here loans, more sold cars, open deals and service, through the app's API; then a drawn picture for each car
# without photos (both need the app container running)
docker compose exec -T -w /app/api app node dist/demo-loans.js "$id"
echo "Done."
