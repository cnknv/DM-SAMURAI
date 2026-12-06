#!/bin/sh
# Nightly encrypted database backups into ./backups on the host.
# Runs inside the `backup` container (postgres:16-alpine). Copy ./backups OFF the server regularly.
set -eu

: "${BACKUP_PASSPHRASE:?BACKUP_PASSPHRASE is not set}"
KEEP_DAYS="${BACKUP_KEEP_DAYS:-14}"
# photos are big and rarely change: fewer copies (each night's archive holds all of them)
KEEP_PHOTO_DAYS="${BACKUP_KEEP_PHOTO_DAYS:-3}"
HOUR="${BACKUP_HOUR:-2}"

command -v openssl >/dev/null 2>&1 || apk add --no-cache openssl >/dev/null

backup_now() {
  stamp=$(date +%Y%m%d-%H%M%S)
  out="/backups/dmsamurai-$stamp.dump.enc"
  tmp="$out.partial"
  echo "backup: starting $out"
  # custom format (-Fc) = compressed, restorable table by table
  if pg_dump -Fc --no-owner | openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt \
        -pass env:BACKUP_PASSPHRASE -out "$tmp"; then
    mv "$tmp" "$out"
    echo "backup: done ($(du -h "$out" | cut -f1))"
  else
    rm -f "$tmp"
    echo "backup: FAILED" >&2
  fi
  find /backups -name 'dmsamurai-*.dump.enc' -mtime +"$KEEP_DAYS" -delete

  # vehicle photos (the uploads volume), same encryption
  if [ -n "$(ls -A /uploads 2>/dev/null)" ]; then
    pout="/backups/dmsamurai-photos-$stamp.tar.enc"
    if tar -C /uploads -cf - . | openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt \
          -pass env:BACKUP_PASSPHRASE -out "$pout.partial"; then
      mv "$pout.partial" "$pout"
      echo "backup: photos done ($(du -h "$pout" | cut -f1))"
    else
      rm -f "$pout.partial"
      echo "backup: photos FAILED" >&2
    fi
  fi
  find /backups -name 'dmsamurai-photos-*.tar.enc' -mtime +"$KEEP_PHOTO_DAYS" -delete
}

mkdir -p /backups
# one backup right after start, then every night at BACKUP_HOUR (container timezone = TZ)
backup_now
while true; do
  now_h=$(date +%H | sed 's/^0//'); now_m=$(date +%M | sed 's/^0//')
  mins_until=$(( ( (HOUR - now_h + 24) % 24 ) * 60 - now_m ))
  [ "$mins_until" -le 0 ] && mins_until=$(( mins_until + 1440 ))
  sleep $(( mins_until * 60 ))
  backup_now
done
