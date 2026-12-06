// SPDX-License-Identifier: AGPL-3.0-or-later
// Dev tool: prints the SQL Better Auth needs, for a new dbmate migration (CLAUDE.md: commit it, don't auto-migrate).
// Run against a database whose `auth` schema is empty or out of date:
//   DATABASE_URL=<owner url> BETTER_AUTH_SECRET=x node dist/gen-auth-schema.js
import { getMigrations } from 'better-auth/db/migration';
import { authOptions } from './auth.js';
import { pool } from './db.js';

const { compileMigrations } = await getMigrations(authOptions);
console.log(await compileMigrations());
await pool.end();
