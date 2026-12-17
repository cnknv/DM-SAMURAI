<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# A UAT copy next to the live stack, on one server

Two full stacks (own database, photos, secrets), one Caddy. The live stack's Caddy owns ports 80/443
and serves both domains; the UAT stack runs without Caddy.

```
/opt/dmsamurai       →  demo.dmsamurai.com   (project "dmsamurai")
/opt/dmsamurai-uat   →  uat.dmsamurai.com    (project "dmsamurai-uat", copied from your computer, no git)
```

## Once

1. DNS: an `A` record for the UAT domain pointing at the server.
2. A network the two stacks share: `docker network create dmsamurai-edge`
3. UAT stack: from your computer, `UAT_HOST=root@your-server ./deploy/uat/push.sh` copies the code
   (it stops before starting anything, because there's no `.env` yet). Then on the server:
   ```sh
   cd /opt/dmsamurai-uat
   ./setup.sh                                   # domain: uat.dmsamurai.com — new secrets, new database
   printf 'COMPOSE_PROJECT_NAME=dmsamurai-uat\nDS_IMAGE=dmsamurai:uat\n' >> .env
   cp deploy/uat/uat.override.yml docker-compose.override.yml
   docker compose up -d --build
   ```
4. Live stack (`/opt/dmsamurai`):
   ```sh
   echo 'DS_UAT_DOMAIN=uat.dmsamurai.com' >> .env
   cp deploy/uat/live.override.yml docker-compose.override.yml
   cp deploy/uat/Caddyfile deploy/Caddyfile.local
   docker compose up -d caddy                   # only Caddy restarts; the live app is untouched
   ```
5. Open `https://uat.dmsamurai.com/setup` and create the UAT owner.

## Every update

- UAT, from your computer: `UAT_HOST=root@your-server ./deploy/uat/push.sh`. It copies this folder as it
  is (committed or not), never touches the server's `.env`, overrides or backups, and rebuilds UAT.
- Live, when UAT looks right: commit and push as usual, then `cd /opt/dmsamurai && git pull && docker compose up -d --build`.
