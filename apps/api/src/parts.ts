// SPDX-License-Identifier: AGPL-3.0-or-later
// Parts (service): the rooftop's parts catalog and its shelf stock.
// Catalog parts fill in a repair order's part lines. "Stocked" parts also have a count on hand at an average cost:
// receiving from a supplier's invoice adds to it (the books: parts inventory, against the bank or the supplier's bill),
// an invoiced repair order takes its parts off the shelf (cost of parts sold), and a shelf count fixes the number.
// Suppliers (Service → Suppliers): parts sellers, repair shops and individuals. They're master.vendor rows, shared by every rooftop of the
// dealer group, the same list the inventory and sublet pickers use.
// Not yet: purchase orders, returns to the supplier, cores, a part's stock history screen.
import { money, toCents, type Money } from '@dmsamurai/shared/money';
import type { DB } from '@dmsamurai/shared/db-types';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import { z } from 'zod';
import { toE164 } from '@dmsamurai/shared/phone';
import { requireRole, today } from './deals.js';
import { kysely } from './kysely.js';
import { HttpError, inDealership, type Staff } from './tenant.js';
import { amount, badInput } from './validate.js';

const WRITERS = ['owner', 'manager', 'service_advisor', 'office'];
const VIEWERS = [...WRITERS, 'technician'];
const UUID = z.guid();
const text = (max: number) => z.string().trim().max(max);
const qty = amount('99999.99');

const PartInput = z.object({
  stockNumber: text(30).default(''), // blank: numbered P1001, P1002…
  partNumber: text(50).min(1, 'required'),
  brand: text(50).default(''),
  description: text(200).min(1, 'required'),
  category: text(50).default(''),
  defaultCost: amount('99999.99').nullable().optional(),
  defaultPrice: amount('99999.99').nullable().optional(),
  isStocked: z.boolean().default(false),
  minQty: qty.nullable().optional(),
  binLocation: text(30).default(''),
  vendorId: UUID.nullable().optional(), // the usual supplier
  newVendor: text(100).default(''),     // or one not in the list yet: found by name, else added
  coreCharge: amount('99999.99').nullable().optional(), // deposit on the old part (batteries, alternators…)
  taxable: z.boolean().default(true),
  upc: text(40).default(''),
  altNumbers: text(200).default(''),
  warrantyMonths: z.number().int().min(0).max(999).nullable().optional(),
  fits: text(200).default(''),
  onHand: qty.nullable().optional(), // new stocked parts only: what's on the shelf today, at the cost each
});
const ReceiveInput = z.object({
  quantity: qty.refine((q) => money(q).gt(0), 'more than 0'),
  unitCost: amount('99999.99'),
  vendorId: UUID.nullable().optional(),
  newVendor: text(100).default(''), // a supplier we haven't bought from: added on the spot
  invoiceNumber: text(50).min(1, "the supplier's invoice #"),
  paid: z.boolean(), // true: paid now (bank); false: on account (owed to the supplier)
}).refine((v) => v.vendorId || v.newVendor, { path: ['vendorId'], message: 'pick or add the supplier' });
const ListQuery = z.object({
  q: text(50).optional(),
  filter: z.enum(['all', 'stocked', 'low']).default('all'),
  page: z.coerce.number().int().min(1).max(10_000).default(1),
});
const PAGE = 50;

export const VENDOR_TYPES = ['parts', 'mechanic', 'body_shop', 'detail', 'individual', 'wholesaler', 'auction', 'transport', 'title_service', 'gps',
  'insurance', 'repo_agent', 'marketing', 'other'] as const;
const SUPPLIER_GROUPS: Record<string, string[]> = { parts: ['parts'], shops: ['mechanic', 'body_shop', 'detail'], individuals: ['individual'] };
const SupplierInput = z.object({
  name: text(100).min(1, 'required'),
  vendorType: z.enum(VENDOR_TYPES),
  phone: text(30).default('').superRefine((v, ctx) => {
    if (v && !toE164(v)) ctx.addIssue({ code: 'custom', message: 'not a phone number' });
  }),
  email: text(200).default('').refine((v) => !v || z.email().safeParse(v).success, 'not an email address'),
  address: text(300).default(''),
  paymentTerms: text(50).default(''),
  is1099: z.boolean().default(false), // you send them a 1099 at year end (people and unincorporated shops you pay $600+)
  notes: text(1000).default(''),
});
const SupplierQuery = z.object({
  q: text(50).optional(),
  type: z.enum(['all', 'parts', 'shops', 'individuals']).default('all'),
  page: z.coerce.number().int().min(1).max(10_000).default(1),
});

const notFound = (id: string) => {
  if (!UUID.safeParse(id).success) throw new HttpError(404, 'not_found');
};

async function post(k: Kysely<DB>, staff: Staff, e: { journal: string; sourceType: string; sourceId: string; description: string;
  lines: { code: string; control: string | null; debit?: string; credit?: string }[] }) {
  const lines = e.lines.filter((l) => money(l.debit ?? '0').gt(0) || money(l.credit ?? '0').gt(0));
  if (!lines.length) return;
  const { id } = await k.insertInto('platform.accounting_entry').values({
    dealership_id: staff.dealershipId, journal_code: e.journal, accounting_date: await today(k, staff.dealershipId),
    source_type: e.sourceType, source_id: e.sourceId, description: e.description,
  }).returning('id').executeTakeFirstOrThrow();
  await k.insertInto('platform.accounting_line').values(lines.map((l) => ({
    entry_id: id, posting_code: l.code, control_number: l.control, debit: l.debit ?? '0', credit: l.credit ?? '0',
  }))).execute();
}

/** a supplier by id, or by name (added when new); null when neither is given */
/** a vendor by id or by name; a new name makes a new vendor of `type` */
export async function vendorFor(k: Kysely<DB>, vendorId: string | null | undefined, name: string, type = 'parts', path = 'vendorId') {
  if (!vendorId && !name) return null;
  let vendor = vendorId
    ? await k.selectFrom('master.vendor').select(['id', 'vendor_number', 'name']).where('id', '=', vendorId).executeTakeFirst()
    : await k.selectFrom('master.vendor').select(['id', 'vendor_number', 'name']).where(sql<string>`lower(name)`, '=', name.toLowerCase()).executeTakeFirst();
  if (!vendor && vendorId) throw new HttpError(400, 'invalid_input', [{ path, message: 'not a vendor here' }]);
  if (!vendor) {
    // vendors belong to the dealer group: number them under a group-wide lock
    await sql`SELECT pg_advisory_xact_lock(hashtext('vendor:' || platform.current_organization_id()::text))`.execute(k);
    const { rows: [n] } = await sql<{ n: string }>`
      SELECT 'V' || (coalesce(max(substring(vendor_number from '^V(\\d+)$')::int), 1000) + 1) AS n FROM master.vendor`.execute(k);
    vendor = await k.insertInto('master.vendor').values({
      organization_id: sql`platform.current_organization_id()`, vendor_number: n!.n, name, vendor_type: type,
    }).returning(['id', 'vendor_number', 'name']).executeTakeFirstOrThrow();
  }
  return vendor;
}

async function lockPart(k: Kysely<DB>, id: string) {
  const p = await k.selectFrom('service.part').selectAll().where('id', '=', id).forUpdate().executeTakeFirst();
  if (!p) throw new HttpError(404, 'not_found');
  return p;
}

/**
 * An invoiced (or posted) repair order takes its stocked parts off the shelf, at the average cost.
 * Each stocked line's cost becomes that average first, so the RO's own totals use the same figure.
 * Returns what came out of parts inventory (rounded per line, like the RO's totals).
 */
export async function takeFromStock(k: Kysely<DB>, staff: Staff, roId: string): Promise<Money> {
  const lines = await k.selectFrom('service.part_line as pl').innerJoin('service.ro_job as j', 'j.id', 'pl.ro_job_id')
    .innerJoin('service.part as p', 'p.id', 'pl.part_id')
    .where('j.repair_order_id', '=', roId).where('j.status', '=', 'completed').where('p.is_stocked', '=', true)
    .select(['pl.id', 'pl.part_id', 'pl.quantity']).orderBy('pl.part_id').execute(); // one lock order: no deadlocks
  let total = money('0');
  for (const l of lines) {
    const part = await lockPart(k, l.part_id!);
    const cost = part.avg_cost ?? part.default_cost ?? '0';
    await k.updateTable('service.part_line').set({ unit_cost: cost, status: 'installed' }).where('id', '=', l.id).execute();
    await k.updateTable('service.part').set({ on_hand: sql`on_hand - ${l.quantity}::numeric` }).where('id', '=', part.id).execute();
    await k.insertInto('service.part_transaction').values({
      part_id: part.id, txn_type: 'used_on_ro', quantity: money(l.quantity).neg().toString(), unit_cost: cost, part_line_id: l.id, user_id: staff.appUserId,
    }).execute();
    total = total.plus(money(toCents(money(l.quantity).times(money(cost)))));
  }
  return total;
}

export function registerPartRoutes(app: FastifyInstance) {
  // ---- suppliers ----
  app.get('/api/service/suppliers', async (req, reply) => {
    const parsed = SupplierQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { q, type, page } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      let query = k.selectFrom('master.vendor as v');
      if (type !== 'all') query = query.where('v.vendor_type', 'in', SUPPLIER_GROUPS[type]!);
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, '\\$&')}%`;
        const digits = q.replace(/\D/g, ''); // phones are stored +15125550123: "555-0123" matches on its digits
        query = query.where((w) => w.or([w('v.name', 'ilike', like), w('v.vendor_number', 'ilike', like), w('v.email', 'ilike', like),
          ...(digits.length >= 3 ? [w('v.phone', 'like', `%${digits}%`)] : [])]));
      }
      const [rows, count] = await Promise.all([
        query.select(['v.id', 'v.vendor_number', 'v.name', 'v.vendor_type', 'v.phone', 'v.email', 'v.address', 'v.payment_terms', 'v.is_1099', 'v.notes',
          sql<number>`(SELECT count(*)::int FROM service.part p WHERE p.preferred_vendor_id = v.id)`.as('parts'),
          sql<number>`(SELECT count(*)::int FROM service.sublet_line s WHERE s.vendor_id = v.id)`.as('sublets')])
          .orderBy('v.name').limit(PAGE).offset((page - 1) * PAGE).execute(),
        query.select((s) => s.fn.countAll<string>().as('n')).executeTakeFirstOrThrow(),
      ]);
      return { rows, total: Number(count.n), page, pageSize: PAGE, canWrite: staff.roles.some((r) => WRITERS.includes(r)) };
    });
  });

  const saveSupplier = (id: string | null) => async (req: { body: unknown }, reply: Parameters<typeof badInput>[0]) => {
    const parsed = SupplierInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req as Parameters<typeof inDealership>[0], async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      // the pickers find suppliers by name, so two with one name would be one too many
      const same = await k.selectFrom('master.vendor').select('id').where(sql<string>`lower(name)`, '=', v.name.toLowerCase())
        .$if(!!id, (w) => w.where('id', '<>', id!)).executeTakeFirst();
      if (same) throw new HttpError(400, 'invalid_input', [{ path: 'name', message: 'a supplier with this name is already on the list' }]);
      const row = { name: v.name, vendor_type: v.vendorType, phone: v.phone ? toE164(v.phone) : null, email: v.email.toLowerCase() || null,
        address: v.address || null, payment_terms: v.paymentTerms || null, is_1099: v.is1099, notes: v.notes || null };
      if (id) {
        const res = await k.updateTable('master.vendor').set(row).where('id', '=', id).executeTakeFirst();
        if (!res.numUpdatedRows) throw new HttpError(404, 'not_found');
        return { id };
      }
      const made = (await vendorFor(k, null, v.name, v.vendorType, 'name'))!;
      await k.updateTable('master.vendor').set(row).where('id', '=', made.id).execute();
      return { id: made.id, vendorNumber: made.vendor_number };
    });
  };
  app.post('/api/service/suppliers', saveSupplier(null));
  app.post<{ Params: { id: string } }>('/api/service/suppliers/:id', (req, reply) => {
    notFound(req.params.id);
    return saveSupplier(req.params.id)(req, reply);
  });

  app.get('/api/service/parts', async (req, reply) => {
    const parsed = ListQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { q, filter, page } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      let query = k.selectFrom('service.part');
      if (filter === 'stocked') query = query.where('is_stocked', '=', true);
      if (filter === 'low') query = query.where('is_stocked', '=', true).where(sql<boolean>`on_hand <= coalesce(min_qty, 0)`);
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, '\\$&')}%`;
        query = query.where((w) => w.or([w('stock_number', 'ilike', like), w('part_number', 'ilike', like), w('description', 'ilike', like), w('brand', 'ilike', like),
          w('upc', 'ilike', like), w('alt_numbers', 'ilike', like), w('fits', 'ilike', like)]));
      }
      const seeCost = staff.roles.some((r) => WRITERS.includes(r));
      const [rows, count] = await Promise.all([
        query.select(['id', 'stock_number', 'part_number', 'brand', 'description', 'category', 'default_cost', 'default_price', 'is_stocked', 'on_hand', 'min_qty',
          'bin_location', 'avg_cost', 'core_charge', 'taxable', 'upc', 'alt_numbers', 'warranty_months', 'fits', 'preferred_vendor_id',
          sql<string | null>`(SELECT name FROM master.vendor v WHERE v.id = preferred_vendor_id)`.as('vendor_name')]).orderBy('part_number').limit(PAGE).offset((page - 1) * PAGE).execute(),
        query.select((s) => s.fn.countAll<string>().as('n')).executeTakeFirstOrThrow(),
      ]);
      return {
        rows: rows.map((r) => (seeCost ? r : { ...r, default_cost: null, avg_cost: null })),
        total: Number(count.n), page, pageSize: PAGE, canWrite: seeCost,
      };
    });
  });

  const save = (id: string | null) => async (req: { body: unknown }, reply: Parameters<typeof badInput>[0]) => {
    const parsed = PartInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req as never, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      // brand + part # is the part; a blank brand counts as one brand
      const dup = await k.selectFrom('service.part').select('id').where(sql<string>`upper(part_number)`, '=', v.partNumber.toUpperCase())
        .where(sql<string>`coalesce(upper(brand), '')`, '=', v.brand.toUpperCase()).$if(!!id, (qb) => qb.where('id', '<>', id!)).executeTakeFirst();
      if (dup) throw new HttpError(400, 'invalid_input', [{ path: 'partNumber', message: 'already in the catalog' }]);
      if (v.stockNumber) {
        const taken = await k.selectFrom('service.part').select('id').where(sql<string>`upper(stock_number)`, '=', v.stockNumber.toUpperCase())
          .$if(!!id, (qb) => qb.where('id', '<>', id!)).executeTakeFirst();
        if (taken) throw new HttpError(400, 'invalid_input', [{ path: 'stockNumber', message: 'another part has this stock #' }]);
      }
      if (v.upc) {
        const taken = await k.selectFrom('service.part').select('id').where('upc', '=', v.upc).$if(!!id, (qb) => qb.where('id', '<>', id!)).executeTakeFirst();
        if (taken) throw new HttpError(400, 'invalid_input', [{ path: 'upc', message: 'another part has this barcode' }]);
      }
      const vendor = await vendorFor(k, v.vendorId, v.newVendor);
      const opening = !id && v.isStocked && v.onHand && money(v.onHand).gt(0) ? v.onHand : null;
      if (opening && !v.defaultCost) throw new HttpError(400, 'invalid_input', [{ path: 'defaultCost', message: 'needed to value what is on the shelf' }]);
      const row = {
        part_number: v.partNumber, brand: v.brand || null, description: v.description, category: v.category || null,
        default_cost: v.defaultCost ?? null, default_price: v.defaultPrice ?? null, is_stocked: v.isStocked,
        min_qty: v.isStocked ? v.minQty ?? null : null, bin_location: v.binLocation || null,
        preferred_vendor_id: vendor?.id ?? null, core_charge: v.coreCharge && money(v.coreCharge).gt(0) ? v.coreCharge : null, taxable: v.taxable,
        upc: v.upc || null, alt_numbers: v.altNumbers || null, warranty_months: v.warrantyMonths ?? null, fits: v.fits || null,
      };
      if (!id) {
        const stock = v.stockNumber || `P${(await sql<{ n: string }>`SELECT platform.next_document_number('part') AS n`.execute(k)).rows[0]!.n}`;
        const p = await k.insertInto('service.part').values({
          ...row, stock_number: stock, dealership_id: staff.dealershipId, on_hand: opening ?? '0', avg_cost: opening ? v.defaultCost : null,
        }).returning('id').executeTakeFirstOrThrow();
        if (opening) {
          // starting shelf stock: into parts inventory against opening balance equity
          const txn = await k.insertInto('service.part_transaction').values({
            part_id: p.id, txn_type: 'adjustment', quantity: opening, unit_cost: v.defaultCost!, user_id: staff.appUserId,
          }).returning('id').executeTakeFirstOrThrow();
          const value = toCents(money(opening).times(money(v.defaultCost!)));
          await post(k, staff, {
            journal: 'PURCHASE', sourceType: 'part_transaction', sourceId: txn.id, description: `Starting shelf stock, ${stock}: ${opening} × ${v.partNumber}`,
            lines: [{ code: 'PARTS_INVENTORY', control: null, debit: value }, { code: 'OPENING_BALANCE_EQUITY', control: null, credit: value }],
          });
        }
        return { id: p.id, stockNumber: stock };
      }
      const part = await lockPart(k, id);
      if (part.is_stocked && !v.isStocked && !money(part.on_hand).eq(0)) {
        throw new HttpError(400, 'invalid_input', [{ path: 'isStocked', message: 'count it down to 0 first' }]);
      }
      await k.updateTable('service.part').set({ ...row, stock_number: v.stockNumber || part.stock_number }).where('id', '=', id).execute();
      return { id };
    });
  };
  app.post('/api/service/parts', (req, reply) => save(null)(req, reply));
  app.post<{ Params: { id: string } }>('/api/service/parts/:id', (req, reply) => {
    notFound(req.params.id);
    return save(req.params.id)(req, reply);
  });

  // Stock in from a supplier's invoice: on hand and the average cost go up, and the books get it
  app.post<{ Params: { id: string } }>('/api/service/parts/:id/receive', async (req, reply) => {
    notFound(req.params.id);
    const parsed = ReceiveInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const part = await lockPart(k, req.params.id);
      if (!part.is_stocked) throw new HttpError(409, 'not_stocked');
      const vendor = (await vendorFor(k, v.vendorId, v.newVendor))!;
      const total = toCents(money(v.quantity).times(money(v.unitCost)));
      // one supplier invoice can bring in many parts: each receipt adds to it.
      // shortcut: the invoice # is unique per supplier across the group; two rooftops with the same supplier invoice # collide (rare)
      const purchase = await k.insertInto('service.parts_purchase').values({
        dealership_id: staff.dealershipId, vendor_id: vendor.id, invoice_number: v.invoiceNumber, invoice_date: await today(k, staff.dealershipId),
        total, paid_status: v.paid ? 'paid' : 'on_account',
      }).onConflict((oc) => oc.columns(['vendor_id', 'invoice_number']).doUpdateSet({ total: sql`service.parts_purchase.total + ${total}::numeric` }))
        .returning('id').executeTakeFirstOrThrow();
      const onHand = money(part.on_hand);
      const avg = onHand.gt(0) && part.avg_cost
        ? onHand.times(money(part.avg_cost)).plus(money(v.quantity).times(money(v.unitCost))).dividedBy(onHand.plus(money(v.quantity)))
        : money(v.unitCost);
      await k.updateTable('service.part').set({
        on_hand: onHand.plus(money(v.quantity)).toString(), avg_cost: avg.toDecimalPlaces(4).toString(), default_cost: v.unitCost,
        preferred_vendor_id: vendor.id,
      }).where('id', '=', part.id).execute();
      const txn = await k.insertInto('service.part_transaction').values({
        part_id: part.id, txn_type: 'receipt', quantity: v.quantity, unit_cost: v.unitCost, parts_purchase_id: purchase.id, user_id: staff.appUserId,
      }).returning('id').executeTakeFirstOrThrow();
      await post(k, staff, {
        journal: 'PURCHASE', sourceType: 'part_transaction', sourceId: txn.id,
        description: `Parts received: ${v.quantity} × ${part.part_number}, ${vendor.name} invoice ${v.invoiceNumber}`,
        lines: [{ code: 'PARTS_INVENTORY', control: null, debit: total },
          v.paid ? { code: 'BANK', control: null, credit: total } : { code: 'VENDOR_PAYABLE', control: vendor.vendor_number, credit: total }],
      });
      return k.selectFrom('service.part').selectAll().where('id', '=', part.id).executeTakeFirstOrThrow();
    });
  });

  // A shelf count: on hand becomes the counted number; the difference, at the average cost, goes to cost of parts
  app.post<{ Params: { id: string } }>('/api/service/parts/:id/count', async (req, reply) => {
    notFound(req.params.id);
    const parsed = z.object({ onHand: z.string().trim().regex(/^\d{1,5}(\.\d{1,2})?$/, 'a count like 12') }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, WRITERS);
      const k = kysely(db);
      const part = await lockPart(k, req.params.id);
      if (!part.is_stocked) throw new HttpError(409, 'not_stocked');
      const diff = money(parsed.data.onHand).minus(money(part.on_hand));
      if (diff.eq(0)) return part;
      const cost = part.avg_cost ?? part.default_cost ?? '0';
      await k.updateTable('service.part').set({ on_hand: parsed.data.onHand }).where('id', '=', part.id).execute();
      const txn = await k.insertInto('service.part_transaction').values({
        part_id: part.id, txn_type: 'count', quantity: diff.toString(), unit_cost: cost, user_id: staff.appUserId,
      }).returning('id').executeTakeFirstOrThrow();
      const value = toCents(diff.abs().times(money(cost)));
      const found = diff.gt(0);
      await post(k, staff, {
        journal: 'PURCHASE', sourceType: 'part_transaction', sourceId: txn.id, description: `Shelf count, ${part.part_number}: ${found ? '+' : ''}${diff.toString()}`,
        lines: [{ code: 'PARTS_INVENTORY', control: null, ...(found ? { debit: value } : { credit: value }) },
          { code: 'SERVICE_PARTS_COST', control: null, ...(found ? { credit: value } : { debit: value }) }],
      });
      return k.selectFrom('service.part').selectAll().where('id', '=', part.id).executeTakeFirstOrThrow();
    });
  });
}
