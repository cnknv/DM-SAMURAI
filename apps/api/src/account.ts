// SPDX-License-Identifier: AGPL-3.0-or-later
// "My account": the signed-in user's own name. Password changes go through Better Auth
// (POST /api/auth/change-password), which checks the current password and is rate-limited.
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { pool } from './db.js';
import { HttpError, isDemoAccount, requireSession } from './tenant.js';
import { badInput } from './validate.js';

const ProfileInput = z.object({
  firstName: z.string().trim().min(1).max(100),
  lastName: z.string().trim().min(1).max(100),
});

export function registerAccountRoutes(app: FastifyInstance) {
  app.get('/api/me/profile', async (req) => {
    const session = await requireSession(req);
    const { rows } = await pool.query<{ first_name: string; last_name: string; email: string }>(
      'SELECT * FROM platform.my_profile($1)', [session.user.id]);
    const p = rows[0];
    if (!p) throw new HttpError(404, 'not_found');
    return { firstName: p.first_name, lastName: p.last_name, email: p.email };
  });

  app.post('/api/me/profile', async (req, reply) => {
    const session = await requireSession(req);
    if (isDemoAccount(session.user.email)) throw new HttpError(403, 'demo_account');
    const parsed = ProfileInput.safeParse(req.body);
    if (!parsed.success) {
      return badInput(reply, parsed.error);
    }
    const { firstName, lastName } = parsed.data;
    // our row and Better Auth's display name change together or not at all
    const client = await pool.connect();
    try {
      await client.query('BEGIN');
      const { rowCount } = await client.query('SELECT 1 FROM platform.update_my_name($1, $2, $3) AS ok WHERE ok',
        [session.user.id, firstName, lastName]);
      if (!rowCount) throw new HttpError(404, 'not_found');
      await client.query('UPDATE auth."user" SET name = $2, "updatedAt" = now() WHERE id = $1',
        [session.user.id, `${firstName} ${lastName}`]);
      await client.query('COMMIT');
    } catch (err) {
      await client.query('ROLLBACK');
      throw err;
    } finally {
      client.release();
    }
    return { firstName, lastName };
  });
}
