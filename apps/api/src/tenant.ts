// SPDX-License-Identifier: AGPL-3.0-or-later
// Authorization: the signed-in user (Better Auth) must hold a role at the rooftop the web app
// selected (X-Dealership-Id). Every rooftop request runs in a transaction with app.dealership_id
// set, so row-level security limits it to that rooftop.
import type { FastifyRequest } from 'fastify';
import { fromNodeHeaders } from 'better-auth/node';
import type pg from 'pg';
import { auth } from './auth.js';
import { pool } from './db.js';

export class HttpError extends Error {
  constructor(public status: number, public code: string, public issues?: { path: string; message: string }[]) {
    super(code);
  }
}

export interface Staff {
  appUserId: string;
  dealershipId: string;
  roles: string[];
}

/**
 * The shared login on a public demo server (DS_DEMO_EMAIL, unset everywhere else). Anyone may sign in with it, so it
 * skips two-factor and can't change its own password, two-factor, name or roles. Created by `cli.js create-demo-user`.
 */
export function isDemoAccount(email: string | null | undefined): boolean {
  const demo = process.env.DS_DEMO_EMAIL?.trim().toLowerCase();
  return !!demo && email?.trim().toLowerCase() === demo;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export async function requireSession(req: FastifyRequest) {
  const session = await auth.api.getSession({ headers: fromNodeHeaders(req.headers) });
  if (!session) throw new HttpError(401, 'not_signed_in');
  return session;
}

export async function inDealership<T>(
  req: FastifyRequest,
  fn: (db: pg.PoolClient, staff: Staff) => Promise<T>,
): Promise<T> {
  const session = await requireSession(req);
  // <img> tags can't send headers, so a GET may name the rooftop in ?dealership= instead
  const query = req.method === 'GET' ? (req.query as { dealership?: unknown } | undefined)?.dealership : undefined;
  const dealershipId = req.headers['x-dealership-id'] ?? query;
  if (typeof dealershipId !== 'string' || !UUID.test(dealershipId)) throw new HttpError(400, 'dealership_required');

  const db = await pool.connect();
  try {
    await db.query('BEGIN');
    await db.query("SELECT set_config('app.dealership_id', $1, true)", [dealershipId]); // = SET LOCAL
    const { rows } = await db.query<{ id: string; roles: string[]; needs_two_factor: boolean }>(
      `SELECT u.id, array_agg(r.code) AS roles, bool_or(r.requires_two_factor) AS needs_two_factor
         FROM platform.app_user u
         JOIN platform.user_role ur ON ur.user_id = u.id AND ur.dealership_id = $2
         JOIN platform.role r ON r.id = ur.role_id
        WHERE u.auth_subject = $1 AND u.is_active
        GROUP BY u.id`,
      [session.user.id, dealershipId],
    );
    const me = rows[0];
    if (!me) throw new HttpError(403, 'no_access_to_dealership');
    if (me.needs_two_factor && !session.user.twoFactorEnabled && !isDemoAccount(session.user.email)) throw new HttpError(403, 'two_factor_required');

    await db.query("SELECT set_config('app.user_id', $1, true)", [me.id]); // who changed what (price history, audit)
    // a dealer admin can do everything a manager can (plus the admin screens it is checked for by name)
    const roles = me.roles.includes('admin') ? [...new Set([...me.roles, 'manager'])] : me.roles;
    const result = await fn(db, { appUserId: me.id, dealershipId, roles });
    await db.query('COMMIT');
    return result;
  } catch (err) {
    await db.query('ROLLBACK');
    throw err;
  } finally {
    db.release();
  }
}

/**
 * Public pages (no one signed in) that act for one rooftop: the same transaction and app.dealership_id as
 * inDealership, so row-level security still applies. The caller has checked the rooftop takes such requests.
 */
export async function asRooftop<T>(dealershipId: string, fn: (db: pg.PoolClient) => Promise<T>): Promise<T> {
  const db = await pool.connect();
  try {
    await db.query('BEGIN');
    await db.query("SELECT set_config('app.dealership_id', $1, true)", [dealershipId]);
    const result = await fn(db);
    await db.query('COMMIT');
    return result;
  } catch (err) {
    await db.query('ROLLBACK');
    throw err;
  } finally {
    db.release();
  }
}
