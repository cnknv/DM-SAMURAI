#!/bin/sh
# Restore a DM Samurai backup. Run on the host, from the repo folder:
#   ./deploy/backup/restore.sh backups/dmsamurai-20261204-020000.dump.enc
# This REPLACES the current database. The app and worker are stopped during the restore.
# Photos are a separate file; restoring one adds the photos back next to any already there:
#   ./deploy/backup/restore.sh backups/dmsamurai-photos-20261204-020000.tar.enc
set -eu

file="${1:?usage: restore.sh <backup-file.dump.enc>}"
[ -f "$file" ] || { echo "no such file: $file" >&2; exit 1; }
[ -f .env ] || { echo "run this from the dmsamurai folder (where .env is)" >&2; exit 1; }

# read only the values we need (don't source .env: it may contain spaces and <>)
envval() { grep -E "^$1=" .env | head -n1 | cut -d= -f2- | sed "s/^'//; s/'$//"; }
BACKUP_PASSPHRASE=$(envval BACKUP_PASSPHRASE); export BACKUP_PASSPHRASE

case "$file" in *photos-*.tar.enc)
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:BACKUP_PASSPHRASE -in "$file" \
    | docker compose exec -T app tar -C /app/data/uploads -xf -
  echo "photos restored"
  exit 0
esac

printf 'This will REPLACE the current DM Samurai database with %s. Type RESTORE to continue: ' "$file"
read -r answer
[ "$answer" = "RESTORE" ] || { echo "cancelled"; exit 1; }

POSTGRES_USER=$(envval POSTGRES_USER)
POSTGRES_DB=$(envval POSTGRES_DB)

docker compose stop app worker
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:BACKUP_PASSPHRASE -in "$file" \
  | docker compose exec -T postgres pg_restore --clean --if-exists --no-owner \
      -U "$POSTGRES_USER" -d "$POSTGRES_DB"
docker compose start app worker
echo "restore complete"
