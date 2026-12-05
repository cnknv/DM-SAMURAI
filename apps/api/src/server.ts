// SPDX-License-Identifier: AGPL-3.0-or-later
import { readdir } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import fastifyStatic from '@fastify/static';
import { createLocalCipher } from '@dmsamurai/shared/crypto';
import Fastify from 'fastify';
import pg from 'pg';

createLocalCipher(); // refuse to start without a valid DS_MASTER_KEY

const databaseUrl = process.env.DATABASE_URL;
if (!databaseUrl) throw new Error('DATABASE_URL is not set');
const pool = new pg.Pool({ connectionString: databaseUrl });

const migrationsDir = process.env.DS_MIGRATIONS_DIR ?? '/app/db/migrations';
// dbmate version = file name up to the first underscore
const migrationVersions = (await readdir(migrationsDir))
  .filter((f) => f.endsWith('.sql'))
  .map((f) => f.split('_')[0]!);

// AGPL §13: the footer links to the source of the code actually running here
const sourceUrl = process.env.DS_SOURCE_URL || 'https://github.com/<owner>/dmsamurai';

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

app.get('/api/meta', async () => ({ sourceUrl }));

// the built Vue app (apps/web → apps/api/public); unknown GETs fall back to index.html for client routing
await app.register(fastifyStatic, { root: fileURLToPath(new URL('../public', import.meta.url)) });
app.setNotFoundHandler((req, reply) => {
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
