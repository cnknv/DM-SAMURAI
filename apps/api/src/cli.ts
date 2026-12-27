// SPDX-License-Identifier: AGPL-3.0-or-later
// Server-side recovery, for whoever runs the server (no sign-in needed: shell access to the container is the proof).
//   docker compose exec -w /app/api app node dist/cli.js reset-owner-password [email]
// Prints a one-time "choose a new password" link (1 hour) for an owner. With several owners, name the email.
//   docker compose exec -w /app/api app node dist/cli.js create-demo-user [dealership-id]
// Public demo servers only: makes (or refreshes) the shared login DS_DEMO_EMAIL / DS_DEMO_PASSWORD as a dealer
// admin at that rooftop (default: the first one). Admins see everything but Integrations and adding rooftops.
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

async function createDemoUser(dealershipId: string | undefined) {
  const email = process.env.DS_DEMO_EMAIL?.trim().toLowerCase() || fail('DS_DEMO_EMAIL is not set');
  const password = process.env.DS_DEMO_PASSWORD ?? fail('DS_DEMO_PASSWORD is not set');
  const { auth, MIN_PASSWORD_LENGTH } = await import('./auth.js');
  if (password.length < MIN_PASSWORD_LENGTH) fail(`DS_DEMO_PASSWORD needs at least ${MIN_PASSWORD_LENGTH} characters`);
  const url = process.env.MIGRATION_DATABASE_URL ?? fail('MIGRATION_DATABASE_URL is not set');
  const db = new pg.Client({ connectionString: url });
  await db.connect();
  try {
    const { rows: [shop] } = await db.query<{ id: string; organization_id: string; name: string }>(
      dealershipId ? 'SELECT id, organization_id, name FROM platform.dealership WHERE id::text = $1'
        : 'SELECT id, organization_id, name FROM platform.dealership ORDER BY created_at LIMIT 1', dealershipId ? [dealershipId] : []);
    if (!shop) return fail(dealershipId ? `no dealership ${dealershipId}` : 'no dealership yet: finish /setup first');

    const ctx = await auth.$context;
    const hash = await ctx.password.hash(password);
    let login = await ctx.internalAdapter.findUserByEmail(email);
    if (login) await ctx.internalAdapter.updatePassword(login.user.id, hash);
    else {
      const user = await ctx.internalAdapter.createUser({ email, name: 'Demo User', emailVerified: true }, { method: 'email-password' });
      await ctx.internalAdapter.linkAccount({ userId: user.id, providerId: 'credential', accountId: user.id, password: hash });
      login = await ctx.internalAdapter.findUserByEmail(email);
    }
    const subject = login!.user.id;

    await db.query('BEGIN');
    await db.query('UPDATE auth."user" SET "twoFactorEnabled" = false WHERE id = $1', [subject]);
    const { rows: [me] } = await db.query<{ id: string }>(
      `INSERT INTO platform.app_user (organization_id, email, first_name, last_name, auth_subject)
       VALUES ($1, $2, 'Demo', 'User', $3)
       ON CONFLICT (lower(email)) DO UPDATE SET auth_subject = EXCLUDED.auth_subject, is_active = true, updated_at = now()
       RETURNING id`, [shop.organization_id, email, subject]);
    await db.query(
      `INSERT INTO platform.user_role SELECT $1, $2, id FROM platform.role WHERE code = 'admin' ON CONFLICT DO NOTHING`, [me!.id, shop.id]);
    await db.query('DELETE FROM auth."rateLimit" WHERE key LIKE \'%/sign-in/%\'');
    await db.query('COMMIT');
    console.log(`Demo login ready at ${shop.name}: ${email} (dealer admin, no two-factor)`);
  } finally {
    await db.end();
  }
}

const [command, arg] = process.argv.slice(2);
if (command === 'reset-owner-password') await resetOwnerPassword(arg);
else if (command === 'create-demo-user') { await createDemoUser(arg); process.exit(0); }
else fail('usage: node dist/cli.js reset-owner-password [email] | create-demo-user [dealership-id]');
