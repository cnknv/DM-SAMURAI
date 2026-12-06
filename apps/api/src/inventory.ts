// SPDX-License-Identifier: AGPL-3.0-or-later
// Inventory (build step 2): list & aging, KPIs, unit detail, buying a car, price/status changes and
// added costs. Purchases and costs post a balanced accounting entry in the same transaction
// (CLAUDE.md rule 6) and an outbox event for other systems (rule 7).
// Everyone at the rooftop can see the lot; only owner/manager/office see cost and gross and make changes.
import { todayIn } from '@dmsamurai/shared/dates';
import { FUEL_TYPES } from '@dmsamurai/shared/vin';
import { money } from '@dmsamurai/shared/money';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import type { DB } from '@dmsamurai/shared/db-types';
import { z } from 'zod';
import { kysely } from './kysely.js';
import { keys as photoKeys } from './photos.js';
import { files } from './storage.js';
import { HttpError, inDealership, type Staff } from './tenant.js';
import { amount, badInput, calendarDate } from './validate.js';

const EDITORS = ['owner', 'manager', 'office'];
const canEdit = (staff: Staff) => staff.roles.some((r) => EDITORS.includes(r));
function requireEditor(staff: Staff) {
  if (!canEdit(staff)) throw new HttpError(403, 'not_allowed');
}

const IN_STOCK = ['in_transit', 'in_recon', 'available', 'hold', 'pending_sale'] as const;
const STATUS_FILTERS = ['in_stock', ...IN_STOCK, 'sold', 'wholesaled', 'all'] as const;
// statuses a person sets by hand; pending/sold/wholesaled come from deals
const SETTABLE_STATUS = ['in_transit', 'in_recon', 'available', 'hold'] as const;
const SORTS = {
  age: ['days_in_stock', 'desc'], stock: ['stock_number', 'asc'], price: ['list_price', 'desc'], year: ['model_year', 'desc'],
} as const;
const COST_ONLY = ['total_cost', 'potential_gross', 'min_price'] as const;

const UUID = z.guid();
const VIN = z.string().trim().toUpperCase().regex(/^[A-HJ-NPR-Z0-9]{17}$/, 'must be 17 letters and digits (no I, O or Q)');
const text = (max: number) => z.string().trim().max(max);
const optionalText = (max: number) => text(max).transform((v) => v || null).nullable().optional();
const price = amount('9999999.99');

const ListQuery = z.object({
  status: z.enum(STATUS_FILTERS).default('in_stock'),
  q: text(50).optional(),
  sort: z.enum(Object.keys(SORTS) as [keyof typeof SORTS]).default('age'),
  page: z.coerce.number().int().min(1).max(10_000).default(1),
  pageSize: z.coerce.number().int().min(10).max(100).default(25),
});

const AddInput = z.object({
  vin: VIN,
  modelYear: z.number().int().min(1950).max(new Date().getFullYear() + 2),
  make: text(50).min(1),
  model: text(50).min(1),
  trim: optionalText(50),
  bodyStyle: optionalText(50),
  engine: optionalText(50),
  drivetrain: optionalText(30),
  fuelType: z.enum(FUEL_TYPES).nullable().optional(),
  exteriorColor: optionalText(50),
  titleBrand: z.enum(['clean', 'salvage', 'rebuilt', 'flood', 'lemon_buyback', 'hail', 'junk', 'tmu']).default('clean'),
  odometer: z.number().int().min(0).max(2_000_000),
  stockNumber: optionalText(20),
  source: z.enum(['auction', 'online_auction', 'street_purchase', 'wholesaler', 'dealer_trade', 'other']),
  sellerVendorId: UUID.nullable().optional(),
  purchaseDate: calendarDate,
  purchasePrice: price,
  buyerFee: price.default('0'),
  otherFees: price.default('0'),
  paidStatus: z.enum(['paid', 'unpaid', 'floored']),
  floorplanLenderId: UUID.nullable().optional(),
  floorplanAmount: price.nullable().optional(),
  status: z.enum(['in_transit', 'in_recon', 'available']),
  listPrice: price.nullable().optional(),
  lotLocation: optionalText(30),
}).refine((v) => v.paidStatus !== 'floored' || (v.floorplanLenderId && v.floorplanAmount), {
  path: ['floorplanLenderId'], message: 'floored cars need a floorplan company and amount',
});

const UpdateInput = z.object({
  status: z.enum(SETTABLE_STATUS),
  listPrice: price.nullable(),
  minPrice: price.nullable(),
  lotLocation: optionalText(30),
  keysCount: z.number().int().min(0).max(20).nullable(),
  buyersGuideType: z.enum(['as_is', 'implied_only', 'dealer_warranty_full', 'dealer_warranty_limited']),
  dealerWarrantyTerms: optionalText(2000),
});

const CostInput = z.object({
  costType: z.enum(['recon', 'transport', 'auction_fee', 'inspection', 'title_fee', 'gps_device', 'accessory', 'adjustment']),
  description: text(200).min(1),
  amount: amount('999999.99').refine((v) => money(v).gt(0), 'must be more than 0'),
  vendorId: UUID.nullable().optional(),
  paid: z.boolean(), // true: paid now (bank); false: vendor bill to pay later
}).refine((v) => v.paid || v.vendorId, { path: ['vendorId'], message: 'pick the vendor who will bill you' });

/** Post one balanced entry: debit `debitCode`, credit each of `credits` (amounts as strings). */
async function postEntry(k: Kysely<DB>, e: {
  dealershipId: string; journal: string; date: string; sourceType: string; sourceId: string; description: string;
  control: string; debitCode: string; total: string; credits: { code: string; amount: string }[];
}) {
  const { id } = await k.insertInto('platform.accounting_entry').values({
    dealership_id: e.dealershipId, journal_code: e.journal, accounting_date: e.date,
    source_type: e.sourceType, source_id: e.sourceId, description: e.description,
  }).returning('id').executeTakeFirstOrThrow();
  await k.insertInto('platform.accounting_line').values([
    { entry_id: id, posting_code: e.debitCode, control_number: e.control, debit: e.total, credit: '0' },
    ...e.credits.filter((c) => c.amount !== '0' && c.amount !== '0.00')
      .map((c) => ({ entry_id: id, posting_code: c.code, control_number: e.control, debit: '0', credit: c.amount })),
  ]).execute();
}

async function outbox(k: Kysely<DB>, dealershipId: string, type: string, unitId: string, payload: object) {
  await k.insertInto('platform.outbox_event').values({
    dealership_id: dealershipId, event_type: type, aggregate_type: 'inventory_unit', aggregate_id: unitId,
    payload: JSON.stringify(payload),
  }).execute();
}

const today = async (k: Kysely<DB>, dealershipId: string) => {
  const { timezone } = await k.selectFrom('platform.dealership').select('timezone').where('id', '=', dealershipId).executeTakeFirstOrThrow();
  return todayIn(timezone);
};

const pgCode = (err: unknown) => (err as { code?: string; constraint?: string });

// what makes a car part of the dealership's history: such a car can't be deleted
const HISTORY = [
  ['sales.deal', 'inventory_unit_id', 'a deal'],
  ['sales.deal_trade_in', 'resulting_inventory_unit_id', 'came in as a trade-in'],
  ['sales.title_record', 'inventory_unit_id', 'a title record'],
  ['sales.recon_order', 'inventory_unit_id', 'a recon order'],
  ['sales.lead', 'inventory_unit_id', 'a lead'],
  ['bhph.repossession', 'resale_inventory_unit_id', 'a repossession'],
  ['service.repair_order', 'inventory_unit_id', 'a repair order'],
] as const;

export function registerInventoryRoutes(app: FastifyInstance) {
  // Delete a car added by mistake (or one that's simply gone): its purchase and costs are reversed in the
  // books (posted entries are never edited), then the car, its costs, price history and photos are removed.
  app.post<{ Params: { id: string } }>('/api/inventory/:id/delete', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const result = await inDealership(req, async (db, staff) => {
      if (!canEdit(staff)) throw new HttpError(403, 'not_allowed');
      const k = kysely(db);
      const unit = await k.selectFrom('sales.inventory_unit as iu').innerJoin('master.vehicle as v', 'v.id', 'iu.vehicle_id')
        .select(['iu.id', 'iu.stock_number', 'iu.status', 'iu.acquisition_id', 'v.vin', 'v.model_year', 'v.make', 'v.model'])
        .where('iu.id', '=', req.params.id).forUpdate('iu').executeTakeFirst();
      if (!unit) throw new HttpError(404, 'not_found');
      const history: string[] = [];
      for (const [table, column, what] of HISTORY) {
        const { rows } = await sql<{ n: number }>`SELECT count(*)::int AS n FROM ${sql.table(table)} WHERE ${sql.ref(column)} = ${unit.id}`.execute(k);
        if (rows[0]!.n) history.push(what);
      }
      if (history.length) return { blocked: history };

      // reverse every entry the car caused: its purchase and each added cost (not ones already reversed)
      const costIds = (await k.selectFrom('sales.inventory_cost_entry').select('id').where('inventory_unit_id', '=', unit.id).execute()).map((c) => c.id);
      const sources = [...(unit.acquisition_id ? [unit.acquisition_id] : []), ...costIds];
      const entries = sources.length
        ? await k.selectFrom('platform.accounting_entry as e').select(['e.id', 'e.journal_code', 'e.source_type', 'e.source_id', 'e.description'])
          .where('e.source_id', 'in', sources).where('e.source_type', 'in', ['vehicle_acquisition', 'inventory_cost_entry'])
          .where('e.reverses_entry_id', 'is', null)
          .where((w) => w.not(w.exists(w.selectFrom('platform.accounting_entry as r').select('r.id').whereRef('r.reverses_entry_id', '=', 'e.id'))))
          .execute()
        : [];
      const date = await today(k, staff.dealershipId);
      for (const e of entries) {
        const { id } = await k.insertInto('platform.accounting_entry').values({
          dealership_id: staff.dealershipId, journal_code: e.journal_code, accounting_date: date, source_type: e.source_type,
          source_id: e.source_id, reverses_entry_id: e.id, description: `Reversal (car deleted): ${e.description ?? ''}`.trim(),
        }).returning('id').executeTakeFirstOrThrow();
        const lines = await k.selectFrom('platform.accounting_line').select(['posting_code', 'control_number', 'debit', 'credit', 'memo'])
          .where('entry_id', '=', e.id).execute();
        await k.insertInto('platform.accounting_line').values(lines.map((l) => ({
          entry_id: id, posting_code: l.posting_code, control_number: l.control_number, debit: l.credit, credit: l.debit, memo: l.memo,
        }))).execute();
      }

      const photos = (await k.selectFrom('sales.inventory_photo').select('id').where('inventory_unit_id', '=', unit.id).execute()).map((p) => p.id);
      await k.deleteFrom('sales.inventory_unit').where('id', '=', unit.id).execute(); // costs, price history, photo rows cascade
      if (unit.acquisition_id) {
        await k.deleteFrom('sales.vehicle_acquisition').where('id', '=', unit.acquisition_id)
          .where((w) => w.not(w.exists(w.selectFrom('sales.inventory_unit').select('id').where('acquisition_id', '=', unit.acquisition_id)))).execute();
      }
      await k.insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'inventory_unit', record_id: unit.id, action: 'delete',
        changed_fields: JSON.stringify({ stock_number: unit.stock_number, vin: unit.vin, status: unit.status, reversed_entries: entries.length }),
      }).execute();
      await outbox(k, staff.dealershipId, 'inventory.unit_deleted', unit.id, { stockNumber: unit.stock_number, vin: unit.vin });
      return { deleted: { unitId: unit.id, photos, reversed: entries.length, dealershipId: staff.dealershipId } };
    });
    if ('blocked' in result) return reply.code(409).send({ error: 'car_has_history', history: result.blocked });
    // files go only once the delete is committed
    const { unitId, photos, reversed, dealershipId } = result.deleted;
    await files.remove(photos.flatMap((p) => photoKeys(dealershipId, unitId, p))).catch((err) => req.log.warn({ err }, 'photo files left behind'));
    return { ok: true, reversedEntries: reversed };
  });

  app.get('/api/inventory', async (req, reply) => {
    const parsed = ListQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { status, q, sort, page, pageSize } = parsed.data;
    return inDealership(req, async (db, staff) => {
      const k = kysely(db);
      let query = k.selectFrom('sales.v_inventory_list');
      if (status === 'in_stock') query = query.where('in_stock', '=', true);
      else if (status !== 'all') query = query.where('status', '=', status);
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, '\\$&')}%`;
        query = query.where((w) => w.or([
          w('stock_number', 'ilike', like), w('vin', 'ilike', like),
          w(sql<string>`make || ' ' || model || ' ' || coalesce(trim, '')`, 'ilike', like),
          w(sql<string>`model_year::text`, '=', q),
        ]));
      }
      const [col, dir] = SORTS[sort];
      const [rows, count] = await Promise.all([
        query.selectAll().orderBy(col, (ob) => (dir === 'desc' ? ob.desc() : ob.asc()).nullsLast()).orderBy('stock_number')
          .limit(pageSize).offset((page - 1) * pageSize).execute(),
        query.select((s) => s.fn.countAll<string>().as('n')).executeTakeFirstOrThrow(),
      ]);
      const showCost = canEdit(staff);
      return {
        rows: rows.map((r) => (showCost ? r : Object.fromEntries(Object.entries(r).filter(([key]) => !(COST_ONLY as readonly string[]).includes(key))))),
        total: Number(count.n), page, pageSize, showCost,
      };
    });
  });

  app.get('/api/inventory/kpis', (req) =>
    inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const row = await k.selectFrom('sales.v_inventory_kpis').selectAll().executeTakeFirst();
      const kpis = row ?? { in_stock: '0', over_60_days: '0', in_transit: '0', in_recon: '0', stock_cost: '0', avg_days: null, sold_30_days: '0' };
      if (!canEdit(staff)) return { ...kpis, stock_cost: null };
      return kpis;
    }),
  );

  app.get<{ Params: { id: string } }>('/api/inventory/:id', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const unit = await k.selectFrom('sales.v_inventory_list as l')
        .innerJoin('sales.inventory_unit as iu', 'iu.id', 'l.id')
        .innerJoin('master.vehicle as v', 'v.id', 'iu.vehicle_id')
        .selectAll('l')
        .select(['iu.keys_count', 'iu.pack', 'iu.base_cost', 'iu.dealer_warranty_terms', 'iu.listed_online_at',
          'iu.floorplan_amount', 'iu.floorplan_start_date', 'iu.floorplan_curtailment_due',
          'v.body_style', 'v.interior_color', 'v.engine', 'v.transmission', 'v.drivetrain', 'v.fuel_type'])
        .where('l.id', '=', req.params.id).executeTakeFirst();
      if (!unit) throw new HttpError(404, 'not_found');

      const showCost = canEdit(staff);
      const priceHistory = await k.selectFrom('sales.inventory_price_history as h')
        .leftJoin('platform.app_user as u', 'u.id', 'h.changed_by')
        .select(['h.list_price', 'h.changed_at', sql<string | null>`u.first_name || ' ' || u.last_name`.as('changed_by')])
        .where('h.inventory_unit_id', '=', unit.id).orderBy('h.changed_at', 'desc').execute();
      // the deal this car is on (open or finalized), for the "Sell this car" / "Open deal" button
      const deal = (await k.selectFrom('sales.deal').select(['id', 'deal_number', 'status']).where('inventory_unit_id', '=', unit.id)
        .where('status', 'not in', ['cancelled', 'unwound']).orderBy('created_at', 'desc').executeTakeFirst()) ?? null;
      if (!showCost) {
        const { total_cost: _t, potential_gross: _g, min_price: _m, pack: _p, base_cost: _b, floorplan_amount: _f, ...rest } = unit;
        return { unit: rest, priceHistory, showCost, deal };
      }
      const [acquisition, costs] = await Promise.all([
        k.selectFrom('sales.inventory_unit as iu')
          .innerJoin('sales.vehicle_acquisition as a', 'a.id', 'iu.acquisition_id')
          .leftJoin('master.vendor as v', 'v.id', 'a.seller_vendor_id')
          .select(['a.source', 'a.purchase_date', 'a.purchase_price', 'a.buyer_fee', 'a.other_fees', 'a.odometer',
            'a.arbitration_deadline', 'a.paid_status', 'a.auction_name', 'v.name as seller_name'])
          .where('iu.id', '=', unit.id).executeTakeFirst(),
        k.selectFrom('sales.inventory_cost_entry as c')
          .leftJoin('master.vendor as v', 'v.id', 'c.vendor_id')
          .select(['c.id', 'c.cost_type', 'c.description', 'c.amount', 'c.posted_at', 'v.name as vendor_name'])
          .where('c.inventory_unit_id', '=', unit.id).orderBy('c.posted_at', 'desc').execute(),
      ]);
      return { unit, priceHistory, acquisition: acquisition ?? null, costs, showCost, deal };
    });
  });

  // Buying a car: vehicle (shared VIN registry) → acquisition → stock unit → books.
  app.post('/api/inventory', async (req, reply) => {
    const parsed = AddInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const input = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireEditor(staff);
      const k = kysely(db);
      const d = staff.dealershipId;

      await k.insertInto('master.vehicle').values({
        vin: input.vin, model_year: input.modelYear, make: input.make, model: input.model, trim: input.trim ?? null,
        body_style: input.bodyStyle ?? null, exterior_color: input.exteriorColor ?? null, title_brand: input.titleBrand,
        engine: input.engine ?? null, drivetrain: input.drivetrain ?? null, fuel_type: input.fuelType ?? null,
      }).onConflict((oc) => oc.column('vin').doNothing()).execute();
      const vehicle = await k.selectFrom('master.vehicle').select('id').where('vin', '=', input.vin).executeTakeFirstOrThrow();

      const acq = await k.insertInto('sales.vehicle_acquisition').values({
        dealership_id: d, vehicle_id: vehicle.id, source: input.source, seller_vendor_id: input.sellerVendorId ?? null,
        purchase_date: input.purchaseDate, purchase_price: input.purchasePrice, buyer_fee: input.buyerFee,
        other_fees: input.otherFees, odometer: input.odometer, paid_status: input.paidStatus,
      }).returning('id').executeTakeFirstOrThrow();

      const received = input.status === 'in_transit' ? null : await today(k, d);
      // stock #: as typed, or the next free number from the rooftop's counter
      let stock = input.stockNumber;
      for (let tries = 0; !stock && tries < 50; tries++) {
        const { rows: [n] } = await sql<{ n: string }>`SELECT platform.next_document_number('stock')::text AS n`.execute(k);
        const taken = await k.selectFrom('sales.inventory_unit').select('id').where('stock_number', '=', n!.n).executeTakeFirst();
        if (!taken) stock = n!.n;
      }
      if (!stock) throw new HttpError(409, 'stock_number_taken');

      await db.query('SAVEPOINT add_unit');
      let unit: { id: string; base_cost: string };
      try {
        unit = await k.insertInto('sales.inventory_unit').values({
          dealership_id: d, vehicle_id: vehicle.id, acquisition_id: acq.id, stock_number: stock, status: input.status,
          lot_location: input.lotLocation ?? null, odometer_in: input.odometer, received_date: received,
          // exact NUMERIC sum in Postgres, never JS floats
          base_cost: sql<string>`${input.purchasePrice}::numeric + ${input.buyerFee}::numeric + ${input.otherFees}::numeric`,
          list_price: input.listPrice ?? null,
          floorplan_lender_id: input.paidStatus === 'floored' ? input.floorplanLenderId ?? null : null,
          floorplan_amount: input.paidStatus === 'floored' ? input.floorplanAmount ?? null : null,
          floorplan_start_date: input.paidStatus === 'floored' ? input.purchaseDate : null,
        }).returning(['id', 'base_cost']).executeTakeFirstOrThrow();
      } catch (err) {
        await db.query('ROLLBACK TO SAVEPOINT add_unit');
        const e = pgCode(err);
        if (e.code === '23505' && e.constraint === 'uq_inventory_active_vin') throw new HttpError(409, 'vin_in_stock');
        if (e.code === '23505') throw new HttpError(409, 'stock_number_taken');
        throw err;
      }

      const { rows: [split] } = await sql<{ floored: string; rest: string }>`
        SELECT LEAST(${input.floorplanAmount ?? '0'}::numeric, ${unit.base_cost}::numeric)::text AS floored,
               (${unit.base_cost}::numeric - LEAST(${input.floorplanAmount ?? '0'}::numeric, ${unit.base_cost}::numeric))::text AS rest`.execute(k);
      const credits = input.paidStatus === 'floored'
        ? [{ code: 'FLOORPLAN_PAYABLE', amount: split!.floored }, { code: 'BANK', amount: split!.rest }]
        : [{ code: input.paidStatus === 'paid' ? 'BANK' : 'AUCTION_PAYABLE', amount: unit.base_cost }];
      await postEntry(k, {
        dealershipId: d, journal: 'PURCHASE', date: input.purchaseDate, sourceType: 'vehicle_acquisition', sourceId: acq.id,
        description: `Purchase stock #${stock}`, control: stock, debitCode: 'VEHICLE_INVENTORY', total: unit.base_cost, credits,
      });
      await outbox(k, d, 'inventory.unit_added', unit.id, { stockNumber: stock, vin: input.vin, status: input.status, listPrice: input.listPrice ?? null });
      return { id: unit.id, stockNumber: stock };
    });
  });

  app.post<{ Params: { id: string } }>('/api/inventory/:id', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = UpdateInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const input = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireEditor(staff);
      const k = kysely(db);
      const before = await k.selectFrom('sales.inventory_unit').select(['status', 'list_price', 'received_date'])
        .where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!before) throw new HttpError(404, 'not_found');
      if (!(SETTABLE_STATUS as readonly string[]).includes(before.status)) throw new HttpError(409, 'unit_not_editable');

      const arriving = before.status === 'in_transit' && input.status !== 'in_transit' && !before.received_date;
      await k.updateTable('sales.inventory_unit').set({
        status: input.status, list_price: input.listPrice, min_price: input.minPrice, lot_location: input.lotLocation ?? null,
        keys_count: input.keysCount, buyers_guide_type: input.buyersGuideType,
        dealer_warranty_terms: input.dealerWarrantyTerms ?? null,
        ...(arriving ? { received_date: await today(k, staff.dealershipId) } : {}),
      }).where('id', '=', req.params.id).execute();

      const priceChanged = before.list_price === null ? input.listPrice !== null
        : input.listPrice === null || (await sql<{ same: boolean }>`SELECT ${before.list_price}::numeric = ${input.listPrice}::numeric AS same`.execute(k)).rows[0]?.same === false;
      if (priceChanged || before.status !== input.status) {
        await outbox(k, staff.dealershipId, 'inventory.unit_updated', req.params.id, { status: input.status, listPrice: input.listPrice });
      }
      return { ok: true };
    });
  });

  app.post<{ Params: { id: string } }>('/api/inventory/:id/costs', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = CostInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const input = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireEditor(staff);
      const k = kysely(db);
      const unit = await k.selectFrom('sales.inventory_unit').select(['stock_number', 'status']).where('id', '=', req.params.id).executeTakeFirst();
      if (!unit) throw new HttpError(404, 'not_found');
      if (unit.status === 'sold' || unit.status === 'wholesaled') throw new HttpError(409, 'unit_not_editable');
      const cost = await k.insertInto('sales.inventory_cost_entry').values({
        inventory_unit_id: req.params.id, cost_type: input.costType, description: input.description,
        amount: input.amount, vendor_id: input.vendorId ?? null,
      }).returning('id').executeTakeFirstOrThrow();
      await postEntry(k, {
        dealershipId: staff.dealershipId, journal: 'RECON', date: await today(k, staff.dealershipId),
        sourceType: 'inventory_cost_entry', sourceId: cost.id, description: `${input.description}, stock #${unit.stock_number}`,
        control: unit.stock_number, debitCode: 'VEHICLE_INVENTORY', total: input.amount,
        credits: [{ code: input.paid ? 'BANK' : 'VENDOR_PAYABLE', amount: input.amount }],
      });
      return { id: cost.id };
    });
  });

  // pickers for the forms
  app.get('/api/vendors', (req) =>
    inDealership(req, async (db) =>
      kysely(db).selectFrom('master.vendor').select(['id', 'name', 'vendor_type']).orderBy('name').execute()),
  );
  app.get('/api/floorplan-lenders', (req) =>
    inDealership(req, async (db) =>
      kysely(db).selectFrom('sales.lender').select(['id', 'name'])
        .where('lender_type', '=', 'floorplan').where('is_active', '=', true).orderBy('name').execute()),
  );
}
