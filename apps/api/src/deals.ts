// SPDX-License-Identifier: AGPL-3.0-or-later
// Deal desk: cash, outside-finance and BHPH (buy here, pay here) retail deals.
// A deal starts as a quote on one car (the car shows "pending sale"); the desk sets price, fees, tax,
// down payment and the lender's terms; a manager finalizes it. Finalizing marks the car sold and
// posts one balanced entry (CLAUDE.md rule 6) plus outbox events (rule 7), all in one transaction.
// Trade-in: sales enters the car and the allowance; a manager sets the ACV (what it's really worth).
// At finalize the trade becomes a stock unit at ACV, its payoff is owed to the lienholder, and any
// over-allowance (allowance above ACV) comes off the sale.
// Steps: quote → signed (contracted; the desk is locked) → finalized (sold, posted); outside finance is then
// funded (the lender pays: contracts in transit → bank). A finalized deal can be unwound (every entry reversed).
// The buyer's lead follows the deal: the car goes on their interests, signing marks the lead sold.
// BHPH: the desk sets the loan terms (sales.deal_bhph_terms); finalizing makes the loan (bhph.loan_account, its schedule and
// its origination ledger row) and posts the amount financed to notes receivable. Loans themselves are in loans.ts.
// Paperwork (bill of sale, Buyers Guide, privacy notice, installment contract) is in paperwork.ts. Not yet: F&I products.
import { todayIn } from '@dmsamurai/shared/dates';
import { dealTotals, type DealFee } from '@dmsamurai/shared/deal';
import { FREQUENCIES, planLoan, type Frequency } from '@dmsamurai/shared/loan';
import { VIN } from '@dmsamurai/shared/vin';
import { money, toCents } from '@dmsamurai/shared/money';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import type { DB } from '@dmsamurai/shared/db-types';
import { z } from 'zod';
import { addInterest, createCustomer, CustomerInput, latestLead, LEAD_SOURCES } from './customers.js';
import { kysely } from './kysely.js';
import { HttpError, inDealership, type Staff } from './tenant.js';
import { amount, badInput, calendarDate } from './validate.js';

export const DESK = ['owner', 'manager', 'office', 'sales', 'f_and_i'];      // build and change quotes
const CLOSERS = ['owner', 'manager', 'office', 'f_and_i'];            // finalize: posts to the books
const COST_VIEWERS = ['owner', 'manager', 'office', 'f_and_i'];       // see cost and gross
export const has = (staff: Staff, roles: string[]) => staff.roles.some((r) => roles.includes(r));
export function requireRole(staff: Staff, roles: string[]) {
  if (!has(staff, roles)) throw new HttpError(403, 'not_allowed');
}

const UUID = z.guid();
const price = amount('9999999.99');
const OPEN = ['quote', 'pending', 'contracted', 'funded'] as const;
const SELLABLE = ['available', 'hold', 'in_recon'];                 // cars a quote can be started on

const FEE_CODES = {
  doc_fee: { label: 'Documentation fee', government: false },
  title_fee: { label: 'Title fee', government: true },
  registration_fee: { label: 'Registration', government: true },
  temp_tag_fee: { label: 'Temporary tag', government: true },
  inspection_fee: { label: 'State inspection', government: true },
  other_government: { label: 'Other state fee', government: true },
} as const;

const ListQuery = z.object({
  status: z.enum(['open', 'finalized', 'cancelled', 'all']).default('open'),
  q: z.string().trim().max(100).optional(),
});

const NewDeal = z.object({
  inventoryUnitId: UUID,
  dealType: z.enum(['cash', 'outside_finance', 'bhph']),
  buyerId: UUID.nullable().optional(),
  newBuyer: z.unknown().optional(), // a CustomerInput, checked below
  source: z.enum(LEAD_SOURCES).default('walk_in'), // where a new buyer came from (their lead's source)
}).refine((v) => v.buyerId || v.newBuyer, { path: ['buyerId'], message: 'pick or add the buyer' });

const DealUpdate = z.object({
  dealType: z.enum(['cash', 'outside_finance', 'bhph']),
  sellingPrice: price,
  discount: price.default('0'),
  taxRatePercent: amount('25', 4),
  fees: z.array(z.object({
    code: z.enum(Object.keys(FEE_CODES) as [keyof typeof FEE_CODES]),
    description: z.string().trim().max(100).optional(),
    amount: amount('99999.99'),
    taxable: z.boolean().default(false),
  })).max(20),
  downPayment: price.default('0'),
  paymentMethod: z.enum(['cash', 'check', 'card', 'ach', 'money_order', 'wire']).nullable().optional(),
  contractDate: calendarDate.nullable().optional(),
  odometerOut: z.number().int().min(0).max(2_000_000).nullable().optional(),
  financing: z.object({
    lenderId: UUID.nullable().optional(),
    apr: amount('99.9999', 4).nullable().optional(),
    termMonths: z.number().int().min(1).max(120).nullable().optional(),
    payment: price.nullable().optional(),
    firstPaymentDate: calendarDate.nullable().optional(),
    lenderDiscount: price.nullable().optional(),
    approvalNumber: z.string().trim().max(50).nullable().optional(),
  }).nullable().optional(),
  bhph: z.object({
    apr: amount('99.9999', 4),
    payments: z.number().int().min(1).max(520),
    frequency: z.enum(FREQUENCIES),
    firstDueDate: calendarDate,
    lateFeeAmount: price.nullable().optional(),
    lateFeeGraceDays: z.number().int().min(0).max(60).nullable().optional(),
  }).nullable().optional(),
  tradeTaxCredit: z.boolean().default(true),
  trade: z.object({
    vin: z.string().trim().toUpperCase().regex(VIN, 'must be 17 letters and digits (no I, O or Q)'),
    modelYear: z.number().int().min(1950).max(new Date().getFullYear() + 2),
    make: z.string().trim().min(1).max(50),
    model: z.string().trim().min(1).max(50),
    trim: z.string().trim().max(50).optional(),
    exteriorColor: z.string().trim().max(50).optional(),
    odometer: z.number().int().min(0).max(2_000_000),
    allowance: price,
    acv: price.nullable().optional(),       // managers only; ignored for anyone who can't see cost
    payoff: price.default('0'),
    payoffLender: z.string().trim().max(100).optional(),
    payoffGoodThrough: calendarDate.nullable().optional(),
  }).nullable().optional(),
}).superRefine((v, ctx) => {
  if (v.trade && money(v.trade.payoff).gt(0) && !v.trade.payoffLender) {
    ctx.addIssue({ code: 'custom', path: ['trade', 'payoffLender'], message: 'who is owed the payoff' });
  }
  if (money(v.discount).gt(money(v.sellingPrice))) ctx.addIssue({ code: 'custom', path: ['discount'], message: 'more than the price' });
});

export const today = async (k: Kysely<DB>, dealershipId: string) => {
  const { timezone } = await k.selectFrom('platform.dealership').select('timezone').where('id', '=', dealershipId).executeTakeFirstOrThrow();
  return todayIn(timezone);
};

/** The buyer's lead (started if they have none) gets the car as an interest. */
async function linkLead(k: Kysely<DB>, staff: Staff, buyerId: string, unitId: string, source: string) {
  // a repeat buyer starts a fresh lead: their old one was sold
  const latest = await latestLead(k, buyerId);
  const lead = latest && latest.status !== 'sold' ? latest
    : await k.insertInto('sales.lead').values({ dealership_id: staff.dealershipId, customer_id: buyerId, source, assigned_user_id: staff.appUserId })
      .returning(['id']).executeTakeFirstOrThrow();
  await addInterest(k, staff, lead.id, unitId);
}

/** Signing (or finalizing) sells the lead; undoing it (cancel, unwind) leaves them visited unless another deal still stands. */
async function setLeadSold(k: Kysely<DB>, buyerId: string, sold: boolean) {
  const lead = await latestLead(k, buyerId);
  if (!lead) return;
  if (sold) {
    if (lead.status !== 'sold') await k.updateTable('sales.lead').set({ status: 'sold', lost_reason: null }).where('id', '=', lead.id).execute();
    return;
  }
  const other = await k.selectFrom('sales.deal').select('id').where('buyer_id', '=', buyerId)
    .where('status', 'in', ['contracted', 'funded', 'finalized']).executeTakeFirst();
  // every lead of theirs, not just the newest: an older lead's sale is undone too
  if (!other) await k.updateTable('sales.lead').set({ status: 'shown' }).where('customer_id', '=', buyerId).where('status', '=', 'sold').execute();
}

/** Reverses every entry the deal posted that isn't reversed yet (sale, funding); returns the originals' lines. */
async function reverseDealEntries(k: Kysely<DB>, staff: Staff, dealId: string, date: string, why: string) {
  const entries = await k.selectFrom('platform.accounting_entry as e').select(['e.id', 'e.journal_code', 'e.description'])
    .where('e.source_type', '=', 'deal').where('e.source_id', '=', dealId).where('e.reverses_entry_id', 'is', null)
    .where((w) => w.not(w.exists(w.selectFrom('platform.accounting_entry as r').select('r.id').whereRef('r.reverses_entry_id', '=', 'e.id'))))
    .execute();
  const all: { posting_code: string; debit: string; credit: string }[] = [];
  for (const e of entries) {
    const { id } = await k.insertInto('platform.accounting_entry').values({
      dealership_id: staff.dealershipId, journal_code: e.journal_code, accounting_date: date, source_type: 'deal', source_id: dealId,
      reverses_entry_id: e.id, description: `Reversal (${why}): ${e.description ?? ''}`.trim(),
    }).returning('id').executeTakeFirstOrThrow();
    const lines = await k.selectFrom('platform.accounting_line').select(['posting_code', 'control_number', 'debit', 'credit', 'memo'])
      .where('entry_id', '=', e.id).execute();
    await k.insertInto('platform.accounting_line').values(lines.map((l) => ({
      entry_id: id, posting_code: l.posting_code, control_number: l.control_number, debit: l.credit, credit: l.debit, memo: l.memo,
    }))).execute();
    all.push(...lines);
  }
  return all;
}

export async function outbox(k: Kysely<DB>, dealershipId: string, type: string, aggregate: string, id: string, payload: object) {
  await k.insertInto('platform.outbox_event').values({
    dealership_id: dealershipId, event_type: type, aggregate_type: aggregate, aggregate_id: id, payload: JSON.stringify(payload),
  }).execute();
}

/** Everything the desk shows for one deal; cost and gross only for COST_VIEWERS. */
export async function loadDeal(k: Kysely<DB>, id: string, staff: Staff, allFigures = false) {
  const deal = await k.selectFrom('sales.deal').selectAll().where('id', '=', id).executeTakeFirst();
  if (!deal) throw new HttpError(404, 'not_found');
  const [fees, financing, unit, buyer, salesperson, trade] = await Promise.all([
    k.selectFrom('sales.deal_fee').select(['id', 'fee_code', 'description', 'amount', 'taxable', 'is_government'])
      .where('deal_id', '=', id).orderBy('fee_code').execute(),
    k.selectFrom('sales.deal_outside_financing as f').leftJoin('sales.lender as l', 'l.id', 'f.lender_id')
      .select(['f.lender_id', 'l.name as lender_name', 'f.amount_financed', 'f.apr', 'f.term_months', 'f.payment',
        'f.first_payment_date', 'f.lender_discount', 'f.approval_number'])
      .where('f.deal_id', '=', id).executeTakeFirst(),
    k.selectFrom('sales.v_inventory_list as l').innerJoin('sales.inventory_unit as iu', 'iu.id', 'l.id')
      .leftJoin('sales.lender as fl', 'fl.id', 'iu.floorplan_lender_id')
      .select(['l.id', 'l.stock_number', 'l.status', 'l.vin', 'l.model_year', 'l.make', 'l.model', 'l.trim', 'l.exterior_color',
        'l.odometer_in', 'l.list_price', 'l.min_price', 'l.total_cost', 'l.buyers_guide_type', 'l.main_photo_id',
        'iu.floorplan_amount', 'fl.name as floorplan_lender'])
      .where('l.id', '=', deal.inventory_unit_id).executeTakeFirstOrThrow(),
    k.selectFrom('master.v_customer_list').selectAll().where('id', '=', deal.buyer_id).executeTakeFirstOrThrow(),
    deal.salesperson_id
      ? k.selectFrom('platform.app_user').select(sql<string>`first_name || ' ' || last_name`.as('name'))
        .where('id', '=', deal.salesperson_id).executeTakeFirst()
      : undefined,
    k.selectFrom('sales.deal_trade_in as t').innerJoin('master.vehicle as v', 'v.id', 't.vehicle_id')
      .leftJoin('sales.inventory_unit as iu', 'iu.id', 't.resulting_inventory_unit_id')
      .select(['t.id', 'v.vin', 'v.model_year', 'v.make', 'v.model', 'v.trim', 'v.exterior_color', 't.odometer', 't.allowance',
        't.acv', 't.payoff_amount', 't.payoff_lender', 't.payoff_good_through', 't.resulting_inventory_unit_id', 'iu.stock_number'])
      .where('t.deal_id', '=', id).executeTakeFirst(),
  ]);
  const totals = dealTotals({
    sellingPrice: deal.selling_price, discount: deal.discount, taxRatePercent: deal.sales_tax_rate ?? '0',
    downPayment: deal.total_down, fees: fees.map((f) => ({ amount: f.amount, taxable: f.taxable, government: f.is_government })),
    trade: trade ? { allowance: trade.allowance, payoff: trade.payoff_amount, taxCredit: deal.trade_tax_credit } : null,
  });
  const showCost = allFigures || has(staff, COST_VIEWERS);
  // allowance above what the trade is worth is a discount in disguise: it comes off the gross
  const overAllowance = trade?.acv != null ? money(trade.allowance).minus(money(trade.acv)) : money('0');
  const [payment, bhph, loan, stateRule] = await Promise.all([
    k.selectFrom('sales.deal_payment').select('method').where('deal_id', '=', id).where('payment_type', '=', 'down_payment').executeTakeFirst(),
    k.selectFrom('sales.deal_bhph_terms').selectAll().where('deal_id', '=', id).executeTakeFirst(),
    k.selectFrom('bhph.loan_account').select(['id', 'account_number', 'status']).where('deal_id', '=', id).executeTakeFirst(),
    k.selectFrom('platform.dealership as d').innerJoin('bhph.state_rule as r', 'r.state', 'd.state')
      .select(['r.state', 'r.max_apr', 'r.late_fee_max_amount', 'r.late_fee_max_pct', 'r.late_fee_grace_days'])
      .where('d.id', '=', staff.dealershipId).executeTakeFirst(),
  ]);
  return {
    deal: showCost ? deal : { ...deal, vehicle_cost_snapshot: null, front_gross: null, back_gross: null },
    fees, financing: financing ?? null, buyer, salesperson: salesperson?.name ?? null, totals,
    trade: trade ? (showCost ? trade : { ...trade, acv: null }) : null,
    paymentMethod: payment?.method ?? null,
    unit: showCost ? unit : { ...unit, total_cost: null, min_price: null, floorplan_amount: null, floorplan_lender: null },
    // the gross this deal would make, live on the desk
    gross: showCost
      ? toCents(money(totals.vehiclePrice).plus(money(totals.dealerFees)).minus(money(unit.total_cost ?? '0')).minus(overAllowance))
      : null,
    showCost, canFinalize: has(staff, CLOSERS), canSign: has(staff, DESK), feeCodes: FEE_CODES,
    bhph: bhph ?? null, loan: loan ?? null, stateRule: stateRule ?? null,
    loanPlan: deal.deal_type === 'bhph' ? bhphPlan(bhph, deal.contract_date, totals.balanceDue) : null,
  };
}

/** The schedule and TILA figures for a BHPH deal's terms; null until there are terms, a contract date and an amount to finance. */
export function bhphPlan(t: { apr: string; number_of_payments: number; payment_frequency: string; first_due_date: string } | undefined | null,
  contractDate: string | null, principal: string) {
  if (!t || !contractDate || !money(principal).gt(0) || t.first_due_date <= contractDate) return null;
  return planLoan({ principal, aprPercent: t.apr, payments: t.number_of_payments, frequency: t.payment_frequency as Frequency,
    contractDate, firstDueDate: t.first_due_date });
}

/** What's still missing before the deal can be finalized (empty = ready). */
function missing(d: Awaited<ReturnType<typeof loadDeal>>, odometerIn: number | null): string[] {
  const out: string[] = [];
  if (!d.deal.contract_date) out.push('contract date');
  if (d.deal.odometer_out == null) out.push('odometer at sale');
  else if (odometerIn != null && d.deal.odometer_out < odometerIn) out.push('odometer at sale (lower than when it was bought)');
  if (money(d.totals.downPayment).gt(0) && !d.paymentMethod) out.push('how the down payment was paid');
  if (d.deal.deal_type === 'cash' && !money(d.totals.balanceDue).isZero()) out.push('payment in full (cash deals collect the whole total)');
  if (d.trade && d.trade.acv == null) out.push("the trade-in's ACV (a manager appraises the trade)");
  if (d.deal.deal_type === 'outside_finance') {
    const f = d.financing;
    if (!f?.lender_id) out.push('lender');
    if (!f?.term_months || !f.payment || money(f.payment).isZero()) out.push('term and payment from the lender');
    if (!money(d.totals.balanceDue).gt(0)) out.push('an amount to finance');
  }
  if (d.deal.deal_type === 'bhph') {
    const t = d.bhph;
    const rule = d.stateRule;
    if (!t) out.push('loan terms (APR, number of payments, first due date)');
    else {
      if (d.deal.contract_date && t.first_due_date <= d.deal.contract_date) out.push('a first due date after the contract date');
      if (rule?.max_apr != null && money(t.apr).gt(money(rule.max_apr))) out.push(`an APR within ${rule.state}'s maximum of ${money(rule.max_apr).toString()} %`);
      if (rule?.late_fee_max_amount != null && t.late_fee_amount != null && money(t.late_fee_amount).gt(money(rule.late_fee_max_amount))) {
        out.push(`a late fee within ${rule.state}'s maximum of $${rule.late_fee_max_amount}`);
      }
      if (rule?.late_fee_grace_days != null && t.late_fee_amount != null && money(t.late_fee_amount).gt(0)
        && (t.late_fee_grace_days ?? 0) < rule.late_fee_grace_days) out.push(`at least ${rule.late_fee_grace_days} grace days before a late fee (${rule.state})`);
    }
    if (!money(d.totals.balanceDue).gt(0)) out.push('an amount to finance');
  }
  return out;
}

export function registerDealRoutes(app: FastifyInstance) {
  app.get('/api/deals', async (req, reply) => {
    const parsed = ListQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { status, q } = parsed.data;
    return inDealership(req, async (db, staff) => {
      let query = kysely(db).selectFrom('sales.v_deal_list');
      if (status === 'open') query = query.where('status', 'in', [...OPEN]);
      else if (status === 'cancelled') query = query.where('status', 'in', ['cancelled', 'unwound']);
      else if (status !== 'all') query = query.where('status', '=', status);
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, '\\$&')}%`;
        query = query.where((w) => w.or([w('deal_number', 'ilike', like), w('stock_number', 'ilike', like), w('buyer_name', 'ilike', like),
          w('vin', 'ilike', like), w(sql<string>`make || ' ' || model`, 'ilike', like)]));
      }
      const rows = await query.selectAll().orderBy('created_at', 'desc').limit(200).execute();
      const showCost = has(staff, COST_VIEWERS);
      return { rows: showCost ? rows : rows.map((r) => ({ ...r, front_gross: null, back_gross: null })), showCost };
    });
  });

  app.get<{ Params: { id: string } }>('/api/deals/:id', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const [d, documents] = await Promise.all([
        loadDeal(k, req.params.id, staff),
        // the rooftop's own documents, for the Paperwork card
        k.selectFrom('sales.custom_document').select(['id', 'title']).orderBy('title').execute(),
      ]);
      return { ...d, missing: missing(d, d.unit.odometer_in), documents };
    });
  });

  // Start a quote on a car for a buyer (existing, or added on the spot)
  app.post('/api/deals', async (req, reply) => {
    const parsed = NewDeal.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    let newBuyer: z.infer<typeof CustomerInput> | undefined;
    if (!parsed.data.buyerId) {
      const b = CustomerInput.safeParse(parsed.data.newBuyer);
      if (!b.success) return badInput(reply, new z.ZodError(b.error.issues.map((i) => ({ ...i, path: ['newBuyer', ...i.path] }))));
      newBuyer = b.data;
    }
    const input = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, DESK);
      const k = kysely(db);
      const unit = await k.selectFrom('sales.inventory_unit').select(['id', 'status', 'list_price', 'odometer_in', 'buyers_guide_type', 'stock_number'])
        .where('id', '=', input.inventoryUnitId).forUpdate().executeTakeFirst();
      if (!unit) throw new HttpError(404, 'not_found');
      if (unit.status === 'pending_sale') throw new HttpError(409, 'unit_on_deal');
      if (!SELLABLE.includes(unit.status)) throw new HttpError(409, 'unit_not_sellable');
      if (!unit.list_price) throw new HttpError(409, 'unit_not_priced');

      const buyerId = input.buyerId
        ? (await k.selectFrom('master.customer').select('id').where('id', '=', input.buyerId).executeTakeFirst())?.id
        : (await createCustomer(k, staff.dealershipId, newBuyer!)).id;
      if (!buyerId) throw new HttpError(404, 'buyer_not_found');
      await linkLead(k, staff, buyerId, unit.id, input.source);

      const rooftop = await k.selectFrom('platform.dealership').select(['default_doc_fee', 'sales_tax_rate', 'state'])
        .where('id', '=', staff.dealershipId).executeTakeFirstOrThrow();
      const { rows: [n] } = await sql<{ n: string }>`SELECT platform.next_document_number('deal')::text AS n`.execute(k);
      const docFee = rooftop.default_doc_fee ?? '0';
      const taxRate = rooftop.sales_tax_rate ?? '0';
      const totals = dealTotals({ sellingPrice: unit.list_price, discount: '0', taxRatePercent: taxRate, downPayment: '0',
        fees: money(docFee).gt(0) ? [{ amount: docFee, taxable: false, government: false }] : [] });
      const deal = await k.insertInto('sales.deal').values({
        dealership_id: staff.dealershipId, deal_number: `D${n!.n}`, deal_type: input.dealType, status: 'quote',
        inventory_unit_id: unit.id, buyer_id: buyerId, salesperson_id: staff.appUserId,
        selling_price: unit.list_price, sales_tax_rate: taxRate, tax_jurisdiction: rooftop.state,
        taxable_amount: totals.taxableAmount, sales_tax: totals.salesTax,
        amount_financed: input.dealType === 'outside_finance' ? totals.balanceDue : null,
        odometer_out: unit.odometer_in, odometer_status: 'actual', buyers_guide_type: unit.buyers_guide_type,
        contract_date: await today(k, staff.dealershipId),
      }).returning(['id', 'deal_number']).executeTakeFirstOrThrow();
      if (money(docFee).gt(0)) {
        await k.insertInto('sales.deal_fee').values({ deal_id: deal.id, fee_code: 'doc_fee', description: FEE_CODES.doc_fee.label, amount: docFee }).execute();
      }
      await k.updateTable('sales.inventory_unit').set({ status: 'pending_sale', updated_at: sql`now()` }).where('id', '=', unit.id).execute();
      await outbox(k, staff.dealershipId, 'inventory.unit_updated', 'inventory_unit', unit.id, { status: 'pending_sale' });
      return { id: deal.id, dealNumber: deal.deal_number };
    });
  });

  // Save the desk: price, fees, tax, down payment, lender terms. Quotes only.
  app.post<{ Params: { id: string } }>('/api/deals/:id', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = DealUpdate.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, DESK);
      const k = kysely(db);
      const deal = await k.selectFrom('sales.deal').select(['id', 'status']).where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!deal) throw new HttpError(404, 'not_found');
      if (deal.status !== 'quote') throw new HttpError(409, 'deal_not_editable');
      if (v.contractDate && v.contractDate > (await today(k, staff.dealershipId))) {
        return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'contractDate', message: "can't be in the future" }] });
      }
      if (v.trade) {
        const sold = await k.selectFrom('sales.deal as dl').innerJoin('sales.inventory_unit as iu', 'iu.id', 'dl.inventory_unit_id')
          .innerJoin('master.vehicle as mv', 'mv.id', 'iu.vehicle_id').select('mv.vin').where('dl.id', '=', deal.id).executeTakeFirstOrThrow();
        if (sold.vin === v.trade.vin) {
          return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'trade.vin', message: "that's the car being sold" }] });
        }
      }

      const fees: DealFee[] = v.fees.map((f) => ({ amount: f.amount, taxable: f.taxable, government: FEE_CODES[f.code].government }));
      const t = dealTotals({
        sellingPrice: v.sellingPrice, discount: v.discount, taxRatePercent: v.taxRatePercent, downPayment: v.downPayment, fees,
        trade: v.trade ? { allowance: v.trade.allowance, payoff: v.trade.payoff, taxCredit: v.tradeTaxCredit } : null,
      });
      if (money(t.balanceDue).lt(0)) {
        return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'downPayment', message: 'more than what is owed' }] });
      }
      const financed = v.dealType === 'cash' ? null : t.balanceDue;

      await k.updateTable('sales.deal').set({
        deal_type: v.dealType, selling_price: v.sellingPrice, discount: v.discount, sales_tax_rate: v.taxRatePercent,
        taxable_amount: t.taxableAmount, sales_tax: t.salesTax, total_down: t.downPayment, amount_financed: financed,
        contract_date: v.contractDate ?? null, odometer_out: v.odometerOut ?? null, trade_tax_credit: v.tradeTaxCredit,
        updated_at: sql`now()`,
      }).where('id', '=', deal.id).execute();

      // the trade: one per deal. Only cost viewers set the ACV; anyone else's save keeps the manager's figure.
      const oldTrade = await k.selectFrom('sales.deal_trade_in').select(['acv']).where('deal_id', '=', deal.id).executeTakeFirst();
      await k.deleteFrom('sales.deal_trade_in').where('deal_id', '=', deal.id).execute();
      if (v.trade) {
        const tr = v.trade;
        // the VIN registry is shared: an existing VIN keeps its year/make/model
        await k.insertInto('master.vehicle').values({
          vin: tr.vin, model_year: tr.modelYear, make: tr.make, model: tr.model, trim: tr.trim || null, exterior_color: tr.exteriorColor || null,
        }).onConflict((oc) => oc.column('vin').doNothing()).execute();
        const veh = await k.selectFrom('master.vehicle').select('id').where('vin', '=', tr.vin).executeTakeFirstOrThrow();
        await k.insertInto('sales.deal_trade_in').values({
          deal_id: deal.id, vehicle_id: veh.id, odometer: tr.odometer, allowance: tr.allowance,
          acv: has(staff, COST_VIEWERS) ? tr.acv ?? null : oldTrade?.acv ?? null,
          payoff_amount: tr.payoff, payoff_lender: money(tr.payoff).gt(0) ? tr.payoffLender || null : null,
          payoff_good_through: tr.payoffGoodThrough ?? null,
        }).execute();
      }

      await k.deleteFrom('sales.deal_fee').where('deal_id', '=', deal.id).execute();
      if (v.fees.length) {
        await k.insertInto('sales.deal_fee').values(v.fees.map((f) => ({
          deal_id: deal.id, fee_code: f.code, description: f.description || FEE_CODES[f.code].label, amount: f.amount,
          taxable: f.taxable, is_government: FEE_CODES[f.code].government,
        }))).execute();
      }

      // the down payment's method is kept on a deal_payment row once the deal is finalized; until then, here
      await k.deleteFrom('sales.deal_payment').where('deal_id', '=', deal.id).execute();
      if (money(t.downPayment).gt(0) && v.paymentMethod) {
        await k.insertInto('sales.deal_payment').values({
          deal_id: deal.id, payment_type: 'down_payment', method: v.paymentMethod, amount: t.downPayment, received_by: staff.appUserId,
        }).execute();
      }

      await k.deleteFrom('sales.deal_outside_financing').where('deal_id', '=', deal.id).execute();
      const f = v.financing;
      if (v.dealType === 'outside_finance' && f?.lenderId) {
        await k.insertInto('sales.deal_outside_financing').values({
          deal_id: deal.id, lender_id: f.lenderId, amount_financed: t.balanceDue, apr: f.apr ?? null,
          term_months: f.termMonths ?? 1, payment: f.payment ?? '0', first_payment_date: f.firstPaymentDate ?? null,
          lender_discount: f.lenderDiscount ?? null, approval_number: f.approvalNumber ?? null, contract_status: 'approved',
        }).execute();
      }
      await k.deleteFrom('sales.deal_bhph_terms').where('deal_id', '=', deal.id).execute();
      const b = v.bhph;
      if (v.dealType === 'bhph' && b) {
        await k.insertInto('sales.deal_bhph_terms').values({
          deal_id: deal.id, apr: b.apr, number_of_payments: b.payments, payment_frequency: b.frequency, first_due_date: b.firstDueDate,
          late_fee_amount: b.lateFeeAmount ?? null, late_fee_grace_days: b.lateFeeGraceDays ?? null,
        }).execute();
      }
      return { ok: true };
    });
  });

  app.post<{ Params: { id: string } }>('/api/deals/:id/cancel', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, DESK);
      const k = kysely(db);
      const deal = await k.selectFrom('sales.deal').select(['id', 'status', 'inventory_unit_id', 'buyer_id']).where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!deal) throw new HttpError(404, 'not_found');
      if (deal.status !== 'quote' && deal.status !== 'contracted') throw new HttpError(409, 'deal_not_editable');
      await k.updateTable('sales.deal').set({ status: 'cancelled', updated_at: sql`now()` }).where('id', '=', deal.id).execute();
      await setLeadSold(k, deal.buyer_id, false);
      await k.updateTable('sales.inventory_unit').set({ status: 'available', updated_at: sql`now()` })
        .where('id', '=', deal.inventory_unit_id).where('status', '=', 'pending_sale').execute();
      await outbox(k, staff.dealershipId, 'inventory.unit_updated', 'inventory_unit', deal.inventory_unit_id, { status: 'available' });
      return { ok: true };
    });
  });

  // Finalize: car sold, sale posted to the books.
  app.post<{ Params: { id: string } }>('/api/deals/:id/finalize', (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, CLOSERS);
      const k = kysely(db);
      const locked = await k.selectFrom('sales.deal').select(['id', 'status', 'inventory_unit_id', 'buyer_id'])
        .where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!locked) throw new HttpError(404, 'not_found');
      if (locked.status !== 'quote' && locked.status !== 'contracted') throw new HttpError(409, 'deal_not_editable');
      await k.selectFrom('sales.inventory_unit').select('id').where('id', '=', locked.inventory_unit_id).forUpdate().execute();

      const d = await loadDeal(k, locked.id, staff, true);
      const todo = missing(d, d.unit.odometer_in);
      if (todo.length) return reply.code(409).send({ error: 'deal_incomplete', missing: todo });

      const t = d.totals;
      const cost = d.unit.total_cost ?? '0';
      const floorplan = d.unit.floorplan_amount && money(d.unit.floorplan_amount).gt(0) ? d.unit.floorplan_amount : '0';
      const discount = d.deal.deal_type === 'outside_finance' ? d.financing?.lender_discount ?? '0' : '0';
      const stock = d.unit.stock_number!; // views type every column as nullable
      const dealNo = d.deal.deal_number;
      const tr = d.trade;
      const acv = tr?.acv ?? '0';
      const overAllowance = tr ? toCents(money(tr.allowance).minus(money(acv))) : '0.00';

      // the trade goes into stock at ACV, waiting for recon
      let tradeStock: string | null = null;
      if (tr) {
        const inStock = await k.selectFrom('sales.inventory_unit as iu').innerJoin('master.vehicle as v', 'v.id', 'iu.vehicle_id')
          .select('iu.stock_number').where('v.vin', '=', tr.vin)
          .where('iu.status', 'not in', ['sold', 'wholesaled', 'returned_to_auction']).executeTakeFirst();
        if (inStock) return reply.code(409).send({ error: 'trade_in_stock', stockNumber: inStock.stock_number });
        const veh = await k.selectFrom('master.vehicle').select('id').where('vin', '=', tr.vin).executeTakeFirstOrThrow();
        for (let tries = 0; !tradeStock && tries < 50; tries++) {
          const { rows: [n] } = await sql<{ n: string }>`SELECT platform.next_document_number('stock')::text AS n`.execute(k);
          const taken = await k.selectFrom('sales.inventory_unit').select('id').where('stock_number', '=', n!.n).executeTakeFirst();
          if (!taken) tradeStock = n!.n;
        }
        if (!tradeStock) throw new HttpError(409, 'stock_number_taken');
        const acq = await k.insertInto('sales.vehicle_acquisition').values({
          dealership_id: staff.dealershipId, vehicle_id: veh.id, source: 'trade_in', seller_customer_id: d.buyer.id,
          purchase_date: d.deal.contract_date!, purchase_price: acv, odometer: tr.odometer, paid_status: 'paid',
        }).returning('id').executeTakeFirstOrThrow();
        const unit = await k.insertInto('sales.inventory_unit').values({
          dealership_id: staff.dealershipId, vehicle_id: veh.id, acquisition_id: acq.id, stock_number: tradeStock,
          status: 'in_recon', odometer_in: tr.odometer, received_date: d.deal.contract_date, base_cost: acv,
        }).returning('id').executeTakeFirstOrThrow();
        await k.updateTable('sales.deal_trade_in').set({ resulting_inventory_unit_id: unit.id }).where('id', '=', tr.id).execute();
        await outbox(k, staff.dealershipId, 'inventory.unit_added', 'inventory_unit', unit.id,
          { stockNumber: tradeStock, vin: tr.vin, status: 'in_recon', listPrice: null, source: 'trade_in' });
      }

      // BHPH: the loan, its schedule and its first ledger row; the amount financed goes to notes receivable
      let loanNo: string | null = null;
      if (d.deal.deal_type === 'bhph') {
        const terms = d.bhph!;
        const plan = d.loanPlan!;
        const { rows: [n] } = await sql<{ n: string }>`SELECT platform.next_document_number('loan')::text AS n`.execute(k);
        loanNo = `L${n!.n}`;
        const unitRow = await k.selectFrom('sales.inventory_unit').select('vehicle_id').where('id', '=', locked.inventory_unit_id).executeTakeFirstOrThrow();
        const loan = await k.insertInto('bhph.loan_account').values({
          dealership_id: staff.dealershipId, account_number: loanNo, deal_id: d.deal.id, borrower_id: locked.buyer_id,
          vehicle_id: unitRow.vehicle_id, contract_date: d.deal.contract_date!, principal: t.balanceDue, apr: terms.apr,
          finance_charge: plan.financeCharge, total_of_payments: plan.totalOfPayments, payment_frequency: terms.payment_frequency,
          payment_amount: plan.payment, number_of_payments: terms.number_of_payments, first_due_date: terms.first_due_date,
          maturity_date: plan.maturityDate, late_fee_amount: terms.late_fee_amount, late_fee_grace_days: terms.late_fee_grace_days,
          principal_balance: t.balanceDue, next_due_date: terms.first_due_date, interest_accrued_through: d.deal.contract_date,
        }).returning('id').executeTakeFirstOrThrow();
        await k.insertInto('bhph.payment_schedule').values(plan.schedule.map((s) => ({
          loan_account_id: loan.id, installment_no: s.n, due_date: s.dueDate, amount_due: s.payment, principal_part: s.principal, interest_part: s.interest,
        }))).execute();
        await k.insertInto('bhph.loan_ledger').values({
          loan_account_id: loan.id, txn_type: 'origination', effective_date: d.deal.contract_date!, principal_delta: t.balanceDue,
          principal_balance_after: t.balanceDue, interest_due_after: '0', fees_due_after: '0', memo: `Deal ${dealNo}`, created_by: staff.appUserId,
        }).execute();
        await outbox(k, staff.dealershipId, 'loan.created', 'loan_account', loan.id,
          { accountNumber: loanNo, dealNumber: dealNo, principal: t.balanceDue, payment: plan.payment, frequency: terms.payment_frequency });
      }

      const { id: entryId } = await k.insertInto('platform.accounting_entry').values({
        dealership_id: staff.dealershipId, journal_code: 'SALES', accounting_date: d.deal.contract_date!,
        source_type: 'deal', source_id: d.deal.id, description: `Deal ${dealNo}, stock #${stock}, ${d.buyer.display_name}`,
      }).returning('id').executeTakeFirstOrThrow();
      const line = (code: string, control: string | null, debit: string, credit: string) =>
        ({ entry_id: entryId, posting_code: code, control_number: control, debit, credit });
      const lines = [
        line('CASH', d.buyer.customer_number, t.downPayment, '0'),
        loanNo
          ? line('BHPH_NOTES_RECV', loanNo, t.balanceDue, '0')
          : line('CONTRACTS_IN_TRANSIT', dealNo, toCents(money(t.balanceDue).minus(money(discount))), '0'),
        line('LENDER_DISCOUNT', dealNo, toCents(money(discount)), '0'),
        line('VEHICLE_SALES_RETAIL', stock, '0', t.vehiclePrice),
        line('DOC_FEE_INCOME', stock, '0', t.dealerFees),
        line('TITLE_FEES_PAYABLE', stock, '0', t.governmentFees),
        line('SALES_TAX_PAYABLE', stock, '0', t.salesTax),
        // the car's cost moves from inventory to cost of sales
        line('VEHICLE_COST_RETAIL', stock, cost, '0'),
        line('VEHICLE_INVENTORY', stock, '0', cost),
        // a floored car is paid off when it's sold
        line('FLOORPLAN_PAYABLE', stock, floorplan, '0'),
        line('BANK', stock, '0', floorplan),
        // trade-in: into inventory at ACV; over-allowance comes off the sale (under-allowance adds to it);
        // the payoff is owed to the buyer's lienholder
        line('VEHICLE_INVENTORY', tradeStock, acv, '0'),
        line('VEHICLE_SALES_RETAIL', stock, money(overAllowance).gt(0) ? overAllowance : '0', money(overAllowance).lt(0) ? toCents(money(overAllowance).neg()) : '0'),
        line('TRADE_PAYOFF_PAYABLE', dealNo, '0', t.tradePayoff),
      ].filter((l) => !money(l.debit).isZero() || !money(l.credit).isZero());
      await k.insertInto('platform.accounting_line').values(lines).execute();

      const frontGross = toCents(money(t.vehiclePrice).plus(money(t.dealerFees)).minus(money(cost)).minus(money(overAllowance)));
      await k.updateTable('sales.deal').set({
        status: 'finalized', finalized_at: sql`now()`, delivered_at: sql`now()`, vehicle_cost_snapshot: cost,
        front_gross: frontGross, back_gross: toCents(money('0').minus(money(discount))), updated_at: sql`now()`,
      }).where('id', '=', d.deal.id).execute();
      await k.updateTable('sales.inventory_unit').set({
        status: 'sold', sold_date: d.deal.contract_date, updated_at: sql`now()`,
        ...(floorplan !== '0' ? { floorplan_amount: '0' } : {}),
      }).where('id', '=', locked.inventory_unit_id).execute();

      await setLeadSold(k, locked.buyer_id, true);
      await outbox(k, staff.dealershipId, 'deal.finalized', 'deal', d.deal.id, { dealNumber: dealNo, stockNumber: stock, dealType: d.deal.deal_type });
      await outbox(k, staff.dealershipId, 'inventory.unit_sold', 'inventory_unit', locked.inventory_unit_id, { stockNumber: stock, soldDate: d.deal.contract_date });
      return { ok: true, frontGross, tradeStockNumber: tradeStock, loanNumber: loanNo };
    });
  });

  // Sign: the buyer signed the contract. The desk locks (a closer can reopen it); the lead is sold.
  app.post<{ Params: { id: string } }>('/api/deals/:id/sign', (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, DESK);
      const k = kysely(db);
      const deal = await k.selectFrom('sales.deal').select(['id', 'status', 'buyer_id', 'deal_number']).where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!deal) throw new HttpError(404, 'not_found');
      if (deal.status !== 'quote') throw new HttpError(409, 'deal_not_editable');
      const d = await loadDeal(k, deal.id, staff, true);
      const todo = missing(d, d.unit.odometer_in);
      if (todo.length) return reply.code(409).send({ error: 'deal_incomplete', missing: todo });
      await k.updateTable('sales.deal').set({ status: 'contracted', updated_at: sql`now()` }).where('id', '=', deal.id).execute();
      await setLeadSold(k, deal.buyer_id, true);
      await outbox(k, staff.dealershipId, 'deal.contracted', 'deal', deal.id, { dealNumber: deal.deal_number });
      return { ok: true };
    });
  });

  // Reopen a signed deal to change it (back to quote). Closers only: the signed terms change.
  app.post<{ Params: { id: string } }>('/api/deals/:id/reopen', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, CLOSERS);
      const k = kysely(db);
      const deal = await k.selectFrom('sales.deal').select(['id', 'status']).where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!deal) throw new HttpError(404, 'not_found');
      if (deal.status !== 'contracted') throw new HttpError(409, 'deal_not_signed');
      await k.updateTable('sales.deal').set({ status: 'quote', updated_at: sql`now()` }).where('id', '=', deal.id).execute();
      return { ok: true };
    });
  });

  // Funded: the outside lender paid the contract. Contracts in transit → bank.
  app.post<{ Params: { id: string } }>('/api/deals/:id/funded', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, CLOSERS);
      const k = kysely(db);
      const deal = await k.selectFrom('sales.deal').select(['id', 'status', 'deal_type', 'deal_number', 'funded_at'])
        .where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!deal) throw new HttpError(404, 'not_found');
      if (deal.status !== 'finalized' || deal.deal_type !== 'outside_finance' || deal.funded_at) throw new HttpError(409, 'deal_not_fundable');
      // what the lender owes is what the sale put in contracts in transit
      const { owed } = await k.selectFrom('platform.accounting_line as l').innerJoin('platform.accounting_entry as e', 'e.id', 'l.entry_id')
        .select((s) => s.fn.coalesce(s.fn.sum<string>(sql`l.debit - l.credit`), sql<string>`0`).as('owed'))
        .where('e.source_type', '=', 'deal').where('e.source_id', '=', deal.id).where('l.posting_code', '=', 'CONTRACTS_IN_TRANSIT')
        .executeTakeFirstOrThrow();
      const amount = toCents(money(String(owed)));
      const date = await today(k, staff.dealershipId);
      if (money(amount).gt(0)) {
        const { id: entryId } = await k.insertInto('platform.accounting_entry').values({
          dealership_id: staff.dealershipId, journal_code: 'CASH', accounting_date: date, source_type: 'deal', source_id: deal.id,
          description: `Deal ${deal.deal_number} funded by the lender`,
        }).returning('id').executeTakeFirstOrThrow();
        await k.insertInto('platform.accounting_line').values([
          { entry_id: entryId, posting_code: 'BANK', control_number: deal.deal_number, debit: amount, credit: '0' },
          { entry_id: entryId, posting_code: 'CONTRACTS_IN_TRANSIT', control_number: deal.deal_number, debit: '0', credit: amount },
        ]).execute();
      }
      await k.updateTable('sales.deal').set({ funded_at: sql`now()`, updated_at: sql`now()` }).where('id', '=', deal.id).execute();
      await k.updateTable('sales.deal_outside_financing').set({ contract_status: 'funded' }).where('deal_id', '=', deal.id).execute();
      await outbox(k, staff.dealershipId, 'deal.funded', 'deal', deal.id, { dealNumber: deal.deal_number, amount });
      return { ok: true, amount };
    });
  });

  // Unwind a sold deal: every entry reversed, the car back in stock, the trade-in (if untouched) out of stock.
  app.post<{ Params: { id: string } }>('/api/deals/:id/unwind', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = z.object({ reason: z.string().trim().min(3).max(500) }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, CLOSERS);
      const k = kysely(db);
      const deal = await k.selectFrom('sales.deal').select(['id', 'status', 'inventory_unit_id', 'buyer_id', 'deal_number'])
        .where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!deal) throw new HttpError(404, 'not_found');
      if (deal.status !== 'finalized') throw new HttpError(409, 'deal_not_finalized');

      // the trade-in can only leave stock if nothing has happened to it since
      const trade = await k.selectFrom('sales.deal_trade_in as t').leftJoin('sales.inventory_unit as iu', 'iu.id', 't.resulting_inventory_unit_id')
        .select(['t.id', 'iu.id as unit_id', 'iu.stock_number', 'iu.status', 'iu.acquisition_id']).where('t.deal_id', '=', deal.id).executeTakeFirst();
      if (trade?.unit_id) {
        const used = await sql<{ n: number }>`SELECT
            (SELECT count(*) FROM sales.deal WHERE inventory_unit_id = ${trade.unit_id})
          + (SELECT count(*) FROM sales.inventory_cost_entry WHERE inventory_unit_id = ${trade.unit_id})
          + (SELECT count(*) FROM sales.inventory_photo WHERE inventory_unit_id = ${trade.unit_id})
          + (SELECT count(*) FROM sales.recon_order WHERE inventory_unit_id = ${trade.unit_id})
          + (SELECT count(*) FROM service.repair_order WHERE inventory_unit_id = ${trade.unit_id})
          + (SELECT count(*) FROM sales.title_record WHERE inventory_unit_id = ${trade.unit_id}) AS n`.execute(k);
        if (used.rows[0]!.n > 0) return reply.code(409).send({ error: 'trade_has_history', stockNumber: trade.stock_number });
      }

      // a BHPH loan can be undone only before anything happened on it (a payment, a late fee)
      const loan = await k.selectFrom('bhph.loan_account').select(['id', 'account_number', 'principal_balance'])
        .where('deal_id', '=', deal.id).forUpdate().executeTakeFirst();
      if (loan) {
        const activity = await k.selectFrom('bhph.loan_ledger').select('id').where('loan_account_id', '=', loan.id)
          .where('txn_type', '!=', 'origination').executeTakeFirst();
        if (activity) return reply.code(409).send({ error: 'loan_has_activity', accountNumber: loan.account_number });
      }

      const date = await today(k, staff.dealershipId);
      if (loan) {
        await k.insertInto('bhph.loan_ledger').values({
          loan_account_id: loan.id, txn_type: 'adjustment', effective_date: date, principal_delta: toCents(money(loan.principal_balance).neg()),
          principal_balance_after: '0', interest_due_after: '0', fees_due_after: '0', memo: `Deal ${deal.deal_number} unwound`, created_by: staff.appUserId,
        }).execute();
        await k.updateTable('bhph.loan_account').set({ status: 'closed', closed_at: date, next_due_date: null, days_past_due: 0 })
          .where('id', '=', loan.id).execute();
        await outbox(k, staff.dealershipId, 'loan.closed', 'loan_account', loan.id, { accountNumber: loan.account_number, reason: 'deal_unwound' });
      }
      const lines = await reverseDealEntries(k, staff, deal.id, date, `deal ${deal.deal_number} unwound`);
      // a floored car's payoff is owed again
      const floorplan = lines.filter((l) => l.posting_code === 'FLOORPLAN_PAYABLE').reduce((a, l) => a.plus(money(l.debit)), money('0'));
      await k.updateTable('sales.inventory_unit').set({
        status: 'available', sold_date: null, updated_at: sql`now()`, ...(floorplan.gt(0) ? { floorplan_amount: toCents(floorplan) } : {}),
      }).where('id', '=', deal.inventory_unit_id).execute();
      if (trade?.unit_id) {
        await k.updateTable('sales.deal_trade_in').set({ resulting_inventory_unit_id: null }).where('id', '=', trade.id).execute();
        await k.deleteFrom('sales.inventory_unit').where('id', '=', trade.unit_id).execute();
        if (trade.acquisition_id) await k.deleteFrom('sales.vehicle_acquisition').where('id', '=', trade.acquisition_id).execute();
        await outbox(k, staff.dealershipId, 'inventory.unit_deleted', 'inventory_unit', trade.unit_id, { stockNumber: trade.stock_number });
      }
      await k.updateTable('sales.deal').set({ status: 'unwound', updated_at: sql`now()` }).where('id', '=', deal.id).execute();
      // the buyer gives the car back: their temp tag is dead, and the next sale starts its own buyer's title
      await k.updateTable('sales.temp_tag').set({ voided_at: sql`now()`, void_reason: 'deal unwound' })
        .where('deal_id', '=', deal.id).where('voided_at', 'is', null).execute();
      await k.deleteFrom('sales.title_record').where('inventory_unit_id', '=', deal.inventory_unit_id).where('direction', '=', 'outbound').execute();
      await setLeadSold(k, deal.buyer_id, false);
      await k.insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'deal', record_id: deal.id, action: 'update',
        changed_fields: JSON.stringify({ status: 'unwound', reason: parsed.data.reason, reversed_lines: lines.length }),
      }).execute();
      await outbox(k, staff.dealershipId, 'deal.unwound', 'deal', deal.id, { dealNumber: deal.deal_number });
      await outbox(k, staff.dealershipId, 'inventory.unit_updated', 'inventory_unit', deal.inventory_unit_id, { status: 'available' });
      return { ok: true };
    });
  });

  // Home chart: finalized deals per month, the last 12 months (this one included), empty months as 0.
  // Gross only for COST_VIEWERS.
  app.get('/api/deals/monthly', (req) =>
    inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const thisMonth = (await today(k, staff.dealershipId)).slice(0, 7) + '-01';
      const { rows } = await sql<{ month: string; sold: number; front_gross: string }>`
        SELECT to_char(m, 'YYYY-MM') AS month, count(d.id)::int AS sold, coalesce(sum(d.front_gross), 0)::text AS front_gross
          FROM generate_series(${thisMonth}::date - interval '11 months', ${thisMonth}::date, interval '1 month') AS m
          LEFT JOIN sales.deal d ON d.status = 'finalized' AND date_trunc('month', d.contract_date) = m
         GROUP BY m ORDER BY m`.execute(k);
      const showCost = has(staff, COST_VIEWERS);
      return { months: rows.map((r) => ({ month: r.month, sold: r.sold, frontGross: showCost ? r.front_gross : null })), showCost };
    }));

  // Home pies: leads (by status, by source) and deals (by status) started in the last 90 days at this rooftop
  app.get('/api/deals/pipeline', (req) =>
    inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const since = `${await today(k, staff.dealershipId)}`;
      const count = (table: 'sales.lead' | 'sales.deal', col: 'status' | 'source', at: 'received_at' | 'created_at') =>
        sql<{ key: string; n: number }>`SELECT ${sql.ref(col)} AS key, count(*)::int AS n FROM ${sql.table(table)}
          WHERE ${sql.ref(at)} >= ${since}::date - 90 ${table === 'sales.lead' ? sql`AND status <> 'duplicate'` : sql``}
          GROUP BY 1 ORDER BY 2 DESC`.execute(k).then((r) => r.rows);
      const [leadStatus, leadSource, dealStatus] = await Promise.all([
        count('sales.lead', 'status', 'received_at'), count('sales.lead', 'source', 'received_at'), count('sales.deal', 'status', 'created_at'),
      ]);
      return { days: 90, leadStatus, leadSource, dealStatus };
    }));

  // Finance sources for outside-finance deals (the group's own list plus shared ones)
  app.get('/api/lenders', (req) =>
    inDealership(req, (db) => kysely(db).selectFrom('sales.lender').select(['id', 'name', 'lender_type'])
      .where('lender_type', '<>', 'floorplan').where('is_active', '=', true).orderBy('name').execute()));

  app.post('/api/lenders', async (req, reply) => {
    const parsed = z.object({
      name: z.string().trim().min(1).max(100),
      lenderType: z.enum(['bank', 'credit_union', 'subprime', 'other']),
    }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, DESK);
      const { rows: [l] } = await sql<{ id: string }>`
        INSERT INTO sales.lender (organization_id, name, lender_type)
        VALUES (platform.current_organization_id(), ${parsed.data.name}, ${parsed.data.lenderType}) RETURNING id`.execute(kysely(db));
      return { id: l!.id };
    });
  });
}
