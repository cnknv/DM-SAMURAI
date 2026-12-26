// SPDX-License-Identifier: AGPL-3.0-or-later
// Service appointments. The rooftop sets its shop hours and each technician's weekly hours (Rooftop → Service hours);
// service.free_slots() turns those and the appointments already booked into the free start times of a day.
// Staff book, move, confirm, check in, cancel and mark no-shows (CRM → Appointments, beside showroom visits); opening the RO from an
// appointment marks it converted (service.ts). Customers get a text/email with a link to change or cancel
// (/appointment/<token>, signed, see shared/booking.ts), and when the rooftop turns on online booking anyone can book
// at /book/<rooftop id>. A sales lead's showroom visit has the same kind of link (/visit/<token>), handled at the end.
// Times in and out are the rooftop's wall clock, 'YYYY-MM-DDTHH:MM'.
import { appointmentFromToken, appointmentToken, appointmentUrl, bookingUrl, visitFromToken } from '@dmsamurai/shared/booking';
import type { DB } from '@dmsamurai/shared/db-types';
import { autoChannels, notifyServiceAppointment, notifyVisit, type ServiceAppointmentNotice } from '@dmsamurai/shared/notify';
import { settingsRow } from '@dmsamurai/shared/send';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import { z } from 'zod';
import { createCustomer, CustomerInput } from './customers.js';
import { has, outbox, requireRole } from './deals.js';
import { pool } from './db.js';
import { kysely } from './kysely.js';
import { technicians } from './service.js';
import { asRooftop, HttpError, inDealership } from './tenant.js';
import { amount, badInput, calendarDate } from './validate.js';

const WRITERS = ['owner', 'manager', 'service_advisor', 'office'];
const VIEWERS = [...WRITERS, 'technician'];
const BOOKED = ['scheduled', 'confirmed'];          // still coming: can be moved, cancelled, reminded
const STATUSES = ['scheduled', 'confirmed', 'arrived', 'no_show', 'cancelled'] as const; // 'converted' comes from opening the RO
const TRANSPORT = ['waiter', 'drop_off', 'loaner', 'ride'] as const;
const ONLINE_MINUTES = 60;                          // what an online booking reserves; the advisor can change it
const MAX_ONLINE_PER_PHONE_DAY = 3;
const MAX_ONLINE_PER_ROOFTOP_HOUR = 30;

const UUID = z.guid();
const text = (max: number) => z.string().trim().max(max);
const clock = z.string().regex(/^([01]\d|2[0-3]):[0-5]\d$/, 'a time like 08:00');
const localTime = z.string().regex(/^\d{4}-\d{2}-\d{2}T([01]\d|2[0-3]):[0-5]\d$/, 'a date and time');
const hoursText = amount('12', 2).refine((v) => Number(v) >= 0.25, 'at least 0.25 hours');
const weekdays = <T extends z.ZodTypeAny>(row: T) => z.array(row).max(7)
  .refine((rows) => new Set(rows.map((r) => (r as { weekday: number }).weekday)).size === rows.length, 'each day once');
const Day = z.number().int().min(1).max(7);

const ScheduleInput = z.object({
  hours: weekdays(z.object({ weekday: Day, opens: clock, closes: clock }).refine((h) => h.closes > h.opens, { message: 'closes after it opens', path: ['closes'] })),
  technicians: z.array(z.object({
    id: UUID,
    hours: weekdays(z.object({ weekday: Day, starts: clock, ends: clock }).refine((h) => h.ends > h.starts, { message: 'ends after it starts', path: ['ends'] })),
  })).max(100),
  onlineBooking: z.boolean(),
});

const NewAppointment = z.object({
  customerId: UUID.nullable().optional(),
  newCustomer: z.unknown().optional(),          // a CustomerInput, checked below
  vehicleId: UUID.nullable().optional(),
  vehicleDescription: text(100).optional(),     // when the car isn't on file: "2016 Honda Civic, silver"
  startsAt: localTime,
  estimatedHours: hoursText.default('1'),
  technicianId: UUID.nullable().optional(),     // left out: the first technician free then, if any
  concern: text(1000).min(1),
  transport: z.enum(TRANSPORT).nullable().optional(),
  notify: z.boolean().default(true),
});
const AppointmentChange = z.object({
  startsAt: localTime.optional(),
  estimatedHours: hoursText.optional(),
  technicianId: UUID.nullable().optional(),
  concern: text(1000).min(1).optional(),
  transport: z.enum(TRANSPORT).nullable().optional(),
  vehicleDescription: text(100).optional(),
  status: z.enum(STATUSES).optional(),
  notify: z.boolean().default(true),
});
const ListQuery = z.object({ from: calendarDate, to: calendarDate })
  .refine((v) => v.to >= v.from && Date.parse(v.to) - Date.parse(v.from) <= 42 * 86_400_000, { path: ['to'], message: 'up to six weeks after from' });
const SlotQuery = z.object({ date: calendarDate, hours: hoursText.default('1'), skip: UUID.optional() });
const PublicBooking = z.object({
  firstName: text(50).min(1), lastName: text(50).min(1), phone: text(30).min(1),
  email: z.union([z.literal(''), z.email('not an email address').max(200)]).default(''),
  vehicle: text(100).min(1), concern: text(1000).min(1), startsAt: localTime,
});

const notFound = (id: string) => {
  if (!UUID.safeParse(id).success) throw new HttpError(404, 'not_found');
};
const asLocal = (col: string) => sql<string>`to_char(${sql.ref(col)} AT TIME ZONE d.timezone, 'YYYY-MM-DD"T"HH24:MI')`;
const instant = (local: string, dealershipId: string) =>
  sql<Date>`(${local}::timestamp AT TIME ZONE (SELECT timezone FROM platform.dealership WHERE id = ${dealershipId}))`;

/** the technicians free for the whole of [local start, + minutes], or null when the shop has no such start time */
async function freeAt(k: Kysely<DB>, local: string, minutes: number, skip: string | null) {
  const { rows: [r] } = await sql<{ technician_ids: string[] }>`
    SELECT technician_ids FROM service.free_slots(${local.slice(0, 10)}::date, ${minutes}::int, ${skip}::uuid)
     WHERE starts_at = ${local}::timestamp`.execute(k);
  return r?.technician_ids ?? null;
}
const minutesOf = (hours: string) => Math.round(Number(hours) * 60); // hours, not money

async function slots(k: Kysely<DB>, date: string, minutes: number, skip: string | null) {
  const { rows } = await sql<{ starts_at: string; technician_ids: string[] }>`
    SELECT to_char(starts_at, 'YYYY-MM-DD"T"HH24:MI') AS starts_at, technician_ids
      FROM service.free_slots(${date}::date, ${minutes}::int, ${skip}::uuid)`.execute(k);
  return rows.map((r) => ({ startsAt: r.starts_at, time: r.starts_at.slice(11), technicianIds: r.technician_ids }));
}

/** one appointment as the screens show it */
function appointmentQuery(k: Kysely<DB>) {
  return k.selectFrom('service.service_appointment as a').innerJoin('platform.dealership as d', 'd.id', 'a.dealership_id')
    .innerJoin('master.customer as c', 'c.id', 'a.customer_id')
    .leftJoin('master.vehicle as v', 'v.id', 'a.vehicle_id').leftJoin('platform.app_user as u', 'u.id', 'a.technician_id')
    .select(['a.id', 'a.status', 'a.estimated_hours', 'a.concern', 'a.transport', 'a.source', 'a.customer_id', 'a.vehicle_id',
      'a.vehicle_description', 'a.technician_id',
      asLocal('a.scheduled_at').as('starts_at'),
      sql<string>`to_char((a.scheduled_at + coalesce(a.estimated_hours, 1) * interval '1 hour') AT TIME ZONE d.timezone, 'YYYY-MM-DD"T"HH24:MI')`.as('ends_at'),
      sql<string>`CASE WHEN c.customer_type = 'business' THEN c.business_name ELSE concat_ws(' ', c.first_name, c.last_name) END`.as('customer_name'),
      sql<string | null>`(SELECT value FROM master.customer_contact_point p WHERE p.customer_id = c.id AND p.channel <> 'email' ORDER BY p.is_primary DESC, p.id LIMIT 1)`.as('phone'),
      sql<string | null>`(SELECT value FROM master.customer_contact_point p WHERE p.customer_id = c.id AND p.channel = 'email' ORDER BY p.is_primary DESC, p.id LIMIT 1)`.as('email'),
      sql<string>`coalesce(nullif(concat_ws(' ', v.model_year, v.make, v.model), ''), a.vehicle_description, '')`.as('vehicle'),
      sql<string | null>`nullif(concat_ws(' ', u.first_name, u.last_name), '')`.as('technician'),
      sql<string | null>`(SELECT ro.id FROM service.repair_order ro WHERE ro.appointment_id = a.id ORDER BY ro.opened_at LIMIT 1)`.as('ro_id'),
      sql<string | null>`(SELECT ro.ro_number FROM service.repair_order ro WHERE ro.appointment_id = a.id ORDER BY ro.opened_at LIMIT 1)`.as('ro_number')]);
}

/** a notice on the channels the rooftop sends by itself; a template problem never undoes the booking */
async function notify(k: Kysely<DB>, dealershipId: string, id: string, notice: ServiceAppointmentNotice, sentBy: string | null) {
  const s = await settingsRow(k, dealershipId);
  const channels = autoChannels(s.auto_notices, notice === 'reminder' ? 'appointment_reminder' : 'appointment_confirmation');
  await sql`SAVEPOINT notice`.execute(k);
  try {
    await notifyServiceAppointment(k, dealershipId, id, notice, { channels, sentBy });
    await sql`RELEASE SAVEPOINT notice`.execute(k);
  } catch {
    await sql`ROLLBACK TO SAVEPOINT notice`.execute(k);
  }
}

async function checkTechnician(k: Kysely<DB>, id: string | null | undefined) {
  if (id && !(await technicians(k)).some((t) => t.id === id)) {
    throw new HttpError(400, 'invalid_input', [{ path: 'technicianId', message: 'not a technician here' }]);
  }
}

/** the rooftop a customer's link belongs to, and the appointment's id; 404 for a bad or forged link */
async function fromLink(token: string) {
  const id = appointmentFromToken(token);
  if (!id) throw new HttpError(404, 'not_found');
  const { rows: [r] } = await pool.query<{ d: string | null }>('SELECT service.appointment_dealership($1) AS d', [id]);
  if (!r?.d) throw new HttpError(404, 'not_found');
  return { id, dealershipId: r.d };
}
async function bookingRooftop(id: string) {
  notFound(id);
  const { rows: [r] } = await pool.query<{ ok: boolean }>('SELECT service.books_online($1) AS ok', [id]);
  if (!r?.ok) throw new HttpError(404, 'not_found');
}
const rooftopCard = (k: Kysely<DB>, id: string) => k.selectFrom('platform.dealership')
  .select(['name', 'phone', 'address_line1', 'city', 'state', 'postal_code', 'timezone']).where('id', '=', id).executeTakeFirstOrThrow();
/** the date a public page may look at: today through 60 days ahead */
const publicDate = (date: unknown) => {
  const d = calendarDate.safeParse(date);
  if (!d.success) throw new HttpError(400, 'invalid_input', [{ path: 'date', message: 'must be a date (YYYY-MM-DD)' }]);
  const days = (Date.parse(d.data) - Date.now()) / 86_400_000;
  if (days < -2 || days > 60) throw new HttpError(400, 'invalid_input', [{ path: 'date', message: 'pick a day in the next two months' }]);
  return d.data;
};

export function registerAppointmentRoutes(app: FastifyInstance) {
  // ---- settings: shop hours, technicians' hours, online booking (Rooftop) ----
  app.get('/api/service/schedule', (req) =>
    inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const [hours, techHours, techs, d] = await Promise.all([
        k.selectFrom('service.shop_hours').select(['weekday', sql<string>`to_char(opens, 'HH24:MI')`.as('opens'), sql<string>`to_char(closes, 'HH24:MI')`.as('closes')])
          .orderBy('weekday').execute(),
        k.selectFrom('service.technician_hours').select(['technician_id', 'weekday', sql<string>`to_char(starts, 'HH24:MI')`.as('starts'), sql<string>`to_char(ends, 'HH24:MI')`.as('ends')])
          .orderBy('weekday').execute(),
        technicians(k),
        k.selectFrom('platform.dealership').select('online_booking').where('id', '=', staff.dealershipId).executeTakeFirstOrThrow(),
      ]);
      return {
        hours,
        technicians: techs.map((t) => ({ ...t, hours: techHours.filter((h) => h.technician_id === t.id).map(({ weekday, starts, ends }) => ({ weekday, starts, ends })) })),
        onlineBooking: d.online_booking,
        bookingUrl: bookingUrl(staff.dealershipId),
        canEdit: has(staff, ['owner', 'manager']),
      };
    }));

  app.post('/api/service/schedule', async (req, reply) => {
    const parsed = ScheduleInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, ['owner', 'manager']);
      const k = kysely(db);
      const techIds = new Set((await technicians(k)).map((t) => t.id));
      v.technicians.forEach((t, i) => {
        if (!techIds.has(t.id)) throw new HttpError(400, 'invalid_input', [{ path: `technicians.${i}.id`, message: 'not a technician here' }]);
      });
      await k.deleteFrom('service.shop_hours').execute();
      if (v.hours.length) await k.insertInto('service.shop_hours').values(v.hours.map((h) => ({ dealership_id: staff.dealershipId, ...h }))).execute();
      await k.deleteFrom('service.technician_hours').execute();
      const rows = v.technicians.flatMap((t) => t.hours.map((h) => ({ dealership_id: staff.dealershipId, technician_id: t.id, ...h })));
      if (rows.length) await k.insertInto('service.technician_hours').values(rows).execute();
      await k.updateTable('platform.dealership').set({ online_booking: v.onlineBooking }).where('id', '=', staff.dealershipId).execute();
      await k.insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'shop_hours', record_id: staff.dealershipId,
        action: 'update', changed_fields: JSON.stringify(v),
      }).execute();
      return { ok: true };
    });
  });

  // ---- staff: the calendar, free times, booking and changing ----
  app.get('/api/service/appointments', async (req, reply) => {
    const parsed = ListQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { from, to } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const rows = await appointmentQuery(kysely(db))
        .where('a.scheduled_at', '>=', sql<Date>`${from}::timestamp AT TIME ZONE d.timezone`)
        .where('a.scheduled_at', '<', sql<Date>`(${to}::date + 1)::timestamp AT TIME ZONE d.timezone`)
        .orderBy('a.scheduled_at').execute();
      return { rows };
    });
  });

  // showroom visits (sales leads with a visit time) for the same calendar (CRM → Appointments); anyone at the rooftop,
  // like the leads list. A visit the customer cancelled has no time any more, so it drops off.
  app.get('/api/sales/visits', async (req, reply) => {
    const parsed = ListQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { from, to } = parsed.data;
    return inDealership(req, async (db) => {
      const rows = await kysely(db).selectFrom('sales.lead as l').innerJoin('platform.dealership as d', 'd.id', 'l.dealership_id')
        .innerJoin('master.customer as c', 'c.id', 'l.customer_id').leftJoin('platform.app_user as u', 'u.id', 'l.assigned_user_id')
        .select(['l.id', 'l.status', 'l.customer_id', asLocal('l.appointment_at').as('starts_at'),
          sql<string>`to_char((l.appointment_at + interval '1 hour') AT TIME ZONE d.timezone, 'YYYY-MM-DD"T"HH24:MI')`.as('ends_at'),
          sql<string>`CASE WHEN c.customer_type = 'business' THEN c.business_name ELSE concat_ws(' ', c.first_name, c.last_name) END`.as('customer_name'),
          sql<string | null>`nullif(concat_ws(' ', u.first_name, u.last_name), '')`.as('salesperson')])
        .where('l.status', '<>', 'duplicate')
        .where('l.appointment_at', '>=', sql<Date>`${from}::timestamp AT TIME ZONE d.timezone`)
        .where('l.appointment_at', '<', sql<Date>`(${to}::date + 1)::timestamp AT TIME ZONE d.timezone`)
        .orderBy('l.appointment_at').execute();
      return { rows };
    });
  });

  app.get<{ Params: { id: string } }>('/api/service/appointments/:id', (req) => {
    notFound(req.params.id);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const row = await appointmentQuery(kysely(db)).where('a.id', '=', req.params.id).executeTakeFirst();
      if (!row) throw new HttpError(404, 'not_found');
      return { ...row, link: appointmentUrl(row.id) }; // the customer's link, for staff to read out or paste
    });
  });

  app.get('/api/service/availability', async (req, reply) => {
    const parsed = SlotQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const q = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const [free, techs, open] = await Promise.all([
        slots(k, q.date, minutesOf(q.hours), q.skip ?? null),
        technicians(k),
        k.selectFrom('service.shop_hours').select('weekday').where('weekday', '=', sql<number>`extract(isodow FROM ${q.date}::date)`).executeTakeFirst(),
      ]);
      const name = new Map(techs.map((t) => [t.id, t.name]));
      return { open: !!open, slots: free.map((s) => ({ ...s, technicians: s.technicianIds.map((id) => ({ id, name: name.get(id) ?? '' })) })) };
    });
  });

  app.post('/api/service/appointments', async (req, reply) => {
    const parsed = NewAppointment.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    let newCustomer: z.infer<typeof CustomerInput> | undefined;
    if (!v.customerId) {
      const c = CustomerInput.safeParse(v.newCustomer);
      if (!c.success) return badInput(reply, new z.ZodError(c.error.issues.map((i) => ({ ...i, path: ['newCustomer', ...i.path] }))));
      newCustomer = c.data;
    }
    if (!v.vehicleId && !v.vehicleDescription) {
      return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'vehicleDescription', message: 'pick their car or describe it' }] });
    }
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const customerId = v.customerId
        ? (await k.selectFrom('master.customer').select('id').where('id', '=', v.customerId).executeTakeFirst())?.id
        : (await createCustomer(k, staff.dealershipId, newCustomer!)).id;
      if (!customerId) throw new HttpError(404, 'customer_not_found');
      if (v.vehicleId) {
        const owns = await k.selectFrom('master.vehicle_ownership').select('id').where('vehicle_id', '=', v.vehicleId)
          .where('customer_id', '=', customerId).executeTakeFirst();
        const bought = await k.selectFrom('sales.deal as dl').innerJoin('sales.inventory_unit as iu', 'iu.id', 'dl.inventory_unit_id')
          .select('dl.id').where('iu.vehicle_id', '=', v.vehicleId).where('dl.buyer_id', '=', customerId).executeTakeFirst();
        if (!owns && !bought) throw new HttpError(404, 'vehicle_not_found');
      }
      await checkTechnician(k, v.technicianId);
      // staff may book outside the free times (they know the shop); with no technician named, take the first one free
      const technicianId = v.technicianId !== undefined ? v.technicianId
        : (await freeAt(k, v.startsAt, minutesOf(v.estimatedHours), null))?.[0] ?? null;
      const { id } = await k.insertInto('service.service_appointment').values({
        dealership_id: staff.dealershipId, customer_id: customerId, vehicle_id: v.vehicleId ?? null,
        vehicle_description: v.vehicleId ? null : v.vehicleDescription!, advisor_id: staff.appUserId, technician_id: technicianId,
        scheduled_at: instant(v.startsAt, staff.dealershipId), estimated_hours: v.estimatedHours, concern: v.concern,
        transport: v.transport ?? null, source: 'phone',
      }).returning('id').executeTakeFirstOrThrow();
      await outbox(k, staff.dealershipId, 'service.appointment_booked', 'service_appointment', id, { startsAt: v.startsAt });
      if (v.notify) await notify(k, staff.dealershipId, id, 'confirmation', staff.appUserId);
      return { id };
    });
  });

  app.post<{ Params: { id: string } }>('/api/service/appointments/:id', async (req, reply) => {
    notFound(req.params.id);
    const parsed = AppointmentChange.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      await k.selectFrom('service.service_appointment').select('id').where('id', '=', req.params.id).forUpdate().execute();
      const a = await appointmentQuery(k).where('a.id', '=', req.params.id).executeTakeFirst();
      if (!a) throw new HttpError(404, 'not_found');
      if (a.status === 'converted') throw new HttpError(409, 'appointment_converted');
      await checkTechnician(k, v.technicianId);
      const moved = v.startsAt !== undefined && v.startsAt !== a.starts_at;
      // moving a missed or cancelled appointment books it again
      const status = v.status ?? (moved && !BOOKED.includes(a.status) ? 'scheduled' : a.status);
      await k.updateTable('service.service_appointment').set({
        ...(moved && { scheduled_at: instant(v.startsAt!, staff.dealershipId) }),
        ...(v.estimatedHours !== undefined && { estimated_hours: v.estimatedHours }),
        ...(v.technicianId !== undefined && { technician_id: v.technicianId }),
        ...(v.concern !== undefined && { concern: v.concern }),
        ...(v.transport !== undefined && { transport: v.transport }),
        ...(v.vehicleDescription !== undefined && !a.vehicle_id && { vehicle_description: v.vehicleDescription }),
        status, updated_at: sql`now()`,
      }).where('id', '=', a.id).execute();
      if (v.notify) {
        if (status === 'cancelled' && a.status !== 'cancelled') await notify(k, staff.dealershipId, a.id, 'cancelled', staff.appUserId);
        else if (moved && BOOKED.includes(status)) await notify(k, staff.dealershipId, a.id, 'confirmation', staff.appUserId);
      }
      return { ok: true };
    });
  });

  // ---- public: online booking (when the rooftop turns it on) ----
  app.get<{ Params: { dealershipId: string } }>('/api/public/book/:dealershipId', async (req) => {
    await bookingRooftop(req.params.dealershipId);
    return asRooftop(req.params.dealershipId, (db) => rooftopCard(kysely(db), req.params.dealershipId));
  });

  app.get<{ Params: { dealershipId: string }; Querystring: { date?: string } }>('/api/public/book/:dealershipId/slots', async (req) => {
    await bookingRooftop(req.params.dealershipId);
    const date = publicDate(req.query.date);
    return asRooftop(req.params.dealershipId, async (db) =>
      ({ slots: (await slots(kysely(db), date, ONLINE_MINUTES, null)).map(({ startsAt, time }) => ({ startsAt, time })) }));
  });

  app.post<{ Params: { dealershipId: string } }>('/api/public/book/:dealershipId', async (req, reply) => {
    await bookingRooftop(req.params.dealershipId);
    const parsed = PublicBooking.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    const c = CustomerInput.safeParse({ firstName: v.firstName, lastName: v.lastName, phone: v.phone, phoneType: 'mobile', email: v.email });
    if (!c.success) return badInput(reply, c.error);
    if (!c.data.phone) return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'phone', message: 'required' }] });
    publicDate(v.startsAt.slice(0, 10));
    const dealershipId = req.params.dealershipId;
    return asRooftop(dealershipId, async (db) => {
      const k = kysely(db);
      const { rows: [load] } = await sql<{ n: number }>`SELECT count(*)::int AS n FROM service.service_appointment
        WHERE source = 'online' AND created_at > now() - interval '1 hour'`.execute(k);
      if (load!.n >= MAX_ONLINE_PER_ROOFTOP_HOUR) throw new HttpError(429, 'too_many_bookings');
      // a phone (else an email) we already have is that customer: one person per number, as everywhere else. Never
      // createCustomer's "already used by <name>" error here: that would show a stranger who has the number.
      // shortcut: the booking goes to whoever has the number, even under another name; the advisor sorts it out
      const { rows: [known] } = await sql<{ id: string }>`
        SELECT c.id FROM master.customer_contact_point p JOIN master.customer c ON c.id = p.customer_id
         WHERE c.merged_into_id IS NULL
           AND ((p.channel <> 'email' AND p.value = ${c.data.phone}) OR (p.channel = 'email' AND lower(p.value) = ${c.data.email ?? ''}))
         ORDER BY (p.channel <> 'email') DESC, c.created_at LIMIT 1`.execute(k);
      const customerId = known?.id ?? (await createCustomer(k, dealershipId, c.data)).id;
      const { rows: [mine] } = await sql<{ n: number }>`SELECT count(*)::int AS n FROM service.service_appointment
        WHERE customer_id = ${customerId} AND source = 'online' AND created_at > now() - interval '1 day'`.execute(k);
      if (mine!.n >= MAX_ONLINE_PER_PHONE_DAY) throw new HttpError(429, 'too_many_bookings');
      const free = await freeAt(k, v.startsAt, ONLINE_MINUTES, null);
      if (!free?.length) throw new HttpError(409, 'slot_taken');
      const { id } = await k.insertInto('service.service_appointment').values({
        dealership_id: dealershipId, customer_id: customerId, vehicle_description: v.vehicle, technician_id: free[0]!,
        scheduled_at: instant(v.startsAt, dealershipId), estimated_hours: String(ONLINE_MINUTES / 60), concern: v.concern, source: 'online',
      }).returning('id').executeTakeFirstOrThrow();
      await outbox(k, dealershipId, 'service.appointment_booked', 'service_appointment', id, { startsAt: v.startsAt, online: true });
      await notify(k, dealershipId, id, 'confirmation', null);
      return { token: appointmentToken(id) };
    });
  });

  // ---- public: the customer's link to see, move or cancel their appointment ----
  const publicView = async (k: Kysely<DB>, id: string, dealershipId: string) => {
    const a = await appointmentQuery(k).where('a.id', '=', id).executeTakeFirstOrThrow();
    const d = await rooftopCard(k, dealershipId);
    const { rows: [future] } = await sql<{ ok: boolean }>`SELECT ${a.starts_at}::timestamp AT TIME ZONE ${d.timezone} > now() AS ok`.execute(k);
    // only what the customer needs: no names, phone numbers, notes or staff (anyone holding the link sees this)
    return {
      startsAt: a.starts_at, status: a.status, vehicle: a.vehicle, concern: a.concern,
      canChange: BOOKED.includes(a.status) && !!future?.ok,
      dealership: { name: d.name, phone: d.phone, address: [d.address_line1, d.city, [d.state, d.postal_code].filter(Boolean).join(' ')].filter(Boolean).join(', ') },
      bookingOpen: (await pool.query<{ ok: boolean }>('SELECT service.books_online($1) AS ok', [dealershipId])).rows[0]?.ok ?? false,
      bookingId: dealershipId,
    };
  };

  app.get<{ Params: { token: string } }>('/api/public/appointments/:token', async (req) => {
    const { id, dealershipId } = await fromLink(req.params.token);
    return asRooftop(dealershipId, (db) => publicView(kysely(db), id, dealershipId));
  });

  app.get<{ Params: { token: string }; Querystring: { date?: string } }>('/api/public/appointments/:token/slots', async (req) => {
    const { id, dealershipId } = await fromLink(req.params.token);
    const date = publicDate(req.query.date);
    return asRooftop(dealershipId, async (db) => {
      const k = kysely(db);
      const a = await k.selectFrom('service.service_appointment').select('estimated_hours').where('id', '=', id).executeTakeFirstOrThrow();
      return { slots: (await slots(k, date, minutesOf(a.estimated_hours ?? '1'), id)).map(({ startsAt, time }) => ({ startsAt, time })) };
    });
  });

  app.post<{ Params: { token: string } }>('/api/public/appointments/:token/reschedule', async (req, reply) => {
    const { id, dealershipId } = await fromLink(req.params.token);
    const parsed = z.object({ startsAt: localTime }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    publicDate(parsed.data.startsAt.slice(0, 10));
    return asRooftop(dealershipId, async (db) => {
      const k = kysely(db);
      const view = await publicView(k, id, dealershipId);
      if (!view.canChange) throw new HttpError(409, 'cannot_change');
      const a = await k.selectFrom('service.service_appointment').select(['estimated_hours', 'technician_id']).where('id', '=', id).forUpdate().executeTakeFirstOrThrow();
      const free = await freeAt(k, parsed.data.startsAt, minutesOf(a.estimated_hours ?? '1'), id);
      if (!free?.length) throw new HttpError(409, 'slot_taken');
      // keep their technician when they're free then
      const tech = a.technician_id && free.includes(a.technician_id) ? a.technician_id : free[0]!;
      await k.updateTable('service.service_appointment').set({
        scheduled_at: instant(parsed.data.startsAt, dealershipId), technician_id: tech, status: 'scheduled', updated_at: sql`now()`,
      }).where('id', '=', id).execute();
      await outbox(k, dealershipId, 'service.appointment_moved', 'service_appointment', id, { startsAt: parsed.data.startsAt, byCustomer: true });
      await notify(k, dealershipId, id, 'confirmation', null);
      return publicView(k, id, dealershipId);
    });
  });

  app.post<{ Params: { token: string } }>('/api/public/appointments/:token/cancel', async (req) => {
    const { id, dealershipId } = await fromLink(req.params.token);
    return asRooftop(dealershipId, async (db) => {
      const k = kysely(db);
      const view = await publicView(k, id, dealershipId);
      if (!view.canChange) throw new HttpError(409, 'cannot_change');
      await k.updateTable('service.service_appointment').set({ status: 'cancelled', updated_at: sql`now()` }).where('id', '=', id).execute();
      await outbox(k, dealershipId, 'service.appointment_cancelled', 'service_appointment', id, { byCustomer: true });
      await notify(k, dealershipId, id, 'cancelled', null);
      return publicView(k, id, dealershipId);
    });
  });

  // ---- public: a lead's link to see, move or cancel their showroom visit ----
  const visitLink = async (token: string) => {
    const id = visitFromToken(token);
    if (!id) throw new HttpError(404, 'not_found');
    const { rows: [r] } = await pool.query<{ d: string | null }>('SELECT sales.lead_dealership($1) AS d', [id]);
    if (!r?.d) throw new HttpError(404, 'not_found');
    return { id, dealershipId: r.d };
  };
  const visitView = async (k: Kysely<DB>, id: string, dealershipId: string) => {
    const l = await k.selectFrom('sales.lead as l').innerJoin('platform.dealership as d', 'd.id', 'l.dealership_id')
      .select(['l.status', sql<string | null>`to_char(l.appointment_at AT TIME ZONE d.timezone, 'YYYY-MM-DD"T"HH24:MI')`.as('starts_at'),
        sql<boolean>`l.status = 'appointment' AND l.appointment_at > now()`.as('can_change')])
      .where('l.id', '=', id).executeTakeFirstOrThrow();
    const d = await rooftopCard(k, dealershipId);
    // anyone holding the link sees this: the time and the rooftop, nothing about the person
    return {
      startsAt: l.status === 'appointment' ? l.starts_at : null, status: l.status, canChange: l.can_change,
      dealership: { name: d.name, phone: d.phone, address: [d.address_line1, d.city, [d.state, d.postal_code].filter(Boolean).join(' ')].filter(Boolean).join(', ') },
    };
  };
  const visitTimes = async (k: Kysely<DB>, date: string) => (await sql<{ t: string }>`
    SELECT to_char(t, 'YYYY-MM-DD"T"HH24:MI') AS t FROM sales.visit_times(${date}::date) t`.execute(k)).rows.map((r) => r.t);

  app.get<{ Params: { token: string } }>('/api/public/visits/:token', async (req) => {
    const { id, dealershipId } = await visitLink(req.params.token);
    return asRooftop(dealershipId, (db) => visitView(kysely(db), id, dealershipId));
  });

  app.get<{ Params: { token: string }; Querystring: { date?: string } }>('/api/public/visits/:token/slots', async (req) => {
    const { dealershipId } = await visitLink(req.params.token);
    const date = publicDate(req.query.date);
    return asRooftop(dealershipId, async (db) =>
      ({ slots: (await visitTimes(kysely(db), date)).map((startsAt) => ({ startsAt, time: startsAt.slice(11) })) }));
  });

  app.post<{ Params: { token: string } }>('/api/public/visits/:token/reschedule', async (req, reply) => {
    const { id, dealershipId } = await visitLink(req.params.token);
    const parsed = z.object({ startsAt: localTime }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const date = publicDate(parsed.data.startsAt.slice(0, 10));
    return asRooftop(dealershipId, async (db) => {
      const k = kysely(db);
      await k.selectFrom('sales.lead').select('id').where('id', '=', id).forUpdate().executeTakeFirstOrThrow();
      if (!(await visitView(k, id, dealershipId)).canChange) throw new HttpError(409, 'cannot_change');
      if (!(await visitTimes(k, date)).includes(parsed.data.startsAt)) throw new HttpError(409, 'slot_taken');
      await k.updateTable('sales.lead').set({ appointment_at: instant(parsed.data.startsAt, dealershipId) }).where('id', '=', id).execute();
      await outbox(k, dealershipId, 'sales.visit_moved', 'lead', id, { startsAt: parsed.data.startsAt, byCustomer: true });
      const channels = autoChannels((await settingsRow(k, dealershipId)).auto_notices, 'appointment_confirmation');
      await sql`SAVEPOINT notice`.execute(k);
      try {
        await notifyVisit(k, dealershipId, id, 'appointment_confirmation', { channels, sentBy: null });
        await sql`RELEASE SAVEPOINT notice`.execute(k);
      } catch {
        await sql`ROLLBACK TO SAVEPOINT notice`.execute(k); // a template problem never undoes the move
      }
      return visitView(k, id, dealershipId);
    });
  });

  // cancelled by the customer: the lead goes back to "contacted" for the salesperson to follow up
  app.post<{ Params: { token: string } }>('/api/public/visits/:token/cancel', async (req) => {
    const { id, dealershipId } = await visitLink(req.params.token);
    return asRooftop(dealershipId, async (db) => {
      const k = kysely(db);
      await k.selectFrom('sales.lead').select('id').where('id', '=', id).forUpdate().executeTakeFirstOrThrow();
      if (!(await visitView(k, id, dealershipId)).canChange) throw new HttpError(409, 'cannot_change');
      await k.updateTable('sales.lead').set({ status: 'contacted', appointment_at: null }).where('id', '=', id).execute();
      await outbox(k, dealershipId, 'sales.visit_cancelled', 'lead', id, { byCustomer: true });
      return visitView(k, id, dealershipId);
    });
  });
}
