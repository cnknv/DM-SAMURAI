// SPDX-License-Identifier: AGPL-3.0-or-later
import { createLocalCipher } from '@dmsamurai/shared/crypto';
import pg from 'pg';

createLocalCipher(); // refuse to start without a valid DS_MASTER_KEY

const databaseUrl = process.env.DATABASE_URL;
if (!databaseUrl) throw new Error('DATABASE_URL is not set');
const pool = new pg.Pool({ connectionString: databaseUrl });
await pool.query('SELECT 1'); // crash (and get restarted) if the database is unreachable

console.log('dmsamurai worker: ready (no jobs yet)');
// shortcut: idles until pg-boss and the first jobs arrive (build steps 4 and 7)
const keepAlive = setInterval(() => {}, 2 ** 30);

for (const signal of ['SIGTERM', 'SIGINT'] as const) {
  process.once(signal, async () => {
    clearInterval(keepAlive);
    await pool.end();
  });
}
