// SPDX-License-Identifier: AGPL-3.0-or-later
// Accounting export: the app's balanced journal entries go to the dealer's books as a
// QuickBooks Online journal-entry CSV (Settings → Import data → Journal entries).
// Each posting code can be pointed at one of the dealer's own account names.
// shortcut: file export only; a direct QuickBooks Online API sync would reuse these batches.
import { toCsv } from '@dmsamurai/shared/csv';
import type { FastifyInstance } from 'fastify';
import { sql } from 'kysely';
import { z } from 'zod';
import { requireRole } from './deals.js';
import { kysely } from './kysely.js';
import { HttpError, inDealership } from './tenant.js';
import { badInput, calendarDate } from './validate.js';

export const BOOKKEEPERS = ['owner', 'manager', 'office'];
// QuickBooks imports fewer than 1,000 rows per file; one row per line, plus the header
const MAX_LINES = 998;

const UUID = z.guid();
const Mapping = z.object({
  accounts: z.array(z.object({
    code: z.string().min(1).max(40),
    // QuickBooks uses ':' between a parent account and a sub-account
    account: z.string().trim().max(100).nullable(),
  })).max(200),
});

export function registerAccountingRoutes(app: FastifyInstance) {
  app.get('/api/accounting/accounts', (req) =>
    inDealership(req, async (db, staff) => {
      requireRole(staff, BOOKKEEPERS);
      const { rows } = await sql<{ code: string; name: string; qb_type: string; account: string | null; used: number }>`
        SELECT * FROM (
          SELECT pc.code, pc.name, pc.qb_account_type AS qb_type, m.target_account_name AS account,
                 (SELECT count(*)::int FROM platform.accounting_line l JOIN platform.accounting_entry e ON e.id = l.entry_id
                   WHERE l.posting_code = pc.code) AS used
            FROM platform.posting_code pc
            LEFT JOIN platform.gl_account_map m ON m.posting_code = pc.code AND m.dealership_id = ${staff.dealershipId}) x
         ORDER BY used = 0, code`.execute(kysely(db));
      return { accounts: rows.map((r) => ({ code: r.code, name: r.name, qbType: r.qb_type, account: r.account, used: r.used })) };
    }));

  app.post('/api/accounting/accounts', async (req, reply) => {
    const parsed = Mapping.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, BOOKKEEPERS);
      const k = kysely(db);
      for (const a of parsed.data.accounts) {
        if (!a.account) {
          await k.deleteFrom('platform.gl_account_map').where('posting_code', '=', a.code).execute();
          continue;
        }
        await sql`
          INSERT INTO platform.gl_account_map (dealership_id, posting_code, target_account_ref, target_account_name)
          SELECT ${staff.dealershipId}, code, ${a.account}, ${a.account} FROM platform.posting_code WHERE code = ${a.code}
          ON CONFLICT (dealership_id, posting_code)
          DO UPDATE SET target_account_ref = EXCLUDED.target_account_ref, target_account_name = EXCLUDED.target_account_name`.execute(k);
      }
      return { ok: true };
    });
  });

  app.get('/api/accounting/exports', (req) =>
    inDealership(req, async (db, staff) => {
      requireRole(staff, BOOKKEEPERS);
      const k = kysely(db);
      const { rows: [pending] } = await sql<{ entries: number; lines: number; first: string | null; last: string | null }>`
        SELECT count(DISTINCT e.id)::int AS entries, count(l.id)::int AS lines,
               min(e.accounting_date)::text AS first, max(e.accounting_date)::text AS last
          FROM platform.accounting_entry e JOIN platform.accounting_line l ON l.entry_id = e.id
         WHERE e.batch_id IS NULL`.execute(k);
      const { rows: batches } = await sql<{ id: string; status: string; created_at: Date; entries: number; lines: number;
        first: string; last: string; total: string }>`
        SELECT b.id, b.status, b.created_at, count(DISTINCT e.id)::int AS entries, count(l.id)::int AS lines,
               min(e.accounting_date)::text AS first, max(e.accounting_date)::text AS last, coalesce(sum(l.debit), 0)::text AS total
          FROM platform.accounting_export_batch b
          JOIN platform.accounting_entry e ON e.batch_id = b.id
          JOIN platform.accounting_line l ON l.entry_id = e.id
         GROUP BY b.id ORDER BY b.created_at DESC LIMIT 100`.execute(k);
      return {
        pending: pending!,
        batches: batches.map((b) => ({ id: b.id, status: b.status, createdAt: b.created_at, entries: b.entries, lines: b.lines,
          first: b.first, last: b.last, total: b.total })),
      };
    }));

  // New batch: the oldest entries not yet exported, dated up to `through`, whole entries only, under QuickBooks' row limit
  app.post('/api/accounting/exports', async (req, reply) => {
    const parsed = z.object({ through: calendarDate }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, BOOKKEEPERS);
      const k = kysely(db);
      // one export at a time per rooftop, so two clicks can't split the same entries
      await sql`SELECT pg_advisory_xact_lock(hashtext('accounting_export:' || ${staff.dealershipId}))`.execute(k);
      const { rows: picked } = await sql<{ id: string }>`
        WITH n AS (
          SELECT e.id, e.accounting_date, e.entry_no, count(l.id) AS n
            FROM platform.accounting_entry e JOIN platform.accounting_line l ON l.entry_id = e.id
           WHERE e.batch_id IS NULL AND e.accounting_date <= ${parsed.data.through}
           GROUP BY e.id),
        r AS (SELECT id, sum(n) OVER (ORDER BY accounting_date, entry_no) AS run FROM n)
        SELECT id FROM r WHERE run <= ${MAX_LINES}`.execute(k);
      if (!picked.length) throw new HttpError(409, 'nothing_to_export');
      const batch = await k.insertInto('platform.accounting_export_batch').values({
        dealership_id: staff.dealershipId, target_system: 'quickbooks_online_csv', status: 'exported', exported_at: sql`now()`,
      }).returning('id').executeTakeFirstOrThrow();
      await k.updateTable('platform.accounting_entry').set({ batch_id: batch.id })
        .where('id', 'in', picked.map((p) => p.id)).execute();
      const { rows: [left] } = await sql<{ n: number }>`
        SELECT count(*)::int AS n FROM platform.accounting_entry WHERE batch_id IS NULL AND accounting_date <= ${parsed.data.through}`.execute(k);
      return { id: batch.id, entries: picked.length, left: left!.n };
    });
  });

  app.get<{ Params: { id: string } }>('/api/accounting/exports/:id/csv', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const csv = await inDealership(req, async (db, staff) => {
      requireRole(staff, BOOKKEEPERS);
      const k = kysely(db);
      const b = await k.selectFrom('platform.accounting_export_batch').select('id').where('id', '=', req.params.id).executeTakeFirst();
      if (!b) throw new HttpError(404, 'not_found');
      // Name: QuickBooks needs a customer on accounts-receivable lines and a supplier on accounts-payable lines
      const { rows } = await sql<{ no: string; date: string; account: string; debit: string; credit: string; memo: string; name: string | null }>`
        SELECT 'DS' || e.entry_no AS no, to_char(e.accounting_date, 'MM/DD/YYYY') AS date,
               coalesce(m.target_account_name, pc.name) AS account,
               CASE WHEN l.debit > 0 THEN l.debit::text ELSE '' END AS debit,
               CASE WHEN l.credit > 0 THEN l.credit::text ELSE '' END AS credit,
               concat_ws(', ', coalesce(l.memo, e.description), l.control_number) AS memo,
               CASE
                 WHEN pc.qb_account_type LIKE 'Accounts receivable%' THEN
                   (SELECT coalesce(c.business_name, concat_ws(' ', c.first_name, c.last_name)) FROM master.customer c
                     WHERE c.customer_number = l.control_number LIMIT 1)
                 WHEN pc.qb_account_type LIKE 'Accounts payable%' THEN coalesce(
                   CASE e.source_type
                     WHEN 'vehicle_acquisition' THEN (SELECT coalesce(v.name, a.auction_name) FROM sales.vehicle_acquisition a
                       LEFT JOIN master.vendor v ON v.id = a.seller_vendor_id WHERE a.id = e.source_id)
                     WHEN 'inventory_cost_entry' THEN (SELECT v.name FROM sales.inventory_cost_entry ce
                       JOIN master.vendor v ON v.id = ce.vendor_id WHERE ce.id = e.source_id)
                   END,
                   (SELECT v.name FROM master.vendor v WHERE v.vendor_number = l.control_number LIMIT 1))
               END AS name
          FROM platform.accounting_entry e
          JOIN platform.accounting_line l ON l.entry_id = e.id
          JOIN platform.posting_code pc ON pc.code = l.posting_code
          LEFT JOIN platform.gl_account_map m ON m.posting_code = l.posting_code AND m.dealership_id = e.dealership_id
         WHERE e.batch_id = ${b.id}
         ORDER BY e.accounting_date, e.entry_no, l.debit DESC, l.id`.execute(k);
      // no byte-order mark: QuickBooks maps columns from the first row as it is
      return toCsv([['Journal No', 'Journal Date', 'Account Name', 'Debits', 'Credits', 'Description', 'Name'],
        ...rows.map((r) => [r.no, r.date, r.account, r.debit, r.credit, r.memo, r.name ?? ''])]).replace(/^\uFEFF/, '');
    });
    return reply.type('text/csv; charset=utf-8').header('cache-control', 'no-store')
      .header('content-disposition', `attachment; filename="journal-entries-${req.params.id.slice(0, 8)}.csv"`).send(csv);
  });

  // QuickBooks took the file: lock the batch so it can't be undone by mistake
  app.post<{ Params: { id: string } }>('/api/accounting/exports/:id/imported', (req) =>
    inDealership(req, async (db, staff) => {
      requireRole(staff, BOOKKEEPERS);
      if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
      const r = await kysely(db).updateTable('platform.accounting_export_batch').set({ status: 'acknowledged' })
        .where('id', '=', req.params.id).where('status', '=', 'exported').executeTakeFirst();
      if (!r.numUpdatedRows) throw new HttpError(409, 'not_exported');
      return { ok: true };
    }));

  // The import failed: put the entries back so they go in the next file
  app.post<{ Params: { id: string } }>('/api/accounting/exports/:id/undo', (req) =>
    inDealership(req, async (db, staff) => {
      requireRole(staff, BOOKKEEPERS);
      if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
      const k = kysely(db);
      const b = await k.selectFrom('platform.accounting_export_batch').select('status').where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!b) throw new HttpError(404, 'not_found');
      if (b.status !== 'exported') throw new HttpError(409, 'already_imported');
      await k.updateTable('platform.accounting_entry').set({ batch_id: null }).where('batch_id', '=', req.params.id).execute();
      await k.deleteFrom('platform.accounting_export_batch').where('id', '=', req.params.id).execute();
      return { ok: true };
    }));
}
