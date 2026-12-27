// SPDX-License-Identifier: AGPL-3.0-or-later
// Service department (build step 5): repair orders (ROs) for customers' cars, and internal ROs that recondition lot cars.
// Steps: estimate → open (the customer approved it; internal: work started) → completed (every job has its 3 Cs)
// → invoiced (posted to the books) → closed (paid in full). Lines can change until the invoice; an RO can be voided before it.
// Books (CLAUDE.md rule 6): a customer invoice debits the customer's charge account and credits labor, parts, fees and
// sales tax; each payment moves it from the charge account to cash. An internal RO adds its cost (labor at the internal
// rate, parts at cost) to the car's cost, against in-house recon clearing.
// Parts from the catalog (parts.ts) link to it; stocked ones come off the shelf when the RO is invoiced.
// Sublet: work sent to another shop. Its price is charged like labor; its cost is owed to that shop (vendors payable).
// Service-contract jobs are billed to the contract company as one claim per RO; the customer pays the deductible.
// Customers pay by cash, credit card or an outside finance company; service never goes on a buy-here-pay-here loan.
// Appointments: appointments.ts. Not yet: inspections, clock times.
// Customer messages: the advisor can text/email the estimate; the customer approves or declines each job from the link
// (/estimate/<token>, public), which opens the RO. "Your car is ready" goes out when it's completed, and invoicing a
// customer RO books a maintenance reminder N months later (Integrations), replacing any earlier one for the car.
import { money, toCents } from '@dmsamurai/shared/money';
import { JOB_STATUSES, PAY_TYPES, roTotals, lineLabor, linePrice, type RoJob } from '@dmsamurai/shared/ro';
import { VIN } from '@dmsamurai/shared/vin';
import { formatPhone } from '@dmsamurai/shared/phone';
import { estimateFromToken } from '@dmsamurai/shared/booking';
import { autoChannels, NOTICE_CHANNELS, notifyRo, sentReport } from '@dmsamurai/shared/notify';
import { settingsRow } from '@dmsamurai/shared/send';
import { TemplateError } from '@dmsamurai/shared/comm';
import type { DB } from '@dmsamurai/shared/db-types';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import sharp from 'sharp';
import type { PDFImage } from 'pdf-lib';
import { z } from 'zod';
import { recentMessages } from './comm.js';
import { createCustomer, CustomerInput } from './customers.js';
import { has, outbox, requireRole, today } from './deals.js';
import { takeFromStock, vendorFor } from './parts.js';
import { pool } from './db.js';
import { kysely } from './kysely.js';
import { embedLogo, letterhead, loadDealer, sendPdf, title } from './paperwork.js';
import { Pdf, usd } from './pdf.js';
import { toWebp } from './photos.js';
import { files } from './storage.js';
import { asRooftop, HttpError, inDealership, requireSession, type Staff } from './tenant.js';
import { amount, badInput } from './validate.js';

const WRITERS = ['owner', 'manager', 'service_advisor', 'office']; // write ROs, take payments
const VIEWERS = [...WRITERS, 'technician'];                          // technicians also write their cause and correction
const EDITABLE = ['estimate', 'open', 'completed'];
const MAX_JOB_PHOTOS = 5;                // per job, for the cause and again for the correction
const PHOTO_KINDS = ['cause', 'correction'] as const;
const PHOTO_SIZES = ['large', 'thumb'] as const;
const photoKeys = (d: string, ro: string, p: string) => PHOTO_SIZES.map((s) => `ro-photos/${d}/${ro}/${p}-${s}.webp`);
const FEE_CODES = { shop_supplies: 'Shop supplies', hazmat: 'Hazardous waste disposal', diagnostic: 'Diagnostic fee', inspection: 'State inspection', other: 'Other' } as const;
// Service is never put on a buy-here-pay-here loan. 'financing' = an outside finance company paid the bill; the reference is their approval #.
export const RO_PAYMENT_METHODS = ['cash', 'credit_card', 'financing'] as const;
const APPROVAL_METHODS = ['in_person', 'phone_recorded', 'text', 'email', 'signature'] as const;

const UUID = z.guid();
const text = (max: number) => z.string().trim().max(max);
const price = amount('99999.99');
const mileage = z.number().int().min(0).max(2_000_000).nullable().optional();
// a wall-clock time at the rooftop ("2026-12-23T17:00"), as a datetime-local input gives it
const localTime = z.string().regex(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/, 'a date and time').nullable().optional();

const NewRo = z.object({
  roType: z.enum(['customer', 'internal']),
  customerId: UUID.nullable().optional(),
  newCustomer: z.unknown().optional(), // a CustomerInput, checked below
  vehicleId: UUID.nullable().optional(), // one of the customer's cars …
  vehicle: z.object({                     // … or one we haven't seen
    vin: z.string().trim().toUpperCase().regex(VIN, 'must be 17 letters and digits (no I, O or Q)'),
    modelYear: z.number().int().min(1950).max(new Date().getFullYear() + 2),
    make: text(50).min(1),
    model: text(50).min(1),
  }).nullable().optional(),
  inventoryUnitId: UUID.nullable().optional(),
  mileageIn: mileage,
  promisedAt: localTime,
  concern: text(1000).min(1, 'what the customer says is wrong, or the work to do'),
  appointmentId: UUID.nullable().optional(), // the appointment this visit was booked as: it becomes 'converted'
}).superRefine((v, ctx) => {
  if (v.roType === 'internal') {
    if (!v.inventoryUnitId) ctx.addIssue({ code: 'custom', path: ['inventoryUnitId'], message: 'pick the car' });
    return;
  }
  if (!v.customerId && !v.newCustomer) ctx.addIssue({ code: 'custom', path: ['customerId'], message: 'pick or add the customer' });
  if (!v.vehicleId && !v.vehicle) ctx.addIssue({ code: 'custom', path: ['vehicleId'], message: 'pick or add the car' });
});

const Part = z.object({
  partId: z.guid().nullable().default(null), // from the catalog
  partNumber: text(50).default(''),
  description: text(200).min(1, 'required'),
  quantity: amount('9999.99').refine((q) => money(q).gt(0), 'more than 0'),
  unitCost: amount('99999.9999', 4).default('0'),
  unitPrice: price,
  taxable: z.boolean().default(true),
});
const Sublet = z.object({
  vendorId: UUID.nullable().default(null), // a vendor we have …
  vendorName: text(100).default(''),        // … or a new one
  description: text(200).min(1, 'required'),
  invoiceNo: text(50).default(''),
  cost: price,
  price,
}).refine((v) => v.vendorId || v.vendorName, { path: ['vendorName'], message: 'which shop' });
const Claim = z.object({
  providerId: UUID.nullable().default(null),
  providerName: text(100).default(''),
  contractNumber: text(50).min(1, 'required'),
  authorizationNumber: text(50).default(''),
  authorizedAmount: price.nullable().default(null),
  deductible: price.default('0'),
}).refine((v) => v.providerId || v.providerName, { path: ['providerName'], message: 'which company' });
const Job = z.object({
  id: UUID.optional(),
  payType: z.enum(PAY_TYPES),
  status: z.enum(JOB_STATUSES),
  complaint: text(1000).min(1, 'required'),
  cause: text(2000).default(''),
  correction: text(2000).default(''),
  hours: amount('99.99').default('0'),
  rate: price.default('0'),
  technicianId: UUID.nullable().optional(),
  declinedReason: text(200).default(''),
  parts: z.array(Part).max(50).default([]),
  sublets: z.array(Sublet).max(10).default([]),
});
const RoUpdate = z.object({
  mileageIn: mileage,
  mileageOut: mileage,
  promisedAt: localTime,
  jobs: z.array(Job).min(1, 'at least one job').max(26),
  fees: z.array(z.object({
    code: z.enum(Object.keys(FEE_CODES) as [keyof typeof FEE_CODES]),
    description: text(100).default(''),
    amount: price,
    taxable: z.boolean().default(true),
  })).max(10).default([]),
  claim: Claim.nullable().default(null), // the service contract that pays the service_contract jobs
});
const ListQuery = z.object({
  status: z.enum(['active', 'estimate', 'open', 'completed', 'invoiced', 'closed', 'claims', 'all']).default('active'),
  q: text(50).optional(),
  customerId: UUID.optional(), // one customer's repairs (their page)
  vehicleId: UUID.optional(),  // one car's repairs, recon and after the sale (its inventory page)
  page: z.coerce.number().int().min(1).max(10_000).default(1),
});
const LIST_STATUSES: Record<string, string[] | null> = {
  active: ['estimate', 'open', 'completed', 'invoiced'], estimate: ['estimate'], open: ['open'], completed: ['completed'],
  invoiced: ['invoiced'], closed: ['closed'], claims: ['invoiced', 'closed'], all: null,
};
const PAGE = 25;

const notFound = (id: string) => {
  if (!UUID.safeParse(id).success) throw new HttpError(404, 'not_found');
};

/** the public estimate page reads the RO as someone with no role: no costs */
const customerSide = (dealershipId: string): Staff => ({ appUserId: '', dealershipId, roles: [] });
/** a job's customer price (labor + parts + sublet, before tax) */
const jobPrice = (j: LoadedRo['jobs'][number]) => toCents([money(lineLabor(j)), ...j.parts.map((p) => money(linePrice(p))), ...j.sublets.map((x) => money(x.price))]
  .reduce((a, b) => a.plus(b), money('0')));
/** the total if the customer approves everything still waiting (recommended customer-pay work), with tax */
const estimateTotal = (r: LoadedRo) => roTotals(r.jobs.map((j) => (j.status === 'recommended' && j.payType === 'customer' ? { ...j, status: 'approved' as const } : j)),
  r.fees, r.ro.taxRate, r.claim?.deductible ?? '0');

/** The whole RO as the RO screen shows it (camelCase: the jobs go back to the API as they came). */
async function loadRo(k: Kysely<DB>, id: string, staff: Staff) {
  const { rows: [ro] } = await sql<{
    id: string; ro_number: string; ro_type: 'customer' | 'internal'; status: string; customer_id: string | null; inventory_unit_id: string | null;
    mileage_in: number | null; mileage_out: number | null; promised_local: string | null; opened_at: Date; completed_at: Date | null;
    invoiced_at: Date | null; closed_at: Date | null; authorized_amount: string | null; authorization_method: string | null; authorized_at: Date | null; authorized_by_name: string | null;
    tax_total: string | null; grand_total: string | null; vin: string; model_year: number; make: string; model: string; trim: string | null;
    stock_number: string | null; customer_name: string | null; customer_number: string | null; phone: string | null; email: string | null;
    tax_rate: string | null; advisor: string | null;
  }>`
    SELECT ro.*, to_char(ro.promised_at AT TIME ZONE d.timezone, 'YYYY-MM-DD"T"HH24:MI') AS promised_local,
           v.vin, v.model_year, v.make, v.model, v.trim, iu.stock_number,
           c.display_name AS customer_name, c.customer_number, c.phone, c.email, d.sales_tax_rate::text AS tax_rate,
           concat_ws(' ', a.first_name, a.last_name) AS advisor
      FROM service.repair_order ro
      JOIN platform.dealership d ON d.id = ro.dealership_id
      JOIN master.vehicle v ON v.id = ro.vehicle_id
      LEFT JOIN sales.inventory_unit iu ON iu.id = ro.inventory_unit_id
      LEFT JOIN master.v_customer_list c ON c.id = ro.customer_id
      LEFT JOIN platform.app_user a ON a.id = ro.advisor_id
     WHERE ro.id = ${id}`.execute(k);
  if (!ro) throw new HttpError(404, 'not_found');
  const [jobs, parts, fees, payments, sublets, claim, photos] = await Promise.all([
    sql<{ id: string; line_code: string; pay_type: RoJob['payType']; status: RoJob['status']; complaint: string | null; cause: string | null;
      correction: string | null; sold_hours: string | null; labor_rate: string | null; declined_reason: string | null; technician_id: string | null; technician: string | null }>`
      SELECT j.*, t.technician_id, concat_ws(' ', u.first_name, u.last_name) AS technician
        FROM service.ro_job j
        LEFT JOIN LATERAL (SELECT technician_id FROM service.ro_job_technician WHERE ro_job_id = j.id ORDER BY id LIMIT 1) t ON true
        LEFT JOIN platform.app_user u ON u.id = t.technician_id
       WHERE j.repair_order_id = ${id} ORDER BY j.line_code`.execute(k).then((r) => r.rows),
    k.selectFrom('service.part_line as p').innerJoin('service.ro_job as j', 'j.id', 'p.ro_job_id').where('j.repair_order_id', '=', id)
      .leftJoin('service.part as c', 'c.id', 'p.part_id')
      .select(['p.ro_job_id', 'p.part_id', 'c.is_stocked', 'c.on_hand', 'p.taxable', 'p.warranty_months', 'p.part_number', 'p.description', 'p.quantity', 'p.unit_cost', 'p.unit_price']).orderBy('p.line_no').execute(),
    k.selectFrom('service.ro_fee').select(['fee_code', 'description', 'amount', 'taxable']).where('repair_order_id', '=', id).orderBy('id').execute(),
    sql<{ id: string; method: string; amount: string; processor_ref: string | null; received_at: Date; received_by: string | null }>`
      SELECT p.id, p.method, p.amount, p.processor_ref, p.received_at, concat_ws(' ', u.first_name, u.last_name) AS received_by
        FROM service.ro_payment p LEFT JOIN platform.app_user u ON u.id = p.received_by
       WHERE p.repair_order_id = ${id} ORDER BY p.received_at`.execute(k).then((r) => r.rows),
    k.selectFrom('service.sublet_line as s').innerJoin('service.ro_job as j', 'j.id', 's.ro_job_id').innerJoin('master.vendor as v', 'v.id', 's.vendor_id')
      .where('j.repair_order_id', '=', id)
      .select(['s.ro_job_id', 's.vendor_id', 'v.name as vendor_name', 'v.vendor_number', 's.description', 's.vendor_invoice_no', 's.cost', 's.price']).orderBy('s.id').execute(),
    k.selectFrom('service.service_contract_claim as c').innerJoin('master.vendor as v', 'v.id', 'c.provider_vendor_id')
      .where('c.repair_order_id', '=', id).selectAll('c').select(['v.name as provider_name', 'v.vendor_number']).executeTakeFirst(),
    k.selectFrom('service.ro_job_photo').select(['id', 'ro_job_id', 'kind']).where('repair_order_id', '=', id).orderBy('created_at').execute(),
  ]);
  const seeCost = has(staff, WRITERS);
  const jobList = jobs.map((j) => ({
    id: j.id, lineCode: j.line_code, payType: j.pay_type, status: j.status, complaint: j.complaint ?? '', cause: j.cause ?? '',
    correction: j.correction ?? '', hours: j.sold_hours ?? '0', rate: j.labor_rate ?? '0', declinedReason: j.declined_reason ?? '',
    technicianId: j.technician_id, technician: j.technician,
    parts: parts.filter((p) => p.ro_job_id === j.id).map((p) => ({
      partId: p.part_id, stocked: !!p.is_stocked, onHand: p.on_hand, taxable: p.taxable, warrantyMonths: p.warranty_months, partNumber: p.part_number ?? '', description: p.description, quantity: p.quantity, unitPrice: p.unit_price,
      unitCost: seeCost ? money(p.unit_cost).toFixed(Math.max(2, money(p.unit_cost).decimalPlaces())) : '0',
    })),
    sublets: sublets.filter((x) => x.ro_job_id === j.id).map((x) => ({
      vendorId: x.vendor_id, vendorName: x.vendor_name, vendorNumber: x.vendor_number, description: x.description, invoiceNo: x.vendor_invoice_no ?? '',
      cost: seeCost ? x.cost : '0', price: x.price,
    })),
    photos: Object.fromEntries(PHOTO_KINDS.map((kind) => [kind, photos.filter((p) => p.ro_job_id === j.id && p.kind === kind).map((p) => p.id)])),
  }));
  const feeList = fees.map((f) => ({ code: f.fee_code, description: f.description ?? '', amount: f.amount, taxable: f.taxable }));
  const computed = roTotals(jobList, feeList, ro.tax_rate ?? '0', claim?.deductible ?? '0');
  // once invoiced, the figures on the invoice stand even if the rooftop's tax rate changes later
  const totals = ro.grand_total != null && ro.ro_type === 'customer' ? { ...computed, tax: ro.tax_total ?? '0', total: ro.grand_total } : computed;
  const paid = payments.reduce((a, p) => a.plus(money(p.amount)), money('0'));
  return {
    ro: {
      id: ro.id, roNumber: ro.ro_number, roType: ro.ro_type, status: ro.status, mileageIn: ro.mileage_in, mileageOut: ro.mileage_out,
      promisedAt: ro.promised_local, openedAt: ro.opened_at, completedAt: ro.completed_at, invoicedAt: ro.invoiced_at, closedAt: ro.closed_at,
      authorizedAmount: ro.authorized_amount, authorizationMethod: ro.authorization_method, authorizedAt: ro.authorized_at, authorizedBy: ro.authorized_by_name, advisor: ro.advisor,
      taxRate: ro.tax_rate ?? '0',
    },
    vehicle: { vin: ro.vin, modelYear: ro.model_year, make: ro.make, model: ro.model, trim: ro.trim, stockNumber: ro.stock_number, inventoryUnitId: ro.inventory_unit_id },
    customer: ro.customer_id
      ? { id: ro.customer_id, name: ro.customer_name, customerNumber: ro.customer_number, phone: ro.phone, email: ro.email } : null,
    jobs: jobList, fees: feeList, payments, totals, paid: toCents(paid), balance: toCents(money(totals.total).minus(paid)),
    claim: claim ? {
      id: claim.id, providerId: claim.provider_vendor_id, providerName: claim.provider_name, providerNumber: claim.vendor_number,
      contractNumber: claim.contract_number, authorizationNumber: claim.authorization_number ?? '', authorizedAmount: claim.authorized_amount,
      deductible: claim.deductible, status: claim.status, submittedAt: claim.submitted_at, paidAmount: claim.paid_amount, paidAt: claim.paid_at,
      note: claim.denial_reason,
    } : null,
    canWrite: seeCost,
  };
}
type LoadedRo = Awaited<ReturnType<typeof loadRo>>;

/** the RO row, locked for this transaction */
async function lockRo(k: Kysely<DB>, id: string) {
  const ro = await k.selectFrom('service.repair_order').selectAll().where('id', '=', id).forUpdate().executeTakeFirst();
  if (!ro) throw new HttpError(404, 'not_found');
  return ro;
}

/** one balanced entry; zero lines are left out */
async function post(k: Kysely<DB>, e: { dealershipId: string; journal: string; date: string; sourceType: string; sourceId: string; description: string;
  lines: { code: string; control: string | null; debit?: string; credit?: string }[] }) {
  const lines = e.lines.filter((l) => money(l.debit ?? '0').gt(0) || money(l.credit ?? '0').gt(0));
  if (!lines.length) return;
  const { id } = await k.insertInto('platform.accounting_entry').values({
    dealership_id: e.dealershipId, journal_code: e.journal, accounting_date: e.date, source_type: e.sourceType, source_id: e.sourceId, description: e.description,
  }).returning('id').executeTakeFirstOrThrow();
  await k.insertInto('platform.accounting_line').values(lines.map((l) => ({
    entry_id: id, posting_code: l.code, control_number: l.control, debit: l.debit ?? '0', credit: l.credit ?? '0',
  }))).execute();
}

export async function technicians(k: Kysely<DB>) {
  return k.selectFrom('platform.user_role as ur').innerJoin('platform.role as r', 'r.id', 'ur.role_id').innerJoin('platform.app_user as u', 'u.id', 'ur.user_id')
    .where('r.code', '=', 'technician').where('u.is_active', '=', true)
    .select(['u.id', sql<string>`concat_ws(' ', u.first_name, u.last_name)`.as('name')]).orderBy('u.first_name').execute();
}

async function laborRates(k: Kysely<DB>) {
  const rows = await k.selectFrom('service.labor_rate').select(['rate_type', 'hourly_rate']).where('effective_from', '<=', sql<string>`CURRENT_DATE`)
    .where('rate_type', 'in', ['customer', 'internal']).orderBy('effective_from', 'desc').execute();
  const pick = (t: string) => rows.find((r) => r.rate_type === t)?.hourly_rate ?? null;
  return { customer: pick('customer'), internal: pick('internal') };
}

export function registerServiceRoutes(app: FastifyInstance) {
  app.get('/api/service/ros', async (req, reply) => {
    const parsed = ListQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { status, q, customerId, vehicleId, page } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const statuses = LIST_STATUSES[status];
      const like = q ? `%${q.replace(/[\\%_]/g, '\\$&')}%` : null;
      const where = sql`WHERE (${statuses}::text[] IS NULL OR ro.status = ANY(${statuses}::text[]))
        AND (${customerId ?? null}::uuid IS NULL OR ro.customer_id = ${customerId ?? null}::uuid)
        AND (${vehicleId ?? null}::uuid IS NULL OR ro.vehicle_id = ${vehicleId ?? null}::uuid)
        AND (${status !== 'claims'} OR EXISTS (SELECT 1 FROM service.service_contract_claim cl WHERE cl.repair_order_id = ro.id AND cl.status = 'submitted'))
        AND (${like}::text IS NULL OR ro.ro_number ILIKE ${like} OR v.vin ILIKE ${like} OR c.display_name ILIKE ${like}
             OR iu.stock_number ILIKE ${like} OR concat_ws(' ', v.model_year, v.make, v.model) ILIKE ${like})`;
      const from = sql`FROM service.repair_order ro JOIN master.vehicle v ON v.id = ro.vehicle_id
        LEFT JOIN master.v_customer_list c ON c.id = ro.customer_id LEFT JOIN sales.inventory_unit iu ON iu.id = ro.inventory_unit_id`;
      const [rows, count] = await Promise.all([
        sql<Record<string, unknown>>`
          SELECT ro.id, ro.ro_number, ro.ro_type, ro.status, ro.opened_at, ro.promised_at, ro.grand_total, c.display_name AS customer_name,
                 iu.stock_number, v.vin, concat_ws(' ', v.model_year, v.make, v.model) AS vehicle,
                 (SELECT count(*)::int FROM service.ro_job j WHERE j.repair_order_id = ro.id AND j.status = 'recommended') AS awaiting_approval,
                 (SELECT string_agg(DISTINCT concat_ws(' ', u.first_name, u.last_name), ', ') FROM service.ro_job j
                    JOIN service.ro_job_technician t ON t.ro_job_id = j.id JOIN platform.app_user u ON u.id = t.technician_id
                   WHERE j.repair_order_id = ro.id) AS technicians
          ${from} ${where} ORDER BY ro.opened_at DESC LIMIT ${PAGE} OFFSET ${(page - 1) * PAGE}`.execute(k),
        sql<{ n: number }>`SELECT count(*)::int AS n ${from} ${where}`.execute(k),
      ]);
      return { rows: rows.rows, total: count.rows[0]!.n, page, pageSize: PAGE };
    });
  });

  // My jobs: the signed-in technician's jobs on repair orders still in the shop, the most urgent first
  app.get('/api/service/my-jobs', (req) =>
    inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const { rows } = await sql<Record<string, unknown>>`
        SELECT j.id, j.line_code, j.complaint, j.status, j.sold_hours, (j.cause IS NOT NULL AND j.correction IS NOT NULL) AS notes_done,
               ro.id AS ro_id, ro.ro_number, ro.ro_type, ro.status AS ro_status, ro.promised_at, iu.stock_number,
               concat_ws(' ', v.model_year, v.make, v.model) AS vehicle, c.display_name AS customer_name
          FROM service.ro_job j
          JOIN service.ro_job_technician t ON t.ro_job_id = j.id AND t.technician_id = ${staff.appUserId}
          JOIN service.repair_order ro ON ro.id = j.repair_order_id
          JOIN master.vehicle v ON v.id = ro.vehicle_id
          LEFT JOIN master.v_customer_list c ON c.id = ro.customer_id
          LEFT JOIN sales.inventory_unit iu ON iu.id = ro.inventory_unit_id
         WHERE ro.status IN ('estimate', 'open') AND j.status IN ('recommended', 'approved')
         ORDER BY ro.promised_at NULLS LAST, ro.opened_at, j.line_code
         LIMIT 200`.execute(kysely(db));
      return { rows };
    }));

  // what the RO screens need: technicians to assign, default labor rates, fee kinds
  app.get('/api/service/options', (req) =>
    inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const [techs, rates, rooftop] = await Promise.all([technicians(k), laborRates(k),
        k.selectFrom('platform.dealership').select('sales_tax_rate').where('id', '=', staff.dealershipId).executeTakeFirstOrThrow()]);
      return { technicians: techs, rates, feeCodes: FEE_CODES, taxRate: rooftop.sales_tax_rate ?? '0', canSetRates: has(staff, ['owner', 'manager']) };
    }));

  // the shop's hourly rates: customer-pay, and internal (what recon labor costs a lot car)
  app.post('/api/service/rates', async (req, reply) => {
    const parsed = z.object({ customer: price, internal: price }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, ['owner', 'manager']);
      const k = kysely(db);
      for (const [type, rate] of [['customer', parsed.data.customer], ['internal', parsed.data.internal]] as const) {
        await k.insertInto('service.labor_rate').values({ dealership_id: staff.dealershipId, rate_type: type, hourly_rate: rate, effective_from: sql`CURRENT_DATE` })
          .onConflict((oc) => oc.columns(['dealership_id', 'rate_type', 'effective_from']).doUpdateSet({ hourly_rate: rate })).execute();
      }
      return laborRates(k);
    });
  });

  // a customer's cars: the ones they bought here or we've worked on
  app.get<{ Querystring: { customerId?: string } }>('/api/service/vehicles', (req) => {
    notFound(req.query.customerId ?? '');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const id = req.query.customerId!;
      const { rows } = await sql<{ id: string; vin: string; name: string; last_mileage: number | null }>`
        SELECT v.id, v.vin, concat_ws(' ', v.model_year, v.make, v.model, v.trim) AS name,
               (SELECT max(ro.mileage_in) FROM service.repair_order ro WHERE ro.vehicle_id = v.id) AS last_mileage
          FROM master.vehicle v
         WHERE v.id IN (SELECT vehicle_id FROM master.vehicle_ownership WHERE customer_id = ${id} AND end_date IS NULL
                        UNION SELECT iu.vehicle_id FROM sales.deal d JOIN sales.inventory_unit iu ON iu.id = d.inventory_unit_id
                               WHERE d.buyer_id = ${id} AND d.status = 'finalized')
         ORDER BY v.model_year DESC`.execute(kysely(db));
      return { rows };
    });
  });

  app.post('/api/service/ros', async (req, reply) => {
    const parsed = NewRo.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    let newCustomer: z.infer<typeof CustomerInput> | undefined;
    if (v.roType === 'customer' && !v.customerId) {
      const c = CustomerInput.safeParse(v.newCustomer);
      if (!c.success) return badInput(reply, new z.ZodError(c.error.issues.map((i) => ({ ...i, path: ['newCustomer', ...i.path] }))));
      newCustomer = c.data;
    }
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      let customerId: string | null = null;
      let vehicleId: string;
      let unitId: string | null = null;
      if (v.roType === 'internal') {
        const unit = await k.selectFrom('sales.inventory_unit').select(['id', 'vehicle_id', 'status']).where('id', '=', v.inventoryUnitId!).executeTakeFirst();
        if (!unit) throw new HttpError(404, 'unit_not_found');
        if (['sold', 'wholesaled'].includes(unit.status)) throw new HttpError(409, 'unit_sold');
        [unitId, vehicleId] = [unit.id, unit.vehicle_id];
      } else {
        customerId = v.customerId
          ? (await k.selectFrom('master.customer').select('id').where('id', '=', v.customerId).executeTakeFirst())?.id ?? null
          : (await createCustomer(k, staff.dealershipId, newCustomer!)).id;
        if (!customerId) throw new HttpError(404, 'customer_not_found');
        if (v.vehicleId) {
          // master.vehicle is shared by every rooftop: the id must be a car this rooftop knows
          const { rows: [known] } = await sql<{ id: string }>`
            SELECT id FROM master.vehicle v WHERE v.id = ${v.vehicleId}
               AND (EXISTS (SELECT 1 FROM master.vehicle_ownership o WHERE o.vehicle_id = v.id)
                    OR EXISTS (SELECT 1 FROM sales.inventory_unit iu WHERE iu.vehicle_id = v.id))`.execute(k);
          if (!known) throw new HttpError(404, 'vehicle_not_found');
          vehicleId = known.id;
        } else {
          const nv = v.vehicle!;
          // an existing VIN keeps its year, make and model
          await k.insertInto('master.vehicle').values({ vin: nv.vin, model_year: nv.modelYear, make: nv.make, model: nv.model })
            .onConflict((oc) => oc.column('vin').doNothing()).execute();
          vehicleId = (await k.selectFrom('master.vehicle').select('id').where('vin', '=', nv.vin).executeTakeFirstOrThrow()).id;
        }
        const owns = await k.selectFrom('master.vehicle_ownership').select('id').where('vehicle_id', '=', vehicleId).where('customer_id', '=', customerId)
          .where('end_date', 'is', null).executeTakeFirst();
        if (!owns) await k.insertInto('master.vehicle_ownership').values({ vehicle_id: vehicleId, customer_id: customerId }).execute();
      }
      // the customer's appointment, still open, for this customer: the RO points at it and it's done
      const appt = v.appointmentId && customerId
        ? await k.updateTable('service.service_appointment').set({ status: 'converted', vehicle_id: vehicleId, updated_at: sql`now()` })
          .where('id', '=', v.appointmentId).where('customer_id', '=', customerId).where('status', 'in', ['scheduled', 'confirmed', 'arrived'])
          .returning('id').executeTakeFirst()
        : undefined;
      if (v.appointmentId && !appt) throw new HttpError(409, 'appointment_not_open');
      const { rows: [n] } = await sql<{ n: string }>`SELECT platform.next_document_number('repair_order')::text AS n`.execute(k);
      const rates = await laborRates(k);
      const ro = await k.insertInto('service.repair_order').values({
        dealership_id: staff.dealershipId, ro_number: `R${n!.n}`, ro_type: v.roType, customer_id: customerId, vehicle_id: vehicleId,
        inventory_unit_id: unitId, appointment_id: appt?.id ?? null, advisor_id: staff.appUserId, status: 'estimate', mileage_in: v.mileageIn ?? null,
        promised_at: v.promisedAt ? sql`(${v.promisedAt}::timestamp AT TIME ZONE (SELECT timezone FROM platform.dealership WHERE id = ${staff.dealershipId}))` : null,
      }).returning(['id', 'ro_number']).executeTakeFirstOrThrow();
      await k.insertInto('service.ro_job').values({
        repair_order_id: ro.id, line_code: 'A', pay_type: v.roType === 'internal' ? 'internal' : 'customer', complaint: v.concern,
        status: v.roType === 'internal' ? 'approved' : 'recommended', sold_hours: '0',
        labor_rate: (v.roType === 'internal' ? rates.internal : rates.customer) ?? '0', labor_sale: '0',
      }).execute();
      await outbox(k, staff.dealershipId, 'service.ro_opened', 'repair_order', ro.id, { roNumber: ro.ro_number, roType: v.roType });
      return { id: ro.id, roNumber: ro.ro_number };
    });
  });

  app.get<{ Params: { id: string } }>('/api/service/ros/:id', (req) => {
    notFound(req.params.id);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      return loadRo(kysely(db), req.params.id, staff);
    });
  });

  // Save the RO: mileage, promised time, the jobs with their parts, and the fees. Until it's invoiced.
  app.post<{ Params: { id: string } }>('/api/service/ros/:id', async (req, reply) => {
    notFound(req.params.id);
    const parsed = RoUpdate.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    let gone: string[] = [];
    const out = await inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (!EDITABLE.includes(ro.status)) throw new HttpError(409, 'ro_locked');
      const internal = ro.ro_type === 'internal';
      v.jobs.forEach((j, i) => {
        if (internal !== (j.payType === 'internal')) {
          throw new HttpError(400, 'invalid_input', [{ path: `jobs.${i}.payType`, message: internal ? 'lot cars are internal work' : "a customer's car can't be internal work" }]);
        }
      });
      const partIds = [...new Set(v.jobs.flatMap((j) => j.parts.map((p) => p.partId)).filter((id): id is string => !!id))];
      const catalog = new Map(partIds.length
        ? (await k.selectFrom('service.part').select(['id', 'is_stocked', 'warranty_months']).where('id', 'in', partIds).execute()).map((p) => [p.id, p])
        : []);
      v.jobs.forEach((j, i) => j.parts.forEach((p, n) => {
        if (p.partId && !catalog.has(p.partId)) throw new HttpError(400, 'invalid_input', [{ path: `jobs.${i}.parts.${n}.partNumber`, message: 'not in the parts catalog' }]);
      }));
      const claimJobs = v.jobs.some((j) => j.payType === 'service_contract');
      if (claimJobs && !v.claim) throw new HttpError(400, 'invalid_input', [{ path: 'claim.contractNumber', message: 'the service contract that pays for it' }]);
      const techIds = new Set((await technicians(k)).map((t) => t.id));
      v.jobs.forEach((j, i) => {
        if (j.technicianId && !techIds.has(j.technicianId)) throw new HttpError(400, 'invalid_input', [{ path: `jobs.${i}.technicianId`, message: 'not a technician here' }]);
      });
      // jobs keep their ids (nothing else points at them yet), and are written fresh with their parts
      const mine = new Set((await k.selectFrom('service.ro_job').select('id').where('repair_order_id', '=', ro.id).execute()).map((j) => j.id));
      await k.deleteFrom('service.ro_job').where('repair_order_id', '=', ro.id).execute();
      // the claim: one per RO, kept while the RO has a service contract on it
      const oldClaim = await k.selectFrom('service.service_contract_claim').select('id').where('repair_order_id', '=', ro.id).executeTakeFirst();
      let claimId: string | null = null;
      if (v.claim && !internal) {
        const c = v.claim;
        const provider = (await vendorFor(k, c.providerId, c.providerName, 'insurance', 'claim.providerName'))!;
        const row = { provider_vendor_id: provider.id, contract_number: c.contractNumber, authorization_number: c.authorizationNumber || null,
          authorized_amount: c.authorizedAmount, deductible: c.deductible };
        claimId = oldClaim
          ? (await k.updateTable('service.service_contract_claim').set(row).where('id', '=', oldClaim.id).returning('id').executeTakeFirstOrThrow()).id
          : (await k.insertInto('service.service_contract_claim').values({ ...row, dealership_id: staff.dealershipId, repair_order_id: ro.id }).returning('id').executeTakeFirstOrThrow()).id;
      } else if (oldClaim) {
        await k.deleteFrom('service.service_contract_claim').where('id', '=', oldClaim.id).execute();
      }
      for (const [i, j] of v.jobs.entries()) {
        const job = await k.insertInto('service.ro_job').values({
          ...(j.id && mine.has(j.id) ? { id: j.id } : {}),
          repair_order_id: ro.id, line_code: String.fromCharCode(65 + i), pay_type: j.payType, status: j.status,
          service_contract_claim_id: j.payType === 'service_contract' ? claimId : null,
          complaint: j.complaint, cause: j.cause || null, correction: j.correction || null,
          declined_reason: j.status === 'declined' ? j.declinedReason || null : null,
          sold_hours: j.hours, labor_rate: j.rate, labor_sale: lineLabor(j),
        }).returning('id').executeTakeFirstOrThrow();
        if (j.parts.length) {
          await k.insertInto('service.part_line').values(j.parts.map((p, n) => ({
            ro_job_id: job.id, line_no: n, part_id: p.partId, part_number: p.partNumber || null, description: p.description, quantity: p.quantity,
            unit_cost: p.unitCost, unit_price: p.unitPrice, taxable: p.taxable, source: p.partId && catalog.get(p.partId)?.is_stocked ? 'stock' : 'purchased',
            warranty_months: p.partId ? catalog.get(p.partId)?.warranty_months ?? null : null,
          }))).execute();
        }
        for (const [n, x] of j.sublets.entries()) {
          const shop = (await vendorFor(k, x.vendorId, x.vendorName, 'mechanic', `jobs.${i}.sublets.${n}.vendorName`))!;
          await k.insertInto('service.sublet_line').values({
            ro_job_id: job.id, vendor_id: shop.id, description: x.description, vendor_invoice_no: x.invoiceNo || null, cost: x.cost, price: x.price,
          }).execute();
        }
        if (j.technicianId) {
          await k.insertInto('service.technician').values({ user_id: j.technicianId, dealership_id: staff.dealershipId, pay_plan: 'flat_rate' })
            .onConflict((oc) => oc.column('user_id').doNothing()).execute();
          await k.insertInto('service.ro_job_technician').values({ ro_job_id: job.id, technician_id: j.technicianId, flagged_hours: j.hours }).execute();
        }
      }
      const kept = (await k.selectFrom('service.ro_job').select('id').where('repair_order_id', '=', ro.id).execute()).map((j) => j.id);
      gone = (await k.deleteFrom('service.ro_job_photo').where('repair_order_id', '=', ro.id)
        .where('ro_job_id', 'not in', kept.length ? kept : ['00000000-0000-0000-0000-000000000000']).returning('id').execute())
        .flatMap((p) => photoKeys(staff.dealershipId, ro.id, p.id));
      await k.deleteFrom('service.ro_fee').where('repair_order_id', '=', ro.id).execute();
      if (v.fees.length && !internal) {
        await k.insertInto('service.ro_fee').values(v.fees.map((f) => ({
          repair_order_id: ro.id, fee_code: f.code, description: f.description || FEE_CODES[f.code], amount: f.amount, taxable: f.taxable,
        }))).execute();
      }
      await k.updateTable('service.repair_order').set({
        mileage_in: v.mileageIn ?? null, mileage_out: v.mileageOut ?? null,
        promised_at: v.promisedAt ? sql`(${v.promisedAt}::timestamp AT TIME ZONE (SELECT timezone FROM platform.dealership WHERE id = ${staff.dealershipId}))` : null,
      }).where('id', '=', ro.id).execute();
      return loadRo(k, ro.id, staff);
    });
    // photos of removed jobs: the files go once the rows are gone for good
    if (gone.length) await files.remove(gone).catch((err) => req.log.warn({ err }, 'job photo files left behind'));
    return out;
  });

  // Photos of what was found (cause) and what was done (correction): one per request, like vehicle photos
  app.post<{ Params: { id: string; jobId: string; kind: string } }>('/api/service/ros/:id/jobs/:jobId/photos/:kind', async (req) => {
    notFound(req.params.id);
    notFound(req.params.jobId);
    const kind = req.params.kind as (typeof PHOTO_KINDS)[number];
    if (!PHOTO_KINDS.includes(kind)) throw new HttpError(404, 'not_found');
    await requireSession(req); // before spending CPU on the image
    if (!req.isMultipart()) throw new HttpError(400, 'no_file');
    const file = await req.file();
    if (!file) throw new HttpError(400, 'no_file');
    if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.mimetype)) throw new HttpError(415, 'not_an_image');
    let input: Buffer;
    try {
      input = await file.toBuffer();
    } catch (err) {
      if ((err as { code?: string }).code === 'FST_REQ_FILE_TOO_LARGE') throw new HttpError(413, 'file_too_large');
      throw err;
    }
    const photo = await toWebp(input);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (!EDITABLE.includes(ro.status)) throw new HttpError(409, 'ro_locked');
      const job = await k.selectFrom('service.ro_job').select('id').where('id', '=', req.params.jobId).where('repair_order_id', '=', ro.id).executeTakeFirst();
      if (!job) throw new HttpError(404, 'not_found');
      const { n } = await k.selectFrom('service.ro_job_photo').select((s) => s.fn.countAll<string>().as('n'))
        .where('ro_job_id', '=', job.id).where('kind', '=', kind).executeTakeFirstOrThrow();
      if (Number(n) >= MAX_JOB_PHOTOS) throw new HttpError(409, 'too_many_photos');
      const { id } = await k.insertInto('service.ro_job_photo').values({
        repair_order_id: ro.id, ro_job_id: job.id, kind, width: photo.width, height: photo.height,
        bytes: photo.large.length + photo.thumb.length, uploaded_by: staff.appUserId,
      }).returning('id').executeTakeFirstOrThrow();
      const [large, thumb] = photoKeys(staff.dealershipId, ro.id, id);
      try {
        await files.put(large!, photo.large);
        await files.put(thumb!, photo.thumb);
      } catch (err) {
        await files.remove(photoKeys(staff.dealershipId, ro.id, id));
        throw err;
      }
      return loadRo(k, ro.id, staff);
    });
  });

  app.post<{ Params: { id: string; photoId: string } }>('/api/service/ros/:id/photos/:photoId/delete', async (req) => {
    notFound(req.params.id);
    notFound(req.params.photoId);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (!EDITABLE.includes(ro.status)) throw new HttpError(409, 'ro_locked');
      const res = await k.deleteFrom('service.ro_job_photo').where('id', '=', req.params.photoId).where('repair_order_id', '=', ro.id).executeTakeFirst();
      if (!res.numDeletedRows) throw new HttpError(404, 'not_found');
      // shortcut: removed before COMMIT; if the commit then fails the row stays with no image (shows broken), rare enough
      await files.remove(photoKeys(staff.dealershipId, ro.id, req.params.photoId));
      return loadRo(k, ro.id, staff);
    });
  });

  // the image itself, for <img src>; the rooftop comes in ?dealership= (tenant.ts)
  app.get<{ Params: { photoId: string; size: string } }>('/api/service/photos/:photoId/:size', (req, reply) => {
    notFound(req.params.photoId);
    const size = PHOTO_SIZES.indexOf(req.params.size as (typeof PHOTO_SIZES)[number]);
    if (size < 0) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const p = await kysely(db).selectFrom('service.ro_job_photo').select(['id', 'repair_order_id']).where('id', '=', req.params.photoId).executeTakeFirst();
      if (!p) throw new HttpError(404, 'not_found');
      const data = await files.get(photoKeys(staff.dealershipId, p.repair_order_id, p.id)[size]!);
      if (!data) throw new HttpError(404, 'not_found');
      return reply.type('image/webp').header('cache-control', 'private, max-age=31536000, immutable').send(data);
    });
  });

  // A technician writes what they found and did (the 2nd and 3rd C) without touching prices
  app.post<{ Params: { id: string; jobId: string } }>('/api/service/ros/:id/jobs/:jobId/story', async (req, reply) => {
    notFound(req.params.id);
    notFound(req.params.jobId);
    const parsed = z.object({ cause: text(2000), correction: text(2000) }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (!EDITABLE.includes(ro.status)) throw new HttpError(409, 'ro_locked');
      const res = await k.updateTable('service.ro_job').set({ cause: parsed.data.cause || null, correction: parsed.data.correction || null })
        .where('id', '=', req.params.jobId).where('repair_order_id', '=', ro.id).executeTakeFirst();
      if (!res.numUpdatedRows) throw new HttpError(404, 'not_found');
      return loadRo(k, ro.id, staff);
    });
  });

  // The customer approved the work as it stands now (customer ROs), or work starts (internal). Again after adding work.
  app.post<{ Params: { id: string } }>('/api/service/ros/:id/approve', async (req, reply) => {
    notFound(req.params.id);
    const parsed = z.object({ method: z.enum(APPROVAL_METHODS).optional() }).safeParse(req.body ?? {});
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (!['estimate', 'open'].includes(ro.status)) throw new HttpError(409, 'wrong_status');
      const cur = await loadRo(k, ro.id, staff);
      if (!cur.jobs.some((j) => j.status === 'approved' || j.status === 'completed')) throw new HttpError(409, 'nothing_approved');
      if (ro.ro_type === 'customer') {
        if (!parsed.data.method) throw new HttpError(400, 'invalid_input', [{ path: 'method', message: 'how the customer approved it' }]);
        await k.updateTable('service.repair_order').set({
          status: 'open', authorized_amount: cur.totals.total, authorization_method: parsed.data.method, authorized_at: sql`now()`,
        }).where('id', '=', ro.id).execute();
      } else {
        await k.updateTable('service.repair_order').set({ status: 'open' }).where('id', '=', ro.id).execute();
      }
      return loadRo(k, ro.id, staff);
    });
  });

  // Work done: every job is approved or declined, and each approved one has its complaint, cause and correction
  app.post<{ Params: { id: string } }>('/api/service/ros/:id/complete', (req) => {
    notFound(req.params.id);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (ro.status !== 'open') throw new HttpError(409, 'wrong_status');
      const cur = await loadRo(k, ro.id, staff);
      const issues: { path: string; message: string }[] = [];
      cur.jobs.forEach((j, i) => {
        if (j.status === 'recommended') issues.push({ path: `jobs.${i}.status`, message: 'approve or decline it' });
        if (j.status === 'approved' || j.status === 'completed') {
          if (!j.cause) issues.push({ path: `jobs.${i}.cause`, message: 'what was found' });
          if (!j.correction) issues.push({ path: `jobs.${i}.correction`, message: 'what was done' });
        }
      });
      if (issues.length) throw new HttpError(409, 'incomplete', issues);
      if (ro.ro_type === 'customer' && money(cur.totals.total).gt(money(ro.authorized_amount ?? '0'))) throw new HttpError(409, 'over_approved');
      await k.updateTable('service.ro_job').set({ status: 'completed' }).where('repair_order_id', '=', ro.id).where('status', '=', 'approved').execute();
      await k.updateTable('service.repair_order').set({ status: 'completed', completed_at: sql`now()` }).where('id', '=', ro.id).execute();
      const done = await loadRo(k, ro.id, staff);
      if (ro.ro_type === 'customer') {
        const channels = autoChannels((await settingsRow(k, staff.dealershipId)).auto_notices, 'vehicle_ready');
        await sql`SAVEPOINT notice`.execute(k);
        try {
          await notifyRo(k, staff.dealershipId, ro.id, 'vehicle_ready', { channels, sentBy: staff.appUserId, amount: done.balance });
          await sql`RELEASE SAVEPOINT notice`.execute(k);
        } catch {
          await sql`ROLLBACK TO SAVEPOINT notice`.execute(k); // a template problem never undoes the work
        }
      }
      return done;
    });
  });

  app.post<{ Params: { id: string } }>('/api/service/ros/:id/reopen', (req) => {
    notFound(req.params.id);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (ro.status !== 'completed') throw new HttpError(409, 'wrong_status');
      await k.updateTable('service.repair_order').set({ status: 'open', completed_at: null }).where('id', '=', ro.id).execute();
      return loadRo(k, ro.id, staff);
    });
  });

  // Invoice (customer): post the sale; a $0 invoice (all goodwill or warranty) closes at once.
  // Post to the car (internal): the work's cost goes onto the car, and the RO closes.
  app.post<{ Params: { id: string } }>('/api/service/ros/:id/invoice', (req) => {
    notFound(req.params.id);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (ro.status !== 'completed') throw new HttpError(409, 'wrong_status');
      const before = await loadRo(k, ro.id, staff);
      if (ro.ro_type !== 'internal' && money(before.totals.total).gt(money(ro.authorized_amount ?? '0'))) throw new HttpError(409, 'over_approved');
      if (before.claim?.authorizedAmount && money(before.totals.claimNet).gt(money(before.claim.authorizedAmount))) throw new HttpError(409, 'over_claim_authorized');
      // shelf parts come off the shelf at their average cost (the RO's own part costs become that average)
      const fromStock = toCents(await takeFromStock(k, staff, ro.id));
      const cur = await loadRo(k, ro.id, staff);
      const t = cur.totals;
      const date = await today(k, staff.dealershipId);
      // what each outside shop billed us for sublet work, by shop
      const owed = new Map<string, string>();
      for (const j of cur.jobs.filter((j) => j.status === 'completed')) {
        for (const x of j.sublets) owed.set(x.vendorNumber, toCents(money(owed.get(x.vendorNumber) ?? '0').plus(money(x.cost))));
      }
      const payable = [...owed].map(([vendor, cost]) => ({ code: 'VENDOR_PAYABLE', control: vendor, credit: cost }));
      if (ro.ro_type === 'internal') {
        const unit = await k.selectFrom('sales.inventory_unit').select(['id', 'stock_number']).where('id', '=', ro.inventory_unit_id!).executeTakeFirstOrThrow();
        if (money(t.shopTotal).gt(0)) {
          await k.insertInto('sales.inventory_cost_entry').values({
            inventory_unit_id: unit.id, cost_type: 'recon', description: `In-house recon, RO #${ro.ro_number}`, amount: t.shopTotal,
          }).execute();
          await post(k, {
            dealershipId: staff.dealershipId, journal: 'RECON', date, sourceType: 'repair_order', sourceId: ro.id,
            description: `In-house recon RO #${ro.ro_number}, stock #${unit.stock_number}`,
            lines: [{ code: 'VEHICLE_INVENTORY', control: unit.stock_number, debit: t.shopTotal },
              { code: 'PARTS_INVENTORY', control: null, credit: fromStock },
              { code: 'RECON_IN_HOUSE_CLEARING', control: unit.stock_number, credit: toCents(money(t.shopTotal).minus(money(t.shopSublet)).minus(money(fromStock))) },
              ...payable],
          });
        }
        await k.updateTable('service.repair_order').set({
          status: 'closed', invoiced_at: sql`now()`, closed_at: sql`now()`, labor_total: t.shopLabor, parts_total: t.shopParts,
          sublet_total: t.shopSublet, fees_total: '0', tax_total: '0', grand_total: t.shopTotal,
        }).where('id', '=', ro.id).execute();
        await outbox(k, staff.dealershipId, 'inventory.unit_updated', 'inventory_unit', unit.id, { reconAdded: t.shopTotal });
      } else {
        const { customer_number } = await k.selectFrom('master.customer').select('customer_number').where('id', '=', ro.customer_id!).executeTakeFirstOrThrow();
        await post(k, {
          dealershipId: staff.dealershipId, journal: 'SERVICE', date, sourceType: 'repair_order', sourceId: ro.id, description: `Repair invoice RO #${ro.ro_number}`,
          lines: [{ code: 'CUSTOMER_CHARGE_RECV', control: customer_number, debit: t.total },
            { code: 'SERVICE_CONTRACT_RECV', control: cur.claim?.providerNumber ?? null, debit: t.claimNet },
            { code: 'SERVICE_LABOR_SALES', control: null, credit: t.labor }, { code: 'SERVICE_PARTS_SALES', control: null, credit: t.parts },
            { code: 'SUBLET_SALES', control: null, credit: toCents(money(t.sublet).plus(money(t.claimSublet))) },
            { code: 'SERVICE_CONTRACT_LABOR', control: null, credit: t.claimLabor }, { code: 'SERVICE_CONTRACT_PARTS', control: null, credit: t.claimParts },
            { code: 'SHOP_FEE_INCOME', control: null, credit: t.fees }, { code: 'SALES_TAX_PAYABLE', control: null, credit: t.tax }],
        });
        await post(k, {
          dealershipId: staff.dealershipId, journal: 'SERVICE', date, sourceType: 'repair_order', sourceId: ro.id, description: `Sublet, RO #${ro.ro_number}`,
          lines: [...[...owed].map(([vendor, cost]) => ({ code: 'SUBLET_COST', control: vendor, debit: cost })), ...payable],
        });
        if (cur.claim) {
          await k.updateTable('service.service_contract_claim').set({ status: 'submitted', submitted_at: date }).where('id', '=', cur.claim.id).execute();
        }
        await post(k, {
          dealershipId: staff.dealershipId, journal: 'SERVICE', date, sourceType: 'repair_order', sourceId: ro.id, description: `Shelf parts used, RO #${ro.ro_number}`,
          lines: [{ code: 'SERVICE_PARTS_COST', control: null, debit: fromStock }, { code: 'PARTS_INVENTORY', control: null, credit: fromStock }],
        });
        const free = !money(t.total).gt(0);
        await k.updateTable('service.repair_order').set({
          status: free ? 'closed' : 'invoiced', invoiced_at: sql`now()`, closed_at: free ? sql`now()` : null,
          labor_total: t.labor, parts_total: t.parts, sublet_total: t.sublet, fees_total: t.fees, tax_total: t.tax, grand_total: t.total,
        }).where('id', '=', ro.id).execute();
        // the next service reminder: this visit replaces any earlier one for the car
        const months = (await settingsRow(k, staff.dealershipId)).maintenance_reminder_months;
        await k.updateTable('service.service_reminder').set({ status: 'dismissed' }).where('vehicle_id', '=', ro.vehicle_id)
          .where('reminder_type', '=', 'maintenance_due').where('status', '=', 'pending').execute();
        if (months > 0) {
          await k.insertInto('service.service_reminder').values({
            dealership_id: staff.dealershipId, customer_id: ro.customer_id!, vehicle_id: ro.vehicle_id, reminder_type: 'maintenance_due',
            due_date: sql<string>`(${date}::date + make_interval(months => ${months}::int))::date`,
          }).execute();
        }
      }
      await outbox(k, staff.dealershipId, 'service.ro_invoiced', 'repair_order', ro.id, { roNumber: ro.ro_number, total: ro.ro_type === 'internal' ? t.shopTotal : t.total });
      return loadRo(k, ro.id, staff);
    });
  });

  // "Texts and emails" card: messages about this RO, and who can be reached (GET); send one now (POST): the estimate
  // with its approval link (work waiting for approval), or "your car is ready" (work done)
  app.get<{ Params: { id: string } }>('/api/service/ros/:id/notify', (req) => {
    notFound(req.params.id);
    return inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const ro = await k.selectFrom('service.repair_order').select(['id', 'customer_id']).where('id', '=', req.params.id).executeTakeFirst();
      if (!ro) throw new HttpError(404, 'not_found');
      const [messages, contacts, person, settings, rooftop] = await Promise.all([
        recentMessages(k).where('related_type', '=', 'repair_order').where('related_id', '=', ro.id).execute(),
        ro.customer_id ? k.selectFrom('master.customer_contact_point').select('channel').where('customer_id', '=', ro.customer_id)
          .where('channel', 'in', ['mobile', 'email']).execute() : [],
        ro.customer_id ? k.selectFrom('master.customer').select('do_not_contact').where('id', '=', ro.customer_id).executeTakeFirst() : undefined,
        settingsRow(k, staff.dealershipId),
        k.selectFrom('platform.dealership').select('phone').where('id', '=', staff.dealershipId).executeTakeFirstOrThrow(),
      ]);
      return {
        messages, doNotContact: !!person?.do_not_contact, rooftopPhone: !!rooftop.phone,
        reachable: { sms: contacts.some((c) => c.channel === 'mobile'), email: contacts.some((c) => c.channel === 'email') },
        channelsOn: { sms: settings.sms_enabled, email: settings.email_enabled },
      };
    });
  });

  app.post<{ Params: { id: string } }>('/api/service/ros/:id/notify', async (req, reply) => {
    notFound(req.params.id);
    const parsed = z.object({
      notice: z.enum(['ro_estimate_approval', 'vehicle_ready']), // the message purposes
      channels: z.array(z.enum(NOTICE_CHANNELS as ['sms', 'email'])).min(1, 'pick text and/or email'),
    }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (ro.ro_type !== 'customer') throw new HttpError(409, 'wrong_status');
      const cur = await loadRo(k, ro.id, staff);
      const notice = parsed.data.notice === 'ro_estimate_approval' ? 'estimate' : 'vehicle_ready';
      if (notice === 'estimate' && (!['estimate', 'open'].includes(ro.status) || !cur.jobs.some((j) => j.status === 'recommended' && j.payType === 'customer'))) {
        throw new HttpError(409, 'nothing_to_approve');
      }
      if (notice === 'vehicle_ready' && !['completed', 'invoiced'].includes(ro.status)) throw new HttpError(409, 'not_done');
      const channels = [...new Set(parsed.data.channels)];
      try {
        const sent = await notifyRo(k, staff.dealershipId, ro.id, notice, {
          channels, sentBy: staff.appUserId, amount: notice === 'estimate' ? estimateTotal(cur).total : cur.balance,
        });
        return { sent: sentReport(channels, sent) };
      } catch (err) {
        if (err instanceof TemplateError) return reply.code(409).send({ error: 'template_incomplete', missing: /\{\{([\w.]+)\}\}/.exec(err.message)?.[1] ?? null });
        throw err;
      }
    });
  });

  // ---- the customer's estimate page (public: the signed link is the key) ----
  const estimateLink = async (token: string) => {
    const id = estimateFromToken(token);
    if (!id) throw new HttpError(404, 'not_found');
    const { rows: [r] } = await pool.query<{ d: string | null }>('SELECT service.ro_dealership($1) AS d', [id]);
    if (!r?.d) throw new HttpError(404, 'not_found');
    return { id, dealershipId: r.d };
  };
  /** what the customer sees: no costs, no technician notes, only their own (customer-pay) work */
  const estimateView = async (k: Kysely<DB>, id: string, dealershipId: string) => {
    const r = await loadRo(k, id, customerSide(dealershipId));
    const d = await k.selectFrom('platform.dealership').select(['name', 'phone']).where('id', '=', dealershipId).executeTakeFirstOrThrow();
    const e = estimateTotal(r);
    return {
      dealership: { name: d.name, phone: d.phone },
      roNumber: r.ro.roNumber, status: r.ro.status, vehicle: [r.vehicle.modelYear, r.vehicle.make, r.vehicle.model].join(' '),
      customer: r.customer?.name ?? '', authorizedAt: r.ro.authorizedAt, authorizedBy: r.ro.authorizedBy,
      jobs: r.jobs.filter((j) => j.payType === 'customer').map((j) => ({
        id: j.id, lineCode: j.lineCode, status: j.status, complaint: j.complaint, price: jobPrice(j),
      })),
      approved: r.totals.total, total: e.total, taxNote: money(r.totals.tax).gt(0) || money(e.tax).gt(0),
      canApprove: ['estimate', 'open'].includes(r.ro.status) && r.jobs.some((j) => j.status === 'recommended' && j.payType === 'customer'),
    };
  };

  app.get<{ Params: { token: string } }>('/api/public/estimates/:token', async (req) => {
    const { id, dealershipId } = await estimateLink(req.params.token);
    return asRooftop(dealershipId, (db) => estimateView(kysely(db), id, dealershipId));
  });

  // The customer approves or declines each job waiting for approval, and types their name; the RO opens with what they approved
  app.post<{ Params: { token: string } }>('/api/public/estimates/:token/approve', async (req, reply) => {
    const { id, dealershipId } = await estimateLink(req.params.token);
    const parsed = z.object({
      approve: z.array(UUID).max(50), decline: z.array(UUID).max(50),
      name: z.string().trim().min(2, 'type your name').max(100),
    }).refine((v) => !v.approve.some((x) => v.decline.includes(x)), { path: ['decline'], message: 'a job can’t be both' }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return asRooftop(dealershipId, async (db) => {
      const k = kysely(db);
      const ro = await lockRo(k, id);
      const waiting = (await k.selectFrom('service.ro_job').select('id').where('repair_order_id', '=', id)
        .where('status', '=', 'recommended').where('pay_type', '=', 'customer').execute()).map((j) => j.id);
      if (!['estimate', 'open'].includes(ro.status) || !waiting.length) throw new HttpError(409, 'cannot_change');
      if ([...v.approve, ...v.decline].some((x) => !waiting.includes(x))) throw new HttpError(409, 'cannot_change');
      if (v.approve.length + v.decline.length !== waiting.length) {
        throw new HttpError(400, 'invalid_input', [{ path: 'approve', message: 'approve or decline each job' }]);
      }
      if (v.approve.length) await k.updateTable('service.ro_job').set({ status: 'approved' }).where('id', 'in', v.approve).execute();
      if (v.decline.length) {
        await k.updateTable('service.ro_job').set({ status: 'declined', declined_reason: 'Declined online' }).where('id', 'in', v.decline).execute();
      }
      const staff = customerSide(dealershipId);
      const cur = await loadRo(k, id, staff);
      if (cur.jobs.some((j) => j.status === 'approved' || j.status === 'completed')) {
        await k.updateTable('service.repair_order').set({
          status: 'open', authorized_amount: cur.totals.total, authorization_method: 'online', authorized_by_name: v.name, authorized_at: sql`now()`,
        }).where('id', '=', id).execute();
      }
      await outbox(k, dealershipId, 'service.estimate_answered', 'repair_order', id, { approved: v.approve.length, declined: v.decline.length });
      return estimateView(k, id, dealershipId);
    });
  });

  app.post<{ Params: { id: string } }>('/api/service/ros/:id/payments', async (req, reply) => {
    notFound(req.params.id);
    const parsed = z.object({
      method: z.enum(RO_PAYMENT_METHODS), amount: price.refine((a) => money(a).gt(0), 'more than 0'), reference: text(50).default(''),
    }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (ro.status !== 'invoiced') throw new HttpError(409, 'wrong_status');
      const cur = await loadRo(k, ro.id, staff);
      if (money(v.amount).gt(money(cur.balance))) throw new HttpError(400, 'invalid_input', [{ path: 'amount', message: `more than the ${usd(cur.balance)} owed` }]);
      const pay = await k.insertInto('service.ro_payment').values({
        repair_order_id: ro.id, method: v.method, amount: v.amount, processor_ref: v.reference || null, received_by: staff.appUserId,
      }).returning('id').executeTakeFirstOrThrow();
      const { customer_number } = await k.selectFrom('master.customer').select('customer_number').where('id', '=', ro.customer_id!).executeTakeFirstOrThrow();
      // shortcut: outside financing is booked as cash like a card swipe; add a receivable per finance company if dealers wait long to be funded
      await post(k, {
        dealershipId: staff.dealershipId, journal: 'CASH', date: await today(k, staff.dealershipId), sourceType: 'ro_payment', sourceId: pay.id,
        description: `Payment on RO #${ro.ro_number}`,
        lines: [{ code: 'CASH', control: customer_number, debit: v.amount }, { code: 'CUSTOMER_CHARGE_RECV', control: customer_number, credit: v.amount }],
      });
      if (money(v.amount).eq(money(cur.balance))) {
        await k.updateTable('service.repair_order').set({ status: 'closed', closed_at: sql`now()` }).where('id', '=', ro.id).execute();
      }
      await outbox(k, staff.dealershipId, 'service.ro_payment_received', 'repair_order', ro.id, { paymentId: pay.id, amount: v.amount });
      return loadRo(k, ro.id, staff);
    });
  });

  // The contract company paid the claim: in full, or less (a short-pay; the rest is written off). One payment per claim.
  app.post<{ Params: { id: string } }>('/api/service/ros/:id/claim-payment', async (req, reply) => {
    notFound(req.params.id);
    const parsed = z.object({
      amount: price, method: z.enum(['check', 'ach', 'credit_card']), reference: text(50).default(''), note: text(200).default(''),
    }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      const cur = await loadRo(k, ro.id, staff);
      const claim = cur.claim;
      if (!claim || claim.status !== 'submitted') throw new HttpError(409, 'wrong_status');
      const owed = money(cur.totals.claimNet);
      if (money(v.amount).gt(owed)) throw new HttpError(400, 'invalid_input', [{ path: 'amount', message: `more than the ${usd(cur.totals.claimNet)} claimed` }]);
      const short = toCents(owed.minus(money(v.amount)));
      if (money(short).gt(0) && !v.note) throw new HttpError(400, 'invalid_input', [{ path: 'note', message: 'why they paid less' }]);
      const date = await today(k, staff.dealershipId);
      const ctl = claim.providerNumber;
      await post(k, {
        dealershipId: staff.dealershipId, journal: 'CASH', date, sourceType: 'service_contract_claim', sourceId: claim.id,
        description: `Claim paid, contract ${claim.contractNumber}, RO #${ro.ro_number}${v.reference ? `, ref ${v.reference}` : ''}`,
        lines: [{ code: 'CASH', control: ctl, debit: v.amount }, { code: 'SERVICE_CONTRACT_SHORTPAY', control: ctl, debit: short },
          { code: 'SERVICE_CONTRACT_RECV', control: ctl, credit: cur.totals.claimNet }],
      });
      await k.updateTable('service.service_contract_claim').set({
        status: money(short).gt(0) ? 'short_paid' : 'paid', paid_amount: v.amount, paid_at: date, denial_reason: v.note || null,
      }).where('id', '=', claim.id).execute();
      await outbox(k, staff.dealershipId, 'service.claim_paid', 'repair_order', ro.id, { claimId: claim.id, amount: v.amount, shortPaid: short, method: v.method });
      return loadRo(k, ro.id, staff);
    });
  });

  app.post<{ Params: { id: string } }>('/api/service/ros/:id/void', (req) => {
    notFound(req.params.id);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const ro = await lockRo(k, req.params.id);
      if (!EDITABLE.includes(ro.status)) throw new HttpError(409, 'wrong_status'); // invoiced: the books already have it
      await k.updateTable('service.repair_order').set({ status: 'voided', closed_at: sql`now()` }).where('id', '=', ro.id).execute();
      return loadRo(k, ro.id, staff);
    });
  });

  // The estimate (before the invoice) or the invoice, as a PDF to print or hand over
  app.get<{ Params: { id: string } }>('/api/service/ros/:id/pdf', (req, reply) => {
    notFound(req.params.id);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const [r, { dealer, logo }] = await Promise.all([loadRo(k, req.params.id, staff), loadDealer(k, staff)]);
      const invoice = ['invoiced', 'closed'].includes(r.ro.status) && r.ro.roType === 'customer';
      const pdf = await Pdf.create(`${invoice ? 'Invoice' : 'Repair order'} ${r.ro.roNumber}`);
      letterhead(pdf, dealer, await embedLogo(pdf, logo));
      // job photos: stored as WebP, which PDFs can't hold, so each goes in as a small JPEG
      const images = new Map<string, PDFImage>();
      for (const id of r.jobs.filter((j) => j.status !== 'declined').flatMap((j) => [...j.photos.cause!, ...j.photos.correction!])) {
        const webp = await files.get(photoKeys(staff.dealershipId, r.ro.id, id)[0]!);
        if (!webp) continue; // file gone: leave it out rather than fail the whole PDF
        images.set(id, await pdf.doc.embedJpg(await sharp(webp).resize({ width: 640, height: 640, fit: 'inside', withoutEnlargement: true }).jpeg({ quality: 75 }).toBuffer()));
      }
      roPdf(pdf, r, invoice, dealer.timezone, images);
      return sendPdf(reply, Buffer.from(await pdf.save()), `${r.ro.roNumber}.pdf`);
    });
  });
}

const PAY_LABELS: Record<string, string> = { customer: 'Customer pay', internal: 'Internal', goodwill: 'Goodwill, no charge', dealer_warranty: 'Our warranty, no charge',
  service_contract: 'Service contract' };
const when = (d: Date | null, timeZone: string) => (d ? new Intl.DateTimeFormat('en-US', { timeZone, month: '2-digit', day: '2-digit', year: 'numeric' }).format(d) : null);

/** a row of up to 5 photos under a label */
function photoRow(pdf: Pdf, label: string, ids: string[], images: Map<string, PDFImage>) {
  const imgs = ids.map((id) => images.get(id)).filter((i) => !!i);
  if (!imgs.length) return;
  const gap = 6, w = (pdf.width - 4 * gap) / 5, h = w * 0.75;
  pdf.ensure(h + 16);
  pdf.text(label, { size: 8 });
  pdf.gap(2);
  imgs.forEach((img, i) => pdf.image(img, pdf.left + i * (w + gap), w, h));
  pdf.gap(h + 6);
}

function roPdf(pdf: Pdf, r: LoadedRo, invoice: boolean, timeZone: string, images: Map<string, PDFImage>) {
  const internal = r.ro.roType === 'internal';
  title(pdf, invoice ? 'REPAIR INVOICE' : internal ? 'INTERNAL REPAIR ORDER' : 'REPAIR ESTIMATE');
  const v = r.vehicle;
  pdf.fields([
    ['RO #', r.ro.roNumber], ['Date', when(r.ro.invoicedAt ?? r.ro.openedAt, timeZone)],
    ['Customer', r.customer?.name], ['Phone', r.customer?.phone ? formatPhone(r.customer.phone) : null],
    ['Vehicle', [v.modelYear, v.make, v.model, v.trim].filter(Boolean).join(' ')], ['VIN', v.vin],
    ['Stock #', v.stockNumber], ['Mileage in / out', [r.ro.mileageIn, r.ro.mileageOut].filter((m) => m != null).join(' / ') || null],
    ['Service advisor', r.ro.advisor],
  ]);
  pdf.rule();
  const shown = r.jobs.filter((j) => j.status !== 'declined');
  for (const j of shown) {
    pdf.heading(`${j.lineCode}. ${j.complaint}${j.status === 'recommended' ? ' (recommended)' : ''}`, 10);
    pdf.fields([['Cause', j.cause], ['Correction', j.correction], ['Pay type', j.payType === 'customer' ? null : PAY_LABELS[j.payType]],
      ['Technician', j.technician]], 1, 9);
    photoRow(pdf, 'Cause photos (what was found)', j.photos.cause!, images);
    photoRow(pdf, 'Correction photos (what was done)', j.photos.correction!, images);
    const charge = j.payType === 'customer' || j.payType === 'service_contract' || internal;
    const rows = [
      ...(money(j.hours).gt(0) ? [['Labor', j.hours + ' h', charge ? usd(j.rate) : '', charge ? usd(lineLabor(j)) : 'no charge']] : []),
      ...j.parts.map((p) => [[p.partNumber, p.description, p.warrantyMonths ? `(${p.warrantyMonths} mo warranty)` : '', internal || p.taxable ? '' : '(no tax)']
        .filter(Boolean).join(' '), money(p.quantity).toString(),
        charge ? usd(internal ? p.unitCost : p.unitPrice) : '', charge ? usd(internal ? toCents(money(p.quantity).times(money(p.unitCost))) : linePrice(p)) : 'no charge']),
      ...j.sublets.map((x) => [`Sublet: ${x.description} (${x.vendorName})`, '', '', charge ? usd(internal ? x.cost : x.price) : 'no charge']),
    ];
    if (rows.length) {
      pdf.table([{ label: 'Item', width: 6 }, { label: 'Qty / hours', width: 1.5, align: 'right' }, { label: 'Price', width: 1.5, align: 'right' },
        { label: 'Amount', width: 1.5, align: 'right' }], rows);
    }
    pdf.gap(4);
  }
  const declined = r.jobs.filter((j) => j.status === 'declined');
  if (declined.length) {
    pdf.heading('Recommended and declined', 10);
    for (const j of declined) pdf.text(`${j.lineCode}. ${j.complaint}${j.declinedReason ? ` (${j.declinedReason})` : ''}`, { size: 9 });
    pdf.gap(4);
  }
  pdf.rule();
  const t = r.totals;
  if (internal) {
    pdf.amount('Labor (internal rate)', usd(t.shopLabor));
    pdf.amount('Parts (cost)', usd(t.shopParts));
    if (money(t.shopSublet).gt(0)) pdf.amount('Sublet (cost)', usd(t.shopSublet));
    pdf.amount('Added to the car\'s cost', usd(t.shopTotal), { bold: true, line: true });
    return;
  }
  pdf.amount('Labor', usd(t.labor));
  pdf.amount('Parts', usd(t.parts));
  if (money(t.sublet).gt(0)) pdf.amount('Sublet', usd(t.sublet));
  for (const f of r.fees) pdf.amount(f.description, usd(f.amount));
  pdf.amount(`Sales tax (${money(r.ro.taxRate).toString()} % on parts${r.fees.some((f) => f.taxable) ? ' and taxable fees' : ''})`, usd(t.tax));
  if (r.claim && money(t.claimTotal).gt(0)) {
    pdf.amount(`Service contract deductible (${r.claim.providerName}, contract ${r.claim.contractNumber})`, usd(t.deductible));
  }
  pdf.amount(invoice ? 'Total' : 'Estimate total', usd(t.total), { bold: true, line: true });
  if (r.claim && money(t.claimNet).gt(0)) pdf.amount(`Billed to ${r.claim.providerName} (not owed by you)`, usd(t.claimNet));
  if (invoice) {
    pdf.amount('Paid', usd(r.paid));
    pdf.amount('Balance due', usd(r.balance), { bold: true });
  } else {
    if (money(t.pending).gt(0)) pdf.amount('Recommended work not yet approved (before tax)', usd(t.pending));
    pdf.gap(10);
    pdf.text('I authorize the work above and the use of the needed parts. Charges past this estimate need my approval first.', { size: 9 });
    pdf.gap(24);
    pdf.signatures(['Customer signature', 'Date']);
  }
}
