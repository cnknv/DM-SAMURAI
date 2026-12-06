// SPDX-License-Identifier: AGPL-3.0-or-later
// Customers: search, add, view, edit. Everyone at the rooftop works with customers (sales adds them
// at the desk). Phone numbers are stored in E.164. No SSN / DOB here: those live encrypted on the
// credit application (CLAUDE.md rule 4).
import { toE164 } from '@dmsamurai/shared/phone';
import { US_STATES } from '@dmsamurai/shared/us';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import type { DB } from '@dmsamurai/shared/db-types';
import { z } from 'zod';
import { kysely } from './kysely.js';
import { HttpError, inDealership } from './tenant.js';
import { badInput } from './validate.js';

const UUID = z.guid();
const text = (max: number) => z.string().trim().max(max);
const optionalText = (max: number) => text(max).transform((v) => v || null).nullable().optional();

const ListQuery = z.object({
  q: z.string().trim().max(100).optional(),
  page: z.coerce.number().int().min(1).max(10_000).default(1),
  pageSize: z.coerce.number().int().min(5).max(100).default(25),
});

export const CustomerInput = z.object({
  customerType: z.enum(['individual', 'business']).default('individual'),
  firstName: optionalText(50),
  middleName: optionalText(50),
  lastName: optionalText(50),
  suffix: optionalText(10),
  businessName: optionalText(100),
  phone: z.string().trim().max(30).default('')
    .transform((v, ctx) => {
      if (!v) return null;
      const e164 = toE164(v);
      if (!e164) ctx.addIssue({ code: 'custom', message: 'not a phone number' });
      return e164;
    }),
  phoneType: z.enum(['mobile', 'home', 'work']).default('mobile'),
  email: z.union([z.literal(''), z.email('not an email address').max(200)]).default('').transform((v) => v.toLowerCase() || null),
  address: z.object({
    line1: text(100).min(1),
    line2: optionalText(100),
    city: text(50).min(1),
    state: z.enum(Object.keys(US_STATES) as [string, ...string[]]),
    postalCode: z.string().trim().regex(/^\d{5}(-\d{4})?$/, 'a ZIP code like 78701'),
    county: optionalText(50),
  }).nullable().default(null),
  preferredLanguage: z.enum(['en', 'es']).default('en'),
  doNotContact: z.boolean().default(false),
}).superRefine((v, ctx) => {
  if (v.customerType === 'individual') {
    if (!v.firstName) ctx.addIssue({ code: 'custom', path: ['firstName'], message: 'required' });
    if (!v.lastName) ctx.addIssue({ code: 'custom', path: ['lastName'], message: 'required' });
  } else if (!v.businessName) {
    ctx.addIssue({ code: 'custom', path: ['businessName'], message: 'required' });
  }
});
type CustomerData = z.infer<typeof CustomerInput>;

const columns = (v: CustomerData) => ({
  customer_type: v.customerType,
  first_name: v.firstName ?? null, middle_name: v.middleName ?? null, last_name: v.lastName ?? null, suffix: v.suffix ?? null,
  business_name: v.customerType === 'business' ? v.businessName ?? null : null,
  preferred_language: v.preferredLanguage, do_not_contact: v.doNotContact,
});

/** The primary phone, email and home address: replaced as a set from the form. */
async function saveContact(k: Kysely<DB>, customerId: string, v: CustomerData) {
  await k.deleteFrom('master.customer_contact_point').where('customer_id', '=', customerId).where('is_primary', '=', true).execute();
  const points = [
    ...(v.phone ? [{ customer_id: customerId, channel: v.phoneType, value: v.phone, is_primary: true }] : []),
    ...(v.email ? [{ customer_id: customerId, channel: 'email', value: v.email, is_primary: true }] : []),
  ];
  if (points.length) await k.insertInto('master.customer_contact_point').values(points).execute();
  await k.deleteFrom('master.customer_address').where('customer_id', '=', customerId).where('is_primary', '=', true).execute();
  if (v.address) {
    const a = v.address;
    await k.insertInto('master.customer_address').values({
      customer_id: customerId, address_type: 'home', is_primary: true, line1: a.line1, line2: a.line2 ?? null,
      city: a.city, state: a.state, postal_code: a.postalCode, county: a.county ?? null,
    }).execute();
  }
}

export async function createCustomer(k: Kysely<DB>, dealershipId: string, v: CustomerData) {
  const { rows: [n] } = await sql<{ n: string }>`SELECT platform.next_document_number('customer')::text AS n`.execute(k);
  const { id } = await k.insertInto('master.customer').values({
    dealership_id: dealershipId, customer_number: `C${n!.n}`, source: 'walk_in', ...columns(v),
  }).returning('id').executeTakeFirstOrThrow();
  await saveContact(k, id, v);
  return { id, customerNumber: `C${n!.n}` };
}

export function registerCustomerRoutes(app: FastifyInstance) {
  app.get('/api/customers', async (req, reply) => {
    const parsed = ListQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { q, page, pageSize } = parsed.data;
    return inDealership(req, async (db) => {
      const k = kysely(db);
      let query = k.selectFrom('master.v_customer_list');
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, '\\$&')}%`;
        const digits = q.replace(/\D/g, '');
        query = query.where((w) => w.or([
          w('display_name', 'ilike', like), w('email', 'ilike', like), w('customer_number', 'ilike', q),
          ...(digits.length >= 4 ? [w('phone', 'like', `%${digits}%`)] : []),
        ]));
      }
      const [rows, count] = await Promise.all([
        query.selectAll().orderBy('created_at', 'desc').limit(pageSize).offset((page - 1) * pageSize).execute(),
        query.select((s) => s.fn.countAll<string>().as('n')).executeTakeFirstOrThrow(),
      ]);
      return { rows, total: Number(count.n), page, pageSize };
    });
  });

  app.get<{ Params: { id: string } }>('/api/customers/:id', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db) => {
      const k = kysely(db);
      const customer = await k.selectFrom('master.customer').selectAll().where('id', '=', req.params.id).executeTakeFirst();
      if (!customer) throw new HttpError(404, 'not_found');
      const [points, address, deals] = await Promise.all([
        k.selectFrom('master.customer_contact_point').select(['channel', 'value']).where('customer_id', '=', customer.id)
          .where('is_primary', '=', true).execute(),
        k.selectFrom('master.customer_address').selectAll().where('customer_id', '=', customer.id).where('is_primary', '=', true)
          .executeTakeFirst(),
        k.selectFrom('sales.v_deal_list').select(['id', 'deal_number', 'deal_type', 'status', 'contract_date', 'stock_number',
          'model_year', 'make', 'model', 'trim', 'selling_price']).where('buyer_id', '=', customer.id).orderBy('created_at', 'desc').execute(),
      ]);
      const phone = points.find((p) => p.channel !== 'email');
      return {
        customer, phone: phone?.value ?? null, phoneType: phone?.channel ?? 'mobile',
        email: points.find((p) => p.channel === 'email')?.value ?? null, address: address ?? null, deals,
      };
    });
  });

  app.post('/api/customers', async (req, reply) => {
    const parsed = CustomerInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, (db, staff) => createCustomer(kysely(db), staff.dealershipId, parsed.data));
  });

  app.post<{ Params: { id: string } }>('/api/customers/:id', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = CustomerInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db) => {
      const k = kysely(db);
      const res = await k.updateTable('master.customer').set({ ...columns(parsed.data), updated_at: sql`now()` })
        .where('id', '=', req.params.id).executeTakeFirst();
      if (!res.numUpdatedRows) throw new HttpError(404, 'not_found');
      await saveContact(k, req.params.id, parsed.data);
      return { ok: true };
    });
  });
}
