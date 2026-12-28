// SPDX-License-Identifier: AGPL-3.0-or-later
// User management (owners and dealer admins) and the public "set your password" links it hands out.
// Roles are per rooftop: an owner manages roles at the rooftop selected in the web app (RLS
// limits platform.user_role to it); names and active status are shared by the whole group.
// No email is sent yet: the admin copies the link and gives it to the person.
import { createHash, randomBytes } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { auth, MIN_PASSWORD_LENGTH } from './auth.js';
import { send } from './comm.js';
import { pool } from './db.js';
import { kysely } from './kysely.js';
import { requireAdmin } from './rooftop.js';
import { HttpError, inDealership, isDemoAccount, type Staff } from './tenant.js';
import { badInput } from './validate.js';

const LINK_HOURS = { invite: 7 * 24, reset: 24 } as const;

const sha256 = (token: string) => createHash('sha256').update(token).digest();

const UUID = z.guid(); // any UUID shape, as in tenant.ts (z.uuid() also checks the version digit)
const Roles = z.array(z.string().min(1).max(50)).max(20);
const Name = z.string().trim().min(1).max(100);
const CreateInput = z.object({ email: z.email().trim().toLowerCase(), firstName: Name, lastName: Name, roles: Roles });
const UpdateInput = z.object({ firstName: Name, lastName: Name, roles: Roles, isActive: z.boolean() });
const LinkInput = z.object({ token: z.string().regex(/^[A-Za-z0-9_-]{43}$/) });
const UseLinkInput = LinkInput.extend({ password: z.string().min(MIN_PASSWORD_LENGTH).max(200) });

/** Only owners make owners, and an admin can't edit an owner or reset their password (that would take the account over). */
/** the shared demo login keeps its roles and password, whoever is signed in */
async function guardDemo(db: pg.PoolClient, userId: string) {
  const { rows: [u] } = await db.query<{ email: string }>('SELECT email FROM platform.app_user WHERE id = $1', [userId]);
  if (isDemoAccount(u?.email)) throw new HttpError(403, 'demo_account');
}

async function guardOwners(db: pg.PoolClient, staff: Staff, roles: string[], userId?: string) {
  if (staff.roles.includes('owner')) return;
  if (roles.includes('owner')) throw new HttpError(403, 'owners_only');
  if (!userId) return;
  const { rows: [r] } = await db.query<{ owner: boolean }>('SELECT platform.is_group_owner($1) AS owner', [userId]);
  if (r?.owner) throw new HttpError(403, 'owners_only');
}

async function audit(db: pg.PoolClient, staff: Staff, userId: string, action: 'insert' | 'update', changes: object) {
  await db.query(
    `INSERT INTO platform.audit_log (dealership_id, user_id, table_name, record_id, action, changed_fields)
     VALUES ($1, $2, 'app_user', $3, $4, $5)`,
    [staff.dealershipId, staff.appUserId, userId, action, JSON.stringify(changes)],
  );
}

/** Replaces the user's roles at the current rooftop; unknown role codes are a 400. */
async function setRoles(db: pg.PoolClient, userId: string, roles: string[]) {
  await db.query('DELETE FROM platform.user_role WHERE user_id = $1 AND dealership_id = platform.current_dealership_id()', [userId]);
  const { rowCount } = await db.query(
    `INSERT INTO platform.user_role (user_id, dealership_id, role_id)
     SELECT $1, platform.current_dealership_id(), id FROM platform.role WHERE code = ANY($2::text[])`,
    [userId, roles],
  );
  if (rowCount !== new Set(roles).size) throw new HttpError(400, 'unknown_role');
}

/** New one-time link; any older unused link for the user stops working. Returns the path to give out. */
async function issueLink(db: pg.PoolClient, staff: Staff, userId: string, purpose: 'invite' | 'reset') {
  await db.query('UPDATE platform.password_link SET used_at = now() WHERE user_id = $1 AND used_at IS NULL', [userId]);
  const token = randomBytes(32).toString('base64url');
  await db.query(
    `INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at, created_by)
     VALUES ($1, $2, $3, now() + make_interval(hours => $4), $5)`,
    [userId, purpose, sha256(token), LINK_HOURS[purpose], staff.appUserId],
  );
  // in the #fragment, so the token never reaches server or proxy logs
  const link = `/set-password#${token}`;
  return { link, purpose, expiresInHours: LINK_HOURS[purpose], emailed: await emailLink(db, staff, userId, purpose, link) };
}

/** Emails the link through comm.send() when this rooftop can send email; the owner can always copy it instead. */
async function emailLink(db: pg.PoolClient, staff: Staff, userId: string, purpose: 'invite' | 'reset', link: string) {
  if (!process.env.PUBLIC_URL) return false;
  const { rows: [u] } = await db.query<{ email: string; first_name: string }>('SELECT email, first_name FROM platform.app_user WHERE id = $1', [userId]);
  const { rows: [me] } = await db.query<{ name: string }>("SELECT first_name || ' ' || last_name AS name FROM platform.app_user WHERE id = $1", [staff.appUserId]);
  const url = `${process.env.PUBLIC_URL.replace(/\/$/, '')}${link}`;
  const out = await send(kysely(db), staff.dealershipId, {
    channel: 'email', to: u!.email, purpose: purpose === 'invite' ? 'staff_invite' : 'password_reset',
    template: purpose === 'invite' ? 'staff_invite' : 'password_reset',
    vars: { user: { first_name: u!.first_name, email: u!.email }, inviter: { name: me!.name }, links: { invite: url, reset: url } },
    related: { type: 'app_user', id: userId }, sentBy: staff.appUserId,
  });
  return out.status !== 'blocked';
}

/** Makes a reset link for the account with this email (if any) and queues it through comm.send() from one of its rooftops. */
async function emailResetLink(email: string) {
  if (!process.env.PUBLIC_URL) return;
  const token = randomBytes(32).toString('base64url');
  const db = await pool.connect();
  try {
    await db.query('BEGIN');
    const { rows: [u] } = await db.query<{ user_id: string; dealership_id: string; email: string; first_name: string }>(
      'SELECT * FROM platform.password_reset_request($1, $2)', [email, sha256(token)]);
    if (u) {
      await db.query("SELECT set_config('app.dealership_id', $1, true)", [u.dealership_id]); // the rooftop that sends it
      const url = `${process.env.PUBLIC_URL.replace(/\/$/, '')}/set-password#${token}`;
      await send(kysely(db), u.dealership_id, {
        channel: 'email', to: u.email, purpose: 'password_reset', template: 'password_reset',
        vars: { user: { first_name: u.first_name, email: u.email }, links: { reset: url } },
        related: { type: 'app_user', id: u.user_id }, sentBy: null,
      });
    }
    await db.query('COMMIT');
  } catch (err) {
    await db.query('ROLLBACK');
    throw err;
  } finally {
    db.release();
  }
}

export function registerUserRoutes(app: FastifyInstance) {
  app.get('/api/admin/users', (req) =>
    inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      const roles = await db.query('SELECT code, name, requires_two_factor AS "requiresTwoFactor" FROM platform.role ORDER BY name');
      const users = await db.query(
        `SELECT u.id, u.email, u.first_name AS "firstName", u.last_name AS "lastName", u.is_active AS "isActive",
                u.auth_subject IS NOT NULL AS "hasLogin", coalesce(au."twoFactorEnabled", false) AS "twoFactorEnabled",
                coalesce(array_agg(r.code ORDER BY r.code) FILTER (WHERE r.code IS NOT NULL), '{}') AS roles,
                u.id = $1 AS "isYou", platform.is_group_owner(u.id) AS "isOwner"
           FROM platform.app_user u
           LEFT JOIN platform.user_role ur ON ur.user_id = u.id AND ur.dealership_id = platform.current_dealership_id()
           LEFT JOIN platform.role r ON r.id = ur.role_id
           LEFT JOIN auth."user" au ON au.id = u.auth_subject
          GROUP BY u.id, au."twoFactorEnabled"
          ORDER BY u.is_active DESC, u.last_name, u.first_name`,
        [staff.appUserId],
      );
      return { roles: roles.rows, users: users.rows };
    }),
  );

  app.post('/api/admin/users', async (req, reply) => {
    const parsed = CreateInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const input = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      await guardOwners(db, staff, input.roles);
      await db.query('SAVEPOINT create_user');
      let id: string;
      try {
        const { rows } = await db.query<{ id: string }>(
          `INSERT INTO platform.app_user (organization_id, email, first_name, last_name)
           VALUES (platform.current_organization_id(), $1, $2, $3) RETURNING id`,
          [input.email, input.firstName, input.lastName],
        );
        id = rows[0]!.id;
      } catch (err) {
        await db.query('ROLLBACK TO SAVEPOINT create_user');
        if ((err as { code?: string }).code === '23505') throw new HttpError(409, 'email_taken');
        throw err;
      }
      await setRoles(db, id, input.roles);
      await audit(db, staff, id, 'insert', { email: input.email, roles: input.roles });
      return { id, ...(await issueLink(db, staff, id, 'invite')) };
    });
  });

  app.post<{ Params: { id: string } }>('/api/admin/users/:id', async (req, reply) => {
    const parsed = UpdateInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const input = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      await guardDemo(db, req.params.id);
      await guardOwners(db, staff, input.roles, req.params.id);
      if (req.params.id === staff.appUserId && !input.isActive) throw new HttpError(409, 'cannot_deactivate_yourself');
      const { rows: [user] } = await db.query<{ auth_subject: string | null }>(
        `UPDATE platform.app_user SET first_name = $2, last_name = $3, is_active = $4, updated_at = now()
          WHERE id = $1 RETURNING auth_subject`,
        [req.params.id, input.firstName, input.lastName, input.isActive],
      );
      if (!user) throw new HttpError(404, 'not_found');
      await setRoles(db, req.params.id, input.roles);

      // checked after the change, so every way of removing the last owner is caught (and rolled back)
      const { rows: [owners] } = await db.query<{ n: number }>(
        `SELECT count(*)::int AS n FROM platform.user_role ur
           JOIN platform.role r ON r.id = ur.role_id AND r.code = 'owner'
           JOIN platform.app_user u ON u.id = ur.user_id AND u.is_active
          WHERE ur.dealership_id = platform.current_dealership_id()`,
      );
      if (!owners?.n) throw new HttpError(409, 'last_owner');

      if (user.auth_subject) {
        await db.query('UPDATE auth."user" SET name = $2, "updatedAt" = now() WHERE id = $1',
          [user.auth_subject, `${input.firstName} ${input.lastName}`]);
        if (!input.isActive) await db.query('DELETE FROM auth.session WHERE "userId" = $1', [user.auth_subject]);
      }
      if (!input.isActive) {
        await db.query('UPDATE platform.password_link SET used_at = now() WHERE user_id = $1 AND used_at IS NULL', [req.params.id]);
      }
      await audit(db, staff, req.params.id, 'update', input);
      return { ok: true };
    });
  });

  // invite link if they never set a password, otherwise a password-reset link
  app.post<{ Params: { id: string } }>('/api/admin/users/:id/link', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      await guardDemo(db, req.params.id);
      await guardOwners(db, staff, [], req.params.id);
      const { rows: [user] } = await db.query<{ auth_subject: string | null; is_active: boolean }>(
        'SELECT auth_subject, is_active FROM platform.app_user WHERE id = $1', [req.params.id]);
      if (!user) throw new HttpError(404, 'not_found');
      if (!user.is_active) throw new HttpError(409, 'user_inactive');
      const purpose = user.auth_subject ? 'reset' : 'invite';
      await audit(db, staff, req.params.id, 'update', { passwordLink: purpose });
      return issueLink(db, staff, req.params.id, purpose);
    });
  });

  // ---- public: the person who received a link ----

  app.post('/api/password-link', async (req, reply) => {
    const parsed = LinkInput.safeParse(req.body);
    if (!parsed.success) throw new HttpError(410, 'link_invalid');
    const { rows: [link] } = await pool.query<{ purpose: string; email: string; first_name: string }>(
      'SELECT * FROM platform.password_link_lookup($1)', [sha256(parsed.data.token)]);
    if (!link) throw new HttpError(410, 'link_invalid');
    return reply.send({ purpose: link.purpose, email: link.email, firstName: link.first_name });
  });

  // "Forgot password": always the same quick answer, whether or not the email has an account; the work happens
  // after the reply, so neither the answer nor its timing tells anyone which emails exist.
  // shortcut: limited per user (one link per 2 minutes, in SQL), not per IP; put a proxy limit in front if it's abused
  app.post('/api/password-reset', async (req, reply) => {
    const parsed = z.object({ email: z.email().trim().max(200) }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    void emailResetLink(parsed.data.email).catch((err: unknown) => req.log.error({ err }, 'password reset email failed'));
    return { ok: true };
  });

  app.post('/api/password-link/use', async (req, reply) => {
    const parsed = UseLinkInput.safeParse(req.body);
    if (!parsed.success) {
      if (!LinkInput.safeParse(req.body).success) throw new HttpError(410, 'link_invalid');
      return badInput(reply, parsed.error);
    }
    const hash = sha256(parsed.data.token);
    const { rows: [link] } = await pool.query<{ purpose: string; email: string; first_name: string; last_name: string }>(
      'SELECT * FROM platform.password_link_lookup($1)', [hash]);
    if (!link) throw new HttpError(410, 'link_invalid');

    const ctx = await auth.$context;
    const passwordHash = await ctx.password.hash(parsed.data.password);

    if (link.purpose === 'invite') {
      const existing = await ctx.internalAdapter.findUserByEmail(link.email);
      if (existing) throw new HttpError(409, 'email_taken');
      const user = await ctx.internalAdapter.createUser(
        { email: link.email, name: `${link.first_name} ${link.last_name}`, emailVerified: true }, { method: 'email-password' });
      try {
        await ctx.internalAdapter.linkAccount({ userId: user.id, providerId: 'credential', accountId: user.id, password: passwordHash });
        const { rows: [used] } = await pool.query<{ subject: string | null }>(
          'SELECT platform.password_link_use($1, $2) AS subject', [hash, user.id]);
        if (!used?.subject) throw new HttpError(410, 'link_invalid');
      } catch (err) {
        await ctx.internalAdapter.deleteUser(user.id); // no half-made login left behind
        throw err;
      }
    } else {
      const { rows: [used] } = await pool.query<{ subject: string | null }>(
        'SELECT platform.password_link_use($1, NULL) AS subject', [hash]);
      if (!used?.subject) throw new HttpError(410, 'link_invalid');
      await ctx.internalAdapter.updatePassword(used.subject, passwordHash);
      await pool.query('DELETE FROM auth.session WHERE "userId" = $1', [used.subject]); // sign out everywhere
    }
    return { email: link.email };
  });
}
