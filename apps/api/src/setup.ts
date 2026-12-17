// SPDX-License-Identifier: AGPL-3.0-or-later
// First-run wizard API. Works only while no owner exists; afterwards every /setup route is a 404.
import { US_STATES, US_TIME_ZONES } from '@dmsamurai/shared/us';
import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import { auth, MIN_PASSWORD_LENGTH } from './auth.js';
import { pool } from './db.js';
import { loadDemoData } from './demo.js';
import { loadDemoLoans } from './demo-loans.js';
import { HttpError } from './tenant.js';
import { amount, badInput } from './validate.js';

export async function setupNeeded(): Promise<boolean> {
  const { rows } = await pool.query<{ needed: boolean }>('SELECT platform.setup_needed() AS needed');
  return rows[0]!.needed;
}

const SetupInput = z.object({
  owner: z.object({
    firstName: z.string().trim().min(1).max(100),
    lastName: z.string().trim().min(1).max(100),
    email: z.email().trim().toLowerCase(),
    password: z.string().min(MIN_PASSWORD_LENGTH).max(200),
  }),
  dealership: z.object({
    name: z.string().trim().min(1).max(200),
    state: z.string().refine((v) => Object.hasOwn(US_STATES, v), 'unknown state'),
    timezone: z.string().refine((v) => Object.hasOwn(US_TIME_ZONES, v), 'unknown time zone'),
    defaultDocFee: amount('99999.99', 2),
    salesTaxRate: amount('25', 4), // percent
  }),
  demoData: z.boolean().default(false), // fill the new rooftop with the demo lot (see demo.ts)
});

export function registerSetupRoutes(app: FastifyInstance) {
  app.get('/api/setup', async () => {
    if (!(await setupNeeded())) throw new HttpError(404, 'not_found');
    return { needed: true };
  });

  app.post('/api/setup', async (req, reply) => {
    if (!(await setupNeeded())) throw new HttpError(404, 'not_found');
    const parsed = SetupInput.safeParse(req.body);
    if (!parsed.success) {
      return badInput(reply, parsed.error);
    }
    const { owner, dealership, demoData } = parsed.data;

    // Public sign-up is off, so create the login through Better Auth's internal adapter.
    const ctx = await auth.$context;
    let dealershipId: string;
    const user = await ctx.internalAdapter.createUser({
      email: owner.email, name: `${owner.firstName} ${owner.lastName}`, emailVerified: true,
    }, { method: 'email-password' });
    try {
      await ctx.internalAdapter.linkAccount({
        userId: user.id, providerId: 'credential', accountId: user.id, password: await ctx.password.hash(owner.password),
      });
      const { rows: [created] } = await pool.query<{ id: string }>('SELECT platform.complete_setup($1, $2, $3, $4, $5, $6, $7, $8, $9) AS id', [
        user.id, owner.email, owner.firstName, owner.lastName,
        dealership.name, dealership.state, dealership.timezone, dealership.defaultDocFee, dealership.salesTaxRate,
      ]);
      dealershipId = created!.id;
    } catch (err) {
      await ctx.internalAdapter.deleteUser(user.id); // don't leave a login with no dealership behind
      if (err instanceof Error && err.message === 'setup_already_done') throw new HttpError(404, 'not_found');
      throw err;
    }
    // setup has succeeded either way; a demo that fails to load leaves an empty, working rooftop
    if (demoData) {
      try {
        await loadDemoData(dealershipId, user.id);
      } catch (err) {
        req.log.error({ err }, 'demo data failed to load');
        return { ok: true, demoData: 'failed' };
      }
      // the loans go through the API, after the seeds are committed; without them the demo still works
      await loadDemoLoans(dealershipId).catch((err: unknown) => req.log.error({ err }, 'demo loans failed to load'));
    }
    return { ok: true, demoData: demoData ? 'loaded' : 'none' };
  });
}
