#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Runs the database tests against the running Postgres container (docker compose up first).
# Each test rolls back its own changes.
set -eu
cd "$(dirname "$0")/../.."
for f in db/tests/*.sql; do
  docker compose exec -T postgres sh -c 'psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1' < "$f"
done
