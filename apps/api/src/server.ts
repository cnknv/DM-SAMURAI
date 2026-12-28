// SPDX-License-Identifier: AGPL-3.0-or-later
import { readdir } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import fastifyStatic from '@fastify/static';
import { createLocalCipher } from '@dmsamurai/shared/crypto';
import { fromNodeHeaders } from 'better-auth/node';
import Fastify from 'fastify';
import { registerAccountRoutes } from './account.js';
import { registerAppointmentRoutes } from './appointments.js';
import { registerCustomerRoutes } from './customers.js';
import { registerDealRoutes } from './deals.js';
import { registerCollectionRoutes } from './collections.js';
import { registerLoanRoutes } from './loans.js';
import { registerInventoryRoutes } from './inventory.js';
import { registerPaperworkRoutes } from './paperwork.js';
import { registerAccountingRoutes } from './accounting.js';
import { registerReportRoutes } from './reports.js';
import { registerTitleRoutes } from './titles.js';
import { registerPhotoRoutes } from './photos.js';
import { auth } from './auth.js';
import { pool } from './db.js';
import { registerSetupRoutes, setupNeeded } from './setup.js';
import { registerRooftopRoutes } from './rooftop.js';
import { registerIntegrationRoutes } from './integrations.js';
import { registerFacebookRoutes } from './facebook.js';
import { registerUserRoutes } from './users.js';
import { registerVinRoutes } from './vin.js';
import { registerInboxRoutes } from './inbox.js';
import { registerPartRoutes } from './parts.js';
import { registerServiceRoutes } from './service.js';
import { registerWebhookRoutes } from './webhooks.js';
import { HttpError, inDealership, isDemoAccount, requireSession } from './tenant.js';

// Better Auth endpoints the shared demo login may not use: its password, two-factor, profile and everyone's sessions
const DEMO_LOCKED = /^\/api\/auth\/(change-password|change-email|set-password|update-user|delete-user|revoke-(other-)?sessions?|two-factor\/)/;

createLocalCipher(); // refuse to start without a valid DS_MASTER_KEY

const migrationsDir = process.env.DS_MIGRATIONS_DIR ?? '/app/db/migrations';
// dbmate version = file name up to the first underscore
const migrationVersions = (await readdir(migrationsDir))
  .filter((f) => f.endsWith('.sql'))
  .map((f) => f.split('_')[0]!);

// AGPL §13: where the source of the code running here can be downloaded (not linked in the UI)
const sourceUrl = process.env.DS_SOURCE_URL || 'https://github.com/cnknv/DM-SAMURAI';

const app = Fastify({ logger: true });

app.get('/healthz', async (_req, reply) => {
  try {
    const { rows } = await pool.query<{ version: string }>('SELECT version FROM public.schema_migrations');
    const applied = new Set(rows.map((r) => r.version));
    const pending = migrationVersions.filter((v) => !applied.has(v));
    if (pending.length) return reply.code(503).send({ status: 'migrations_pending', pending });
    return { status: 'ok' };
  } catch (err) {
    app.log.error({ err }, 'healthz: database unreachable');
    return reply.code(503).send({ status: 'database_unreachable' });
  }
});

// the Marketplace Helper extension's download (optional; https only, so a typo can't point staff at a script URL)
const extensionUrl = /^https:\/\//.test(process.env.DS_EXTENSION_URL ?? '') ? process.env.DS_EXTENSION_URL : null;
app.get('/api/meta', async () => ({ sourceUrl, extensionUrl }));

app.setErrorHandler((err, _req, reply) => {
  if (err instanceof HttpError) return reply.code(err.status).send({ error: err.code, ...(err.issues && { issues: err.issues }) });
  app.log.error({ err }, 'request failed');
  const status = (err as { statusCode?: number }).statusCode ?? 500;
  return reply.code(status).send({ error: status < 500 ? (err as Error).message : 'internal_error' });
});

// Better Auth: sign-in, sign-out, session, two-factor (adapter from the Better Auth Fastify docs)
app.route({
  method: ['GET', 'POST'],
  url: '/api/auth/*',
  async handler(req, reply) {
    const url = new URL(req.url, process.env.BETTER_AUTH_URL ?? `http://${req.headers.host}`);
    // the shared demo login: visitors must not lock each other out
    if (DEMO_LOCKED.test(url.pathname) && isDemoAccount((await auth.api.getSession({ headers: fromNodeHeaders(req.headers) }))?.user.email)) {
      return reply.status(403).send({ error: 'demo_account' });
    }
    const response = await auth.handler(
      new Request(url, {
        method: req.method,
        headers: fromNodeHeaders(req.headers),
        ...(req.body ? { body: JSON.stringify(req.body) } : {}),
      }),
    );
    reply.status(response.status);
    response.headers.forEach((value, key) => reply.header(key, value));
    return reply.send(response.body ? await response.text() : null);
  },
});

registerSetupRoutes(app);
registerAccountRoutes(app);
registerUserRoutes(app);
registerInventoryRoutes(app);
registerVinRoutes(app);
registerCustomerRoutes(app);
registerDealRoutes(app);
registerLoanRoutes(app);
registerCollectionRoutes(app);
registerRooftopRoutes(app);
registerIntegrationRoutes(app);
registerFacebookRoutes(app);
registerWebhookRoutes(app);
registerInboxRoutes(app);
registerServiceRoutes(app);
registerAppointmentRoutes(app);
registerPartRoutes(app);
registerPaperworkRoutes(app);
registerAccountingRoutes(app);
registerReportRoutes(app);
registerTitleRoutes(app);
await registerPhotoRoutes(app);

// Who am I, and which rooftops can I pick? (before a rooftop is selected)
app.get('/api/me', async (req) => {
  const session = await requireSession(req);
  const { rows } = await pool.query<{
    dealership_id: string; name: string; role_codes: string[]; requires_two_factor: boolean; sells_cars: boolean; has_service: boolean;
  }>('SELECT * FROM platform.dealerships_for_user($1)', [session.user.id]);
  return {
    user: { name: session.user.name, email: session.user.email, twoFactorEnabled: !!session.user.twoFactorEnabled, demo: isDemoAccount(session.user.email) },
    dealerships: rows.map((r) => ({
      id: r.dealership_id, name: r.name, roles: r.role_codes, requiresTwoFactor: r.requires_two_factor && !isDemoAccount(session.user.email),
      sellsCars: r.sells_cars, hasService: r.has_service,
    })),
  };
});

// Smallest rooftop-scoped route: proves the session → role → RLS chain end to end.
app.get('/api/dealership', async (req) =>
  inDealership(req, async (db, staff) => {
    const { rows } = await db.query('SELECT id, name, timezone FROM platform.dealership WHERE id = $1', [staff.dealershipId]);
    return { ...rows[0], roles: staff.roles };
  }),
);

// the built Vue app (apps/web → apps/api/public); unknown GETs fall back to index.html for client routing
await app.register(fastifyStatic, { root: fileURLToPath(new URL('../public', import.meta.url)) });
app.setNotFoundHandler(async (req, reply) => {
  // once an owner exists, /setup is gone for good
  if (req.url.split('?')[0] === '/setup' && !(await setupNeeded())) return reply.code(404).send('Not found');
  if (req.method === 'GET' && !req.url.startsWith('/api/')) return reply.sendFile('index.html');
  return reply.code(404).send({ error: 'not_found' });
});

for (const signal of ['SIGTERM', 'SIGINT'] as const) {
  process.once(signal, async () => {
    await app.close();
    await pool.end();
  });
}

await app.listen({ host: '0.0.0.0', port: Number(process.env.PORT ?? 3000) });
