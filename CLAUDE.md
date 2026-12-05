# DM Samurai

Open-source dealer management software for **small independent used-car dealers** that sell cars,
run their own repair shop, and often finance customers in-house (buy-here-pay-here, BHPH).
No franchise / OEM features — do not add them.

Anyone can download it and run it on their own server with `./setup.sh && docker compose up -d`.
A paid hosted version runs the same code. **Never add a feature that only works with a specific
cloud vendor.** Every outside service (QuickBooks, SMS, email, payments, VIN decoding) is optional:
the app must install, start and be usable with none of them configured.

**License: AGPL-3.0-or-later** (`LICENSE`). Every source file starts with
`// SPDX-License-Identifier: AGPL-3.0-or-later`. AGPL section 13: the app footer must show a
"Source code" link to the running version's source (`DS_SOURCE_URL`, defaulting to the official repo)
so anyone using a modified hosted copy can get its code. Don't add dependencies whose licenses are
incompatible with AGPL-3.0 (no proprietary or "non-commercial" packages).

## Stack
- PostgreSQL 16 · Node.js 24 (TypeScript, strict) · Vue 3 + Vite · pnpm workspaces
- API: Fastify · DB access: Kysely + kysely-codegen (no Prisma)
- Auth: **Better Auth** (self-hosted, tables in our Postgres) — see Authentication
- Migrations: plain `.sql` files in `db/migrations/`, run with **dbmate** (npm package `dbmate`)
- Jobs: pg-boss (runs in Postgres, no Redis)
- Frontend: Pinia, Vue Router, TanStack Query (Vue), **Bootstrap 6 alpha** (see UI), TanStack Table (Vue)
- Money: decimal.js · Dates: date-fns · PDFs: pdf-lib
- Messaging (optional): `twilio` (SMS/MMS), `@sendgrid/mail` + `@sendgrid/eventwebhook` (email),
  `nodemailer` (plain SMTP fallback)
- Packaging: one Docker image (API + built Vue + worker), Docker Compose, Caddy for HTTPS

## Layout
```
db/migrations/      dbmate migrations. 20261204000000_initial_schema.sql is the full schema.
                    Never edit an applied migration — add a new one.
packages/shared/    generated DB types, money + date + crypto helpers, zod schemas
apps/api/           Fastify: auth, platform, customers, inventory, deals, bhph, service, comm, accounting, setup, webhooks
apps/worker/        pg-boss jobs: daily loan run, outbox publisher, message sender, QuickBooks sync, reminders
apps/web/           Vue 3 app (built into apps/api/public and served by the API)
deploy/             Caddyfile, docker-entrypoint.sh, postgres init, backup/restore scripts
Dockerfile · docker-compose.yml · setup.sh · .env.example
```

## Database schemas
- `platform` – organizations, dealerships, users/roles, external_ref, outbox/inbox, partner API, audit, posting codes, accounting export
- `master` – customers, contact points, consent, activity timeline, vehicles, vendors
- `sales` – acquisition, title, recon, inventory, campaigns, leads, credit apps, deals, temp tags
- `bhph` – loan accounts, schedules, payments, append-only ledger, collections, insurance, GPS, repos, state rules
- `service` – appointments, repair orders, jobs, technicians, inspections, parts, sublet, claims, reminders
- `comm` – SMS/email: settings, sender identities, templates, conversations, messages, webhook events, suppressions
- `auth` – Better Auth's own tables (user, session, account, verification, two_factor…)

## Database roles
- `POSTGRES_USER` (owner, e.g. `dmsamurai_owner`) — runs migrations only.
- `dmsamurai_app` — used by the API and worker at runtime. Not an owner, not a superuser, so
  **row-level security applies**. Never connect the app as the owner.
- Migrations use `MIGRATION_DATABASE_URL`; the app uses `DATABASE_URL`.

## Non-negotiable rules
1. **Money is never a JS number.** NUMERIC comes back from `pg` as a string; wrap it in `Decimal`.
   Never `parseFloat`, never `+` on money. Round only at the final step, half-up to cents.
2. **Calendar dates are `YYYY-MM-DD` strings**, not `Date` objects (due dates, contract dates,
   interest accrual). Use `timestamptz` + `Date` only for moments (payment received at).
3. **Tenant isolation:** every request runs in a transaction that does
   `SET LOCAL app.dealership_id = $1`; RLS policies on every table with `dealership_id` enforce it.
   (`comm.message_template` rows with `dealership_id IS NULL` are shared defaults: readable by all.)
   The worker loops dealership by dealership and sets the same variable — it never bypasses RLS.
4. **PII encryption:** SSN, DOB and driver's licence are encrypted in the app with AES-256-GCM before
   insert into `sales.credit_application`. Key = `DS_MASTER_KEY` (32 bytes, base64) from the
   environment; store the key id (`DS_MASTER_KEY_ID`) with each ciphertext so keys can be rotated.
   Keep the crypto behind one interface in `packages/shared/crypto` so the hosted version can plug in a
   cloud KMS. The app must **refuse to start** if `DS_MASTER_KEY` is missing or the wrong length.
   Never log PII, never return it in list endpoints. Write `platform.audit_log` (`view_pii`) whenever
   a full credit application is opened.
5. **`bhph.loan_ledger` is append-only** (trigger + grants block UPDATE/DELETE). Corrections are new
   `adjustment` rows. `loan_account` balances are a cache synced by trigger from the newest row.
6. **Accounting entries must balance** (deferred trigger checks at COMMIT). Write the entry and its
   lines in the same transaction as the business change, using `platform.posting_code` codes.
   Reversals use `reverses_entry_id`; never edit a posted entry.
7. **Outbox:** any change other systems care about inserts into `platform.outbox_event` in the same
   transaction. The worker publishes it. Never call outside APIs inside a request transaction.
8. **State-specific lending rules** (max APR, late-fee caps, notice periods) come from
   `bhph.state_rule` — never hard-code them.
9. Schema changes = new migration file, then regenerate types (`kysely-codegen`).
10. **Secrets only come from environment variables** (`.env`, written by `setup.sh`). Never commit
    secrets, never print them in logs, never send them to the browser.

## Authentication: Better Auth (self-hosted)
- Better Auth runs inside the API. Its tables live in the Postgres `auth` schema; generate them with
  the Better Auth CLI and commit the result as a dbmate migration. Check the current Better Auth docs
  for the exact adapter / schema options rather than guessing.
- Session cookies (httpOnly, Secure, SameSite=Lax). The Vue app is served from the same origin as the
  API, so no tokens in localStorage and no CORS setup is needed.
- Login: email + password, plus optional email magic link. **Two-factor (TOTP + backup codes) is
  required** for owner, manager, F&I and collections roles — anyone who can open a credit application
  or take loan payments. Re-check 2FA on PII endpoints.
- Optional "Sign in with Google / Microsoft" (OAuth) — off unless the self-hoster configures it.
- `auth.user.id` = `platform.app_user.auth_subject`. **Authorization lives in our tables**:
  `platform.user_role` says what a user can do at which rooftop. The web app sends the selected
  rooftop in `X-Dealership-Id`; the API checks the user has a role there, then sets RLS.
  Do not use Better Auth's organization plugin for tenancy.
- Staff invites: admin creates the `app_user` row and sends an invite link by email. If SMTP isn't
  configured, show the invite link on screen for the admin to copy.
- Password reset without SMTP: the owner can reset staff passwords; the first owner can recover via
  `docker compose exec app node dist/cli.js reset-owner-password`.
- Shop tablets: short sessions; never "remember me" on shared devices.
- Rate-limit login and 2FA endpoints (Better Auth's built-in limiter, stored in Postgres).

## Communications: Twilio (SMS) and SendGrid (email)
Both are optional and configured **per dealership in Settings → Integrations** (stored in
`platform.integration_credential`, secrets encrypted with `DS_MASTER_KEY`). Optional env vars
(`TWILIO_*`, `SENDGRID_*`) act as defaults for single-dealer self-hosts and the hosted version.
Email falls back to plain SMTP (`SMTP_*`) when SendGrid isn't configured. If neither SMS nor email is
configured, the UI shows "not connected" and nothing is sent — never an error page.

**One send path.** All outbound messages go through `comm.send()` in the API, which:
1. renders the template (`comm.message_template`: dealer's own copy, else the built-in default;
   customer's `preferred_language` picks `en`/`es`),
2. runs **`canSend()`** — and records the reason in `comm.message.blocked_reason` when it says no:
   - not on `comm.suppression` (scope `all`, or the message's category),
   - consent from `master.customer_consent`: marketing needs `sms_marketing` / `email_marketing`;
     collections texts need prior express consent captured at contract signing;
     transactional/service messages need an existing relationship and no STOP,
   - quiet hours (`comm.settings`, recipient's time zone; unknown → dealership's) for marketing and
     collections → reschedule (`scheduled_for`) instead of dropping,
   - collections frequency cap and allowed days,
   - the sender's A2P 10DLC campaign is approved (SMS),
3. inserts `comm.message` (status `queued`, `consent_basis` filled) + an outbox event in the same
   transaction. **The worker sends it** — never call Twilio/SendGrid inside a request.
Account emails (invites, password reset) skip marketing rules but still go through `comm.send()`.

**Webhooks** (public routes, no session): `/webhooks/twilio/sms` (inbound), `/webhooks/twilio/status`,
`/webhooks/sendgrid/events`. Verify **every** request: Twilio `X-Twilio-Signature` (twilio
`validateRequest` with the auth token and the exact public URL), SendGrid signed event webhook (ECDSA
public key). Store each event in `comm.message_event` (append-only, idempotent on provider event id),
then update `comm.message.status`. Unsigned/invalid events are stored with `signature_valid=false` and
otherwise ignored. Return 2xx fast; process via pg-boss.

**Inbound SMS:** match the number to a customer (`master.customer_contact_point`), attach to a
`comm.conversation`, bump `unread_count`. Keywords: STOP/STOPALL/UNSUBSCRIBE/CANCEL/END/QUIT →
add `comm.suppression` (reason `stop_keyword`) and set `customer_consent` granted=false;
START/UNSTOP → lift it; HELP → reply with dealership name + phone. (Twilio Advanced Opt-Out may also
answer these — still record them on our side.) SendGrid unsubscribe / bounce / spam report →
`comm.suppression` for email.

**Phone numbers:** always E.164 (`+15125550123`) — normalize with `libphonenumber-js` on input.
**Cost transparency:** store Twilio `price`/`num_segments`; `comm.v_monthly_usage` feeds a usage page.
**Templates:** variables are `{{double.braces}}`, escaped for HTML in email; unknown variables fail the
render (don't send "Hi {{customer.first_name}}"). SMS marketing messages append `stop_footer_sms`.
**A2P 10DLC:** US texting requires the dealer's brand + campaign registration with Twilio. The
Integrations screen explains this, tracks status on `comm.sender_identity`, and blocks bulk/automated
SMS until the campaign is approved.
**Tests:** never hit the real APIs in tests — mock the provider clients; test `canSend()` exhaustively
(every block reason) and webhook signature checks with recorded fixtures.

## Self-hosting & setup
- `setup.sh` asks a few questions, generates every secret and writes `.env` (chmod 600). It refuses to
  overwrite an existing `.env`: losing `DS_MASTER_KEY` means losing every encrypted SSN.
- On start the `app` container runs `dbmate up` with the owner URL, then starts the API. The `worker`
  container waits for `app` to be healthy.
- **First-run wizard** at `/setup` (only while no owner exists): create the owner account + 2FA,
  dealership name, state, timezone, default doc fee and sales-tax rate, then optional integrations.
  After the owner exists, `/setup` returns 404 forever.
- `GET /healthz` (no auth): 200 when the DB is reachable and migrations are current.
- Nightly encrypted backups (`backup` container). Docs must tell self-hosters to copy backups and the
  `.env` file off the server.
- No telemetry and no "phone home" by default.
- Upgrades: `git pull && docker compose up -d --build`; migrations run automatically.
- Self-hosters are responsible for their server's security (FTC Safeguards Rule applies to dealers
  holding customer financial data). Ship secure defaults; document the rest in `docs/self-hosting.md`.

## UI: Bootstrap 6 (alpha)
- Pinned exactly: `"bootstrap": "6.0.0-alpha.2"` — no `^` or `~`. Upgrading to a new alpha/beta is its
  own task: read the official migration guide first, then fix the `Ds*` wrappers.
- **Bootstrap 6 is NOT Bootstrap 5.** Class names, Sass and JS APIs changed (e.g. responsive prefixes
  now come first). Do not write Bootstrap 5 classes from memory — check the v6 docs/migration guide
  in `node_modules/bootstrap` or getbootstrap.com/docs/6.0 when unsure.
- No Vue component library (BootstrapVueNext targets Bootstrap 5 — do not install it).
- Bootstrap's JS is ESM-only: import only the plugins you need inside wrapper components.
- **Screens never use raw Bootstrap markup for components.** Build and reuse wrappers in
  `apps/web/src/components/ds/`: `DsButton`, `DsInput`, `DsMoney`, `DsDate`, `DsSelect`, `DsCombobox`,
  `DsModal`, `DsOffcanvas`, `DsDropdown`, `DsToast`, `DsBadge`, `DsTabs`, `DsCard`, `DsDataTable`.
  Layout/grid/utility classes in screens are fine. A Bootstrap upgrade should only touch `ds/`.
- Theme via Sass modules (`@use`) in `apps/web/src/styles/` — one place for DM Samurai colors.
- `DsDataTable` = TanStack Table (sorting, filtering, paging, column visibility) rendered with
  Bootstrap table classes. Server-side paging for inventory, ROs, loans.
- Browser support follows Bootstrap 6 alpha 2 (recent Chrome/Edge, Firefox, Safari 26).
  Show an "update your browser" notice on unsupported browsers.

## Domain glossary
- **Stock #** – dealer's ID for a car in inventory; used as the control number in the books
- **ACV** – actual cash value of a trade-in (becomes its cost); **allowance** – what the customer is credited
- **Pack** – fixed internal amount added to a car's cost to cover overhead
- **Recon** – reconditioning a car before sale (in our shop via an internal RO, or a vendor)
- **RO** – repair order. Each job has a **pay type**: customer, internal, dealer_warranty,
  service_contract, add_to_loan, goodwill
- **Flagged hours** – hours a tech is paid/billed for a job; vs **clocked hours** actually worked
- **3 Cs** – complaint, cause, correction (required on every job)
- **BHPH** – dealer is the lender. **DPD** – days past due. **Deferred down / pick-up payment** –
  part of the down payment due later
- **Buyers Guide** – FTC-required window sticker (as-is or warranty)
- **Control number** – the stock #, customer #, loan #, RO # or vendor # on an accounting line

## Build order (MVP)
0. Monorepo scaffold that builds with the existing `Dockerfile`; `docker compose up` starts cleanly;
   `/healthz`; crypto helper with startup key check
1. RLS policies migration, Better Auth + `auth` schema migration, `/setup` wizard, money/date helpers, seed data
2. Inventory: acquisition → recon → list price → Buyers Guide → inventory list & aging
3. Customers + leads + deal desk (cash / outside finance / BHPH), fees, tax, deal PDFs
4. BHPH: create loan from deal, schedule, take payment (allocation: fees → interest → principal,
   unless state rule says otherwise), daily job (interest accrual, DPD, late fees), collections queue
5. Service: appointment → RO → jobs/parts/inspection → approval → invoice → payment; internal recon ROs
6. Accounting export to QuickBooks Online (optional integration)
7. Communications: Integrations screen (Twilio, SendGrid, SMTP), `comm.send()` + `canSend()`, worker
   sender, verified webhooks, SMS inbox, then automated messages: payment reminders/receipts,
   past-due notices, appointment reminders, estimate approval, vehicle ready, maintenance reminders.
   (SMTP-only email for invites/password reset is needed earlier, in step 1.)

## Conventions
- Every money calculation has a unit test with exact expected cents.
- Every BHPH change has a test that replays the ledger and checks balances.
- API: JSON, camelCase in API / snake_case in DB (map at the boundary), zod-validated input.
- UI: desk-first tables; the technician inspection screen is mobile-first.
- Integration tests run against a real Postgres (Docker), never mocks of the database.
- Contributions: require a DCO sign-off (`git commit -s`). If you may ever want to sell commercial
  licenses alongside AGPL, use a CLA instead — decide before accepting outside contributions.
