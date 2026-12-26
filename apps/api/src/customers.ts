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
import { TemplateError } from '@dmsamurai/shared/comm';
import { autoChannels, NOTICE_CHANNELS, notifyVisit, sentReport, VISIT_NOTICES, type NoticeChannel, type VisitNotice } from '@dmsamurai/shared/notify';
import { settingsRow } from '@dmsamurai/shared/send';
import { recentMessages } from './comm.js';
import { kysely } from './kysely.js';
import { HttpError, inDealership, type Staff } from './tenant.js';
import { badInput } from './validate.js';

const UUID = z.guid();
const text = (max: number) => z.string().trim().max(max);
const optionalText = (max: number) => text(max).transform((v) => v || null).nullable().optional();

const ListQuery = z.object({
  kind: z.enum(['customer', 'lead']).optional(),   // none: everyone (the deal desk's buyer search)
  customerKind: z.enum(['sales', 'service', 'both']).optional(), // customers who bought, who came to the shop, or both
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

/** The primary phone, email and home address: replaced as a set from the form. A phone or email already on another
 *  lead or customer at this rooftop is refused (400, on that field). */
async function saveContact(k: Kysely<DB>, customerId: string, v: CustomerData) {
  // one save at a time per rooftop, so two people can't add the same number at the same moment
  await sql`SELECT pg_advisory_xact_lock(hashtext('contact:' || current_setting('app.dealership_id')))`.execute(k);
  const { rows: taken } = await sql<{ field: 'phone' | 'email'; number: string; name: string }>`
    SELECT CASE WHEN cp.channel = 'email' THEN 'email' ELSE 'phone' END AS field, c.customer_number AS number,
           coalesce(c.business_name, concat_ws(' ', c.first_name, c.last_name)) AS name
      FROM master.customer_contact_point cp JOIN master.customer c ON c.id = cp.customer_id
     WHERE cp.customer_id <> ${customerId}
       AND ((cp.channel <> 'email' AND cp.value = ${v.phone}) OR (cp.channel = 'email' AND lower(cp.value) = ${v.email}))`.execute(k);
  if (taken.length) {
    throw new HttpError(400, 'invalid_input', [...new Map(taken.map((t) => [t.field, t])).values()]
      .map((t) => ({ path: t.field, message: `already used by ${t.name} (${t.number})` })));
  }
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
    const { kind, customerKind, q, page, pageSize } = parsed.data;
    return inDealership(req, async (db) => {
      const k = kysely(db);
      let query = k.selectFrom('master.v_customer_list as v')
        .leftJoin('sales.lead as sl', 'sl.id', 'v.lead_id').leftJoin('platform.app_user as au', 'au.id', 'sl.assigned_user_id');
      if (kind) query = query.where('v.is_customer', '=', kind === 'customer');
      if (customerKind) query = query.where('v.customer_kind', '=', customerKind);
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, '\\$&')}%`;
        const digits = q.replace(/\D/g, '');
        query = query.where((w) => w.or([
          w('v.display_name', 'ilike', like), w('v.email', 'ilike', like), w('v.customer_number', 'ilike', q),
          ...(digits.length >= 4 ? [w('v.phone', 'like', `%${digits}%`)] : []),
        ]));
      }
      const [rows, count] = await Promise.all([
        query.selectAll('v').select(sql<string | null>`au.first_name || ' ' || au.last_name`.as('salesperson'))
          .orderBy('v.created_at', 'desc').limit(pageSize).offset((page - 1) * pageSize).execute(),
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
      const [points, address, deals, lead, kind, reach, messages, settings, rooftop] = await Promise.all([
        k.selectFrom('master.customer_contact_point').select(['channel', 'value']).where('customer_id', '=', customer.id)
          .where('is_primary', '=', true).execute(),
        k.selectFrom('master.customer_address').selectAll().where('customer_id', '=', customer.id).where('is_primary', '=', true)
          .executeTakeFirst(),
        k.selectFrom('sales.v_deal_list').select(['id', 'deal_number', 'deal_type', 'status', 'contract_date', 'stock_number',
          'model_year', 'make', 'model', 'trim', 'selling_price']).where('buyer_id', '=', customer.id).orderBy('created_at', 'desc').execute(),
        latestLead(k, customer.id),
        k.selectFrom('master.v_customer_list').select(['is_customer', 'interested_in', 'customer_kind']).where('id', '=', customer.id).executeTakeFirst(),
        k.selectFrom('master.customer_contact_point').select('channel').where('customer_id', '=', customer.id)
          .where('channel', 'in', ['mobile', 'email']).execute(),
        // texts and emails about their showroom visits
        visitMessages(k, customer.id),
        settingsRow(k, customer.dealership_id),
        k.selectFrom('platform.dealership').select('phone').where('id', '=', customer.dealership_id).executeTakeFirstOrThrow(),
      ]);
      const phone = points.find((p) => p.channel !== 'email');
      return {
        customer, phone: phone?.value ?? null, phoneType: phone?.channel ?? 'mobile',
        email: points.find((p) => p.channel === 'email')?.value ?? null, address: address ?? null, deals,
        isCustomer: !!kind?.is_customer, customerKind: kind?.customer_kind ?? null, lead: lead ? { ...lead, interested_in: kind?.interested_in ?? null } : null,
        interests: lead ? await interestsOf(k, lead.id) : [],
        notify: {
          messages,
          reachable: { sms: reach.some((c) => c.channel === 'mobile'), email: reach.some((c) => c.channel === 'email') },
          doNotContact: customer.do_not_contact,
          channelsOn: { sms: settings.sms_enabled, email: settings.email_enabled },
          rooftopPhone: !!rooftop.phone, // every visit text and email gives it
        },
        salesperson: lead?.assigned_user_id
          ? (await k.selectFrom('platform.app_user').select(['id', sql<string>`first_name || ' ' || last_name`.as('name')])
            .where('id', '=', lead.assigned_user_id).executeTakeFirst()) ?? null
          : null,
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

  // a new lead: the person and what they're interested in, in one go
  app.post('/api/leads', async (req, reply) => {
    const parsed = z.object({ customer: CustomerInput, lead: LeadInput }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { customer, lead } = parsed.data;
    return inDealership(req, async (db, staff) => {
      const k = kysely(db);
      await checkUnit(k, lead.inventoryUnitId);
      const created = await createCustomer(k, staff.dealershipId, customer);
      await k.updateTable('master.customer').set({ source: lead.source }).where('id', '=', created.id).execute();
      const { id: leadId } = await k.insertInto('sales.lead').values({
        dealership_id: staff.dealershipId, customer_id: created.id, source: lead.source,
        wants_financing: lead.wantsFinancing ?? null, assigned_user_id: staff.appUserId,
        appointment_at: lead.appointmentAt ?? null, status: lead.appointmentAt ? 'appointment' : 'new',
      }).returning('id').executeTakeFirstOrThrow();
      if (lead.inventoryUnitId) await addInterest(k, staff, leadId, lead.inventoryUnitId);
      if (lead.appointmentAt) await confirmVisit(k, staff, leadId, (m) => req.log.warn(m));
      return created;
    });
  });

  // move a person's lead along: contacted, visit scheduled, visited (→ customer), lost. Starts one if they have none.
  app.post<{ Params: { id: string } }>('/api/customers/:id/lead', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = LeadUpdate.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const person = await k.selectFrom('master.customer').select('id').where('id', '=', req.params.id).executeTakeFirst();
      if (!person) throw new HttpError(404, 'not_found');
      const set = {
        status: v.status,
        ...(v.appointmentAt !== undefined && { appointment_at: v.appointmentAt }),
        lost_reason: v.status === 'lost' ? v.lostReason ?? null : null,
      };
      const open = await latestLead(k, person.id);
      let leadId: string;
      if (open && open.status !== 'sold') {
        await k.updateTable('sales.lead').set({
          ...set, first_response_at: open.first_response_at ?? (v.status === 'new' ? null : sql`now()`),
        }).where('id', '=', open.id).execute();
        leadId = open.id;
      } else {
        leadId = (await k.insertInto('sales.lead').values({
          dealership_id: staff.dealershipId, customer_id: person.id, source: 'walk_in', assigned_user_id: staff.appUserId, ...set,
        }).returning('id').executeTakeFirstOrThrow()).id;
      }
      // a visit scheduled or moved: confirm it (the same time again sends nothing)
      const moved = v.status === 'appointment' && v.appointmentAt
        && (open?.status !== 'appointment' || open.appointment_at?.getTime() !== v.appointmentAt.getTime());
      if (moved) await confirmVisit(k, staff, leadId, (m) => req.log.warn(m));
      return { ok: true };
    });
  });

  // just the person's visit texts and emails: the page re-checks them while some are still going out
  app.get<{ Params: { id: string } }>('/api/customers/:id/messages', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db) => ({ messages: await visitMessages(kysely(db), req.params.id) }));
  });

  // "send now": a visit confirmation or reminder for the person's scheduled showroom visit, on the channels staff tick
  app.post<{ Params: { id: string } }>('/api/customers/:id/notify', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = z.object({
      notice: z.enum(VISIT_NOTICES as [VisitNotice, ...VisitNotice[]]),
      channels: z.array(z.enum(NOTICE_CHANNELS as [NoticeChannel, ...NoticeChannel[]])).min(1).default(NOTICE_CHANNELS),
    }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const person = await k.selectFrom('master.customer').select(['id', 'do_not_contact']).where('id', '=', req.params.id).executeTakeFirst();
      if (!person) throw new HttpError(404, 'not_found');
      if (person.do_not_contact) throw new HttpError(409, 'do_not_contact');
      const lead = await latestLead(k, person.id);
      if (!lead || lead.status !== 'appointment' || !lead.appointment_at) throw new HttpError(409, 'no_visit');
      if (lead.appointment_at.getTime() < Date.now()) throw new HttpError(409, 'visit_passed');
      const channels = [...new Set(parsed.data.channels)];
      try {
        const sent = await notifyVisit(k, staff.dealershipId, lead.id, parsed.data.notice, { channels, sentBy: staff.appUserId });
        return { sent: sentReport(channels, sent) };
      } catch (err) {
        if (err instanceof TemplateError) return reply.code(409).send({ error: 'template_incomplete', missing: /\{\{([\w.]+)\}\}/.exec(err.message)?.[1] ?? null });
        throw err;
      }
    });
  });

  // who works the lead (anyone with a role at this rooftop)
  app.post<{ Params: { id: string } }>('/api/customers/:id/lead/assign', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = z.object({ userId: UUID.nullable() }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const lead = await latestLead(k, req.params.id);
      if (!lead) throw new HttpError(404, 'no_lead');
      const userId = parsed.data.userId;
      if (userId && !(await k.selectFrom('platform.user_role').select('user_id').where('user_id', '=', userId)
        .where('dealership_id', '=', staff.dealershipId).executeTakeFirst())) throw new HttpError(400, 'not_staff_here');
      await k.updateTable('sales.lead').set({ assigned_user_id: userId }).where('id', '=', lead.id).execute();
      return { ok: true };
    });
  });

  // fix where a lead came from
  app.post<{ Params: { id: string } }>('/api/customers/:id/lead/source', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = z.object({ source: z.enum(LEAD_SOURCES) }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db) => {
      const k = kysely(db);
      const lead = await latestLead(k, req.params.id);
      if (!lead) throw new HttpError(404, 'no_lead');
      await k.updateTable('sales.lead').set({ source: parsed.data.source }).where('id', '=', lead.id).execute();
      return { ok: true };
    });
  });

  // this rooftop's active staff, for pickers (names only)
  app.get('/api/staff', (req) =>
    inDealership(req, (db, staff) => kysely(db).selectFrom('platform.app_user as u')
      .select(['u.id', sql<string>`u.first_name || ' ' || u.last_name`.as('name')])
      .where('u.is_active', '=', true)
      .where((w) => w.exists(w.selectFrom('platform.user_role as r').select('r.user_id').whereRef('r.user_id', '=', 'u.id')
        .where('r.dealership_id', '=', staff.dealershipId)))
      .orderBy('u.first_name').execute()));

  // cars a person is interested in: on their latest lead, which is started if they have none
  app.post<{ Params: { id: string } }>('/api/customers/:id/interests', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = z.object({ inventoryUnitId: UUID }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const person = await k.selectFrom('master.customer').select('id').where('id', '=', req.params.id).executeTakeFirst();
      if (!person) throw new HttpError(404, 'not_found');
      const lead = await latestLead(k, person.id)
        ?? await k.insertInto('sales.lead').values({ dealership_id: staff.dealershipId, customer_id: person.id, source: 'walk_in',
          assigned_user_id: staff.appUserId }).returning(['id']).executeTakeFirstOrThrow();
      await addInterest(k, staff, lead.id, parsed.data.inventoryUnitId);
      return { ok: true };
    });
  });

  app.post<{ Params: { id: string; unitId: string } }>('/api/customers/:id/interests/:unitId/delete', (req) => {
    if (!UUID.safeParse(req.params.id).success || !UUID.safeParse(req.params.unitId).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db) => {
      const k = kysely(db);
      await k.deleteFrom('sales.lead_interest').where('inventory_unit_id', '=', req.params.unitId)
        .where('lead_id', 'in', k.selectFrom('sales.lead').select('id').where('customer_id', '=', req.params.id)).execute();
      return { ok: true };
    });
  });

  // the people interested in a car, newest first (a car page's "Interested leads")
  app.get<{ Params: { id: string } }>('/api/inventory/:id/interested', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db) => {
      const k = kysely(db);
      const rows = await k.selectFrom('sales.lead_interest as li')
        .innerJoin('sales.lead as l', 'l.id', 'li.lead_id')
        .innerJoin('master.v_customer_list as c', 'c.id', 'l.customer_id')
        .select(['c.id', 'c.display_name', 'c.phone', 'c.email', 'c.is_customer', 'l.status as lead_status', 'l.appointment_at',
          'li.created_at as added_at',
          sql<string | null>`(SELECT d.status FROM sales.deal d WHERE d.inventory_unit_id = li.inventory_unit_id AND d.buyer_id = c.id
                               AND d.status NOT IN ('cancelled', 'unwound') LIMIT 1)`.as('deal_status')])
        .where('li.inventory_unit_id', '=', req.params.id).orderBy('li.created_at', 'desc').execute();
      return { rows };
    });
  });
}

/** Links a car to a lead (once; adding it again is a no-op). */
export async function addInterest(k: Kysely<DB>, staff: Staff, leadId: string, unitId: string) {
  await checkUnit(k, unitId);
  await k.insertInto('sales.lead_interest').values({ lead_id: leadId, inventory_unit_id: unitId, dealership_id: staff.dealershipId,
    added_by: staff.appUserId }).onConflict((oc) => oc.columns(['lead_id', 'inventory_unit_id']).doNothing()).execute();
}

/** A lead's cars, newest first, with what the screens show of each. */
const interestsOf = (k: Kysely<DB>, leadId: string) =>
  k.selectFrom('sales.lead_interest as li').innerJoin('sales.v_inventory_list as u', 'u.id', 'li.inventory_unit_id')
    .innerJoin('sales.lead as l', 'l.id', 'li.lead_id')
    .select(['u.id', 'u.stock_number', 'u.model_year', 'u.make', 'u.model', 'u.trim', 'u.list_price', 'u.status', 'li.created_at as added_at',
      // the car's live deal, and whether it's this person's: "on a deal with someone else" / "sold to someone else"
      sql<string | null>`(SELECT d.status FROM sales.deal d WHERE d.inventory_unit_id = u.id AND d.status NOT IN ('cancelled', 'unwound') LIMIT 1)`.as('deal_status'),
      sql<boolean>`EXISTS (SELECT 1 FROM sales.deal d WHERE d.inventory_unit_id = u.id AND d.status NOT IN ('cancelled', 'unwound') AND d.buyer_id = l.customer_id)`.as('their_deal')])
    .where('li.lead_id', '=', leadId).orderBy('li.created_at', 'desc').execute();

export const LEAD_SOURCES = ['walk_in', 'phone', 'website', 'facebook', 'cars_com', 'cargurus', 'autotrader', 'referral', 'other'] as const;
const when = z.iso.datetime({ offset: true }).transform((v) => new Date(v)).nullable().optional();
const LeadInput = z.object({
  source: z.enum(LEAD_SOURCES),
  inventoryUnitId: UUID.nullable().optional(),
  wantsFinancing: z.boolean().nullable().optional(),
  appointmentAt: when,
});
const LeadUpdate = z.object({
  status: z.enum(['new', 'contacted', 'appointment', 'shown', 'lost']),
  appointmentAt: when,
  lostReason: optionalText(200),
}).refine((v) => v.status !== 'appointment' || v.appointmentAt, { path: ['appointmentAt'], message: 'pick the date and time' });

const visitMessages = (k: Kysely<DB>, customerId: string) =>
  recentMessages(k).where('customer_id', '=', customerId).where('related_type', '=', 'lead').execute();

/** Queue the visit confirmation on the channels ticked in Integrations. Never stops the scheduling: a problem is logged. */
async function confirmVisit(k: Kysely<DB>, staff: Staff, leadId: string, warn: (m: string) => void) {
  const channels = autoChannels((await settingsRow(k, staff.dealershipId)).auto_notices, 'appointment_confirmation');
  if (!channels.length) return;
  await sql`SAVEPOINT confirm`.execute(k);
  try {
    await notifyVisit(k, staff.dealershipId, leadId, 'appointment_confirmation', { channels, sentBy: null });
    await sql`RELEASE SAVEPOINT confirm`.execute(k);
  } catch (err) {
    await sql`ROLLBACK TO SAVEPOINT confirm`.execute(k);
    warn(`visit confirmation not queued: ${(err as Error).message}`);
  }
}

/** The person's newest lead (duplicates aside), if any. */
export const latestLead = (k: Kysely<DB>, customerId: string) =>
  k.selectFrom('sales.lead').select(['id', 'status', 'source', 'appointment_at', 'assigned_user_id', 'wants_financing', 'lost_reason',
    'received_at', 'first_response_at']).where('customer_id', '=', customerId).where('status', '<>', 'duplicate')
    .orderBy('received_at', 'desc').limit(1).executeTakeFirst();

/** A car of interest must be one of this rooftop's (row-level security hides the others). */
async function checkUnit(k: Kysely<DB>, unitId: string | null | undefined) {
  if (unitId && !(await k.selectFrom('sales.inventory_unit').select('id').where('id', '=', unitId).executeTakeFirst())) {
    throw new HttpError(400, 'unit_not_found');
  }
}
