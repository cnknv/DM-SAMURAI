// SPDX-License-Identifier: AGPL-3.0-or-later
// Rooftop (owners): the selected dealership's details and the defaults new deals start with.
// Admin → Rooftops (owners): every rooftop in the dealer group, and adding one.
// Changing them never touches existing deals: each deal keeps its own doc fee and tax rate.
import { money } from '@dmsamurai/shared/money';
import { toE164 } from '@dmsamurai/shared/phone';
import { US_STATES, US_TIME_ZONES } from '@dmsamurai/shared/us';
import type { FastifyInstance } from 'fastify';
import { sql } from 'kysely';
import { z } from 'zod';
import { kysely } from './kysely.js';
import { HttpError, inDealership, type Staff } from './tenant.js';
import { amount, badInput, calendarDate } from './validate.js';

export function requireOwner(staff: Staff) {
  if (!staff.roles.includes('owner')) throw new HttpError(403, 'owners_only');
}

/** Owner or dealer admin: rooftop settings, paperwork, users. Not integrations or adding rooftops. */
export function requireAdmin(staff: Staff) {
  if (!staff.roles.includes('owner') && !staff.roles.includes('admin')) throw new HttpError(403, 'admins_only');
}

const optionalText = (max: number) => z.string().trim().max(max).transform((v) => v || null);

const RooftopInput = z.object({
  name: z.string().trim().min(1).max(100),
  legalName: optionalText(150),
  addressLine1: optionalText(100),
  addressLine2: optionalText(100),
  city: optionalText(50),
  state: z.enum(Object.keys(US_STATES) as [string, ...string[]]),
  postalCode: z.string().trim().refine((v) => !v || /^\d{5}(-\d{4})?$/.test(v), 'a ZIP code like 78701').transform((v) => v || null),
  phone: z.string().trim().max(30).transform((v, ctx) => {
    if (!v) return null;
    const e164 = toE164(v);
    if (!e164) ctx.addIssue({ code: 'custom', message: 'not a phone number' });
    return e164;
  }),
  dealerLicenseNo: optionalText(50),
  dealerLicenseExpires: calendarDate.nullable(),
  taxId: z.string().trim().refine((v) => !v || /^\d{2}-?\d{7}$/.test(v), 'an EIN like 12-3456789').transform((v) => v || null),
  timezone: z.enum(Object.keys(US_TIME_ZONES) as [string, ...string[]]),
  defaultDocFee: amount('99999.99'),
  salesTaxRate: amount('25', 4),
  tempTagDays: z.coerce.number().int('whole days').min(1, 'at least 1 day').max(365, 'at most 365 days').optional(), // left out: unchanged
  sellsCars: z.boolean().optional(),   // left out: unchanged
  hasService: z.boolean().optional(),
});

// "250.00" (stored) and "250" (typed) are the same amount
const NUM = /^\d+(\.\d+)?$/;
const same = (a: unknown, b: unknown) => {
  const x = String(a ?? '');
  const y = String(b ?? '');
  return x === y || (NUM.test(x) && NUM.test(y) && money(x).eq(money(y)));
};

const COLUMNS = {
  name: 'name', legalName: 'legal_name', addressLine1: 'address_line1', addressLine2: 'address_line2', city: 'city',
  state: 'state', postalCode: 'postal_code', phone: 'phone', dealerLicenseNo: 'dealer_license_no',
  dealerLicenseExpires: 'dealer_license_expires', taxId: 'tax_id', timezone: 'timezone', defaultDocFee: 'default_doc_fee',
  salesTaxRate: 'sales_tax_rate', tempTagDays: 'temp_tag_days', sellsCars: 'sells_cars', hasService: 'has_service',
} as const;

const NewRooftop = z.object({
  name: z.string().trim().min(1).max(100),
  state: z.enum(Object.keys(US_STATES) as [string, ...string[]]),
  timezone: z.enum(Object.keys(US_TIME_ZONES) as [string, ...string[]]),
  defaultDocFee: amount('99999.99'),
  salesTaxRate: amount('25', 4),
});

export function registerRooftopRoutes(app: FastifyInstance) {
  // the group's rooftops (RLS shows the dealerships of the current one's organization)
  app.get('/api/admin/rooftops', (req) =>
    inDealership(req, async (db, staff) => {
      requireOwner(staff);
      return kysely(db).selectFrom('platform.dealership')
        .select(['id', 'name', 'city', 'state', 'phone', 'dealer_license_no', 'dealer_license_expires', 'timezone', 'is_active', 'created_at'])
        .orderBy('name').execute();
    }));

  app.post('/api/admin/rooftops', async (req, reply) => {
    const parsed = NewRooftop.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const { rows: [r] } = await db.query<{ id: string }>(
        'SELECT platform.add_rooftop($1, $2, $3, $4, $5) AS id', [v.name, v.state, v.timezone, v.defaultDocFee, v.salesTaxRate]);
      await kysely(db).insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'dealership', record_id: r!.id,
        action: 'insert', changed_fields: JSON.stringify(v),
      }).execute();
      return { id: r!.id };
    });
  });

  app.get('/api/admin/rooftop', (req) =>
    inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      return kysely(db).selectFrom('platform.dealership')
        .select(['id', 'name', 'legal_name', 'address_line1', 'address_line2', 'city', 'state', 'postal_code', 'phone',
          'dealer_license_no', 'dealer_license_expires', 'tax_id', 'timezone', 'default_doc_fee', 'sales_tax_rate', 'temp_tag_days', 'sells_cars', 'has_service'])
        .where('id', '=', staff.dealershipId).executeTakeFirstOrThrow();
    }));

  app.post('/api/admin/rooftop', async (req, reply) => {
    const parsed = RooftopInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      const k = kysely(db);
      const before = await k.selectFrom('platform.dealership').selectAll().where('id', '=', staff.dealershipId).executeTakeFirstOrThrow();
      const row = Object.fromEntries(Object.entries(COLUMNS).map(([key, col]) => [col, v[key as keyof typeof COLUMNS]]));
      row.sells_cars = v.sellsCars ?? before.sells_cars;
      row.has_service = v.hasService ?? before.has_service;
      row.temp_tag_days = v.tempTagDays ?? before.temp_tag_days;
      if (!row.sells_cars && !row.has_service) {
        throw new HttpError(400, 'invalid_input', [{ path: 'hasService', message: 'turn on sales, service or both' }]);
      }
      // the audit log keeps what changed, old → new
      const changed = Object.fromEntries(Object.entries(row)
        .filter(([col, val]) => !same(before[col as keyof typeof before], val))
        .map(([col, val]) => [col, { from: before[col as keyof typeof before] ?? null, to: val }]));
      if (!Object.keys(changed).length) return { ok: true };
      await k.updateTable('platform.dealership').set({ ...row, updated_at: sql`now()` }).where('id', '=', staff.dealershipId).execute();
      await k.insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'dealership', record_id: staff.dealershipId,
        action: 'update', changed_fields: JSON.stringify(changed),
      }).execute();
      return { ok: true };
    });
  });
}
