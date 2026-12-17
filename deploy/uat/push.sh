#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copy this working folder (committed or not) to the UAT server and rebuild it there. No git involved.
#   UAT_HOST=me@my-server ./deploy/uat/push.sh        (UAT_DIR defaults to /opt/dmsamurai-uat)
set -euo pipefail
: "${UAT_HOST:?set UAT_HOST, e.g. UAT_HOST=root@my-server}"
UAT_DIR=${UAT_DIR:-/opt/dmsamurai-uat}
cd "$(dirname "$0")/../.."

ssh "$UAT_HOST" "mkdir -p '$UAT_DIR'"
# --delete removes files deleted here; excluded paths are never touched on the server (its .env, overrides, backups)
rsync -az --delete \
  --exclude .git --exclude node_modules --exclude dist --exclude apps/api/public --exclude graphify-out \
  --exclude .env --exclude backups --exclude docker-compose.override.yml --exclude deploy/Caddyfile.local \
  --exclude .DS_Store --exclude '*.log' \
  ./ "$UAT_HOST:$UAT_DIR/"

ssh "$UAT_HOST" "cd '$UAT_DIR' && if [ ! -f .env ]; then echo 'No .env on the server yet: run ./setup.sh there first (see deploy/uat/README.md).'; exit 1; fi && docker compose up -d --build"
echo "UAT updated."
