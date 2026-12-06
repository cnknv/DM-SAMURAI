# DM Samurai

Open-source dealer management software for small independent used-car dealers:
inventory and recon, deals, buy-here-pay-here loan servicing, and your repair shop — in one app.

> **Status:** early development. Not ready for production use yet.

## Install on your own server

You need a Linux server (or your computer) with [Docker](https://docs.docker.com/engine/install/).

```bash
git clone https://github.com/cnknv/DM-SAMURAI.git
cd DM-SAMURAI
./setup.sh            # answers a few questions and generates your secret keys
docker compose up -d  # first start takes a few minutes
```

Then open `https://<your-domain>/setup` to create the owner account.

**Copy the `.env` file somewhere safe right away.** It holds the key that encrypts customer
SSNs and the passphrase for your backups. Without it, that data can't be recovered.

## Backups

An encrypted backup of the database is written to `./backups` every night (kept 14 days), plus an
encrypted archive of vehicle photos (kept 3 days, since each one holds every photo).
Copy that folder off the server regularly. To restore:

```bash
./deploy/backup/restore.sh backups/dmsamurai-YYYYMMDD-HHMMSS.dump.enc          # database
./deploy/backup/restore.sh backups/dmsamurai-photos-YYYYMMDD-HHMMSS.tar.enc    # photos
```

## Upgrading

```bash
git pull
docker compose up -d --build   # database migrations run automatically
```

## Your responsibilities when self-hosting

DM Samurai stores customer financial information (credit applications, loans). If you run it
yourself, you are responsible for keeping the server secure and patched, limiting who can log in,
and keeping backups. The FTC Safeguards Rule applies to dealers that hold this kind of data.

## Texting and email (optional)

Connect **Twilio** (SMS) and **SendGrid** (email) in *Settings → Integrations*, or use any SMTP server
for email. You pay those providers directly. US business texting requires registering your business
with Twilio (A2P 10DLC) before automated texts can be sent; the Integrations screen walks you through it.

## License

DM Samurai is licensed under the **GNU Affero General Public License v3.0 or later** (see `LICENSE`).
If you modify it and let others use it over a network, you must offer them your modified source code.

## Development

See `CLAUDE.md` for the architecture, rules and build order.
