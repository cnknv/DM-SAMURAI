// SPDX-License-Identifier: AGPL-3.0-or-later
import pg from 'pg';

// DATE columns stay 'YYYY-MM-DD' strings, never JS Dates (CLAUDE.md rule 2). NUMERIC is already a string.
pg.types.setTypeParser(pg.types.builtins.DATE, (v) => v);

const databaseUrl = process.env.DATABASE_URL;
if (!databaseUrl) throw new Error('DATABASE_URL is not set');

/** Connects as dmsamurai_app, so row-level security applies. */
export const pool = new pg.Pool({ connectionString: databaseUrl });
