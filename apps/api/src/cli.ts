// SPDX-License-Identifier: AGPL-3.0-or-later
// Server-side recovery, for whoever runs the server (no sign-in needed: shell access to the container is the proof).
//   docker compose exec -w /app/api app node dist/cli.js reset-owner-password [email]
// Prints a one-time "choose a new password" link (1 hour) for an owner. With several owners, name the email.
// Connects with MIGRATION_DATABASE_URL (the database owner), because there is no rooftop to set for RLS.
import { createHash, randomBytes } from 'node:crypto';
import pg from 'pg';

const fail = (msg: string): never => {
  console.error(`dmsamurai: ${msg}`);
  process.exit(1);
};

async function resetOwnerPassword(email: string | undefined) {
  const url = process.env.MIGRATION_DATABASE_URL ?? fail('MIGRATION_DATABASE_URL is not set');
  const publicUrl = (process.env.PUBLIC_URL ?? fail('PUBLIC_URL is not set')).replace(/\/$/, '');
  const db = new pg.Client({ connectionString: url });
  await db.connect();
  try {
    const { rows: owners } = await db.query<{ id: string; email: string }>(
      `SELECT DISTINCT u.id, u.email FROM platform.app_user u
         JOIN platform.user_role ur ON ur.user_id = u.id JOIN platform.role r ON r.id = ur.role_id AND r.code = 'owner'
        WHERE u.is_active AND u.auth_subject IS NOT NULL ORDER BY u.email`);
    const matches = email ? owners.filter((o) => o.email.toLowerCase() === email.trim().toLowerCase()) : owners;
    if (!matches.length) fail(email ? `no active owner with a login has the email ${email}` : 'no active owner with a login was found');
    if (matches.length > 1) fail(`several owners; name one:\n${matches.map((o) => `  ${o.email}`).join('\n')}`);
    const owner = matches[0]!;

    const token = randomBytes(32).toString('base64url');
    await db.query('BEGIN');
    await db.query('UPDATE platform.password_link SET used_at = now() WHERE user_id = $1 AND used_at IS NULL', [owner.id]);
    await db.query(
      `INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES ($1, 'reset', $2, now() + interval '1 hour')`,
      [owner.id, createHash('sha256').update(token).digest()]);
    await db.query('DELETE FROM auth."rateLimit" WHERE key LIKE \'%/sign-in/%\''); // a fresh start after failed tries
    await db.query(
      `INSERT INTO platform.audit_log (dealership_id, user_id, table_name, record_id, action, changed_fields)
       SELECT ur.dealership_id, $1, 'app_user', $1, 'update', '{"password_reset":"server command"}'
         FROM platform.user_role ur WHERE ur.user_id = $1 LIMIT 1`, [owner.id]);
    await db.query('COMMIT');
    console.log(`Password reset link for ${owner.email} (works once, for 1 hour):\n\n  ${publicUrl}/set-password#${token}\n`);
  } finally {
    await db.end();
  }
}

const [command, arg] = process.argv.slice(2);
if (command === 'reset-owner-password') await resetOwnerPassword(arg);
else fail('usage: node dist/cli.js reset-owner-password [email]');
