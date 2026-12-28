// SPDX-License-Identifier: AGPL-3.0-or-later
// Titles and temp tags. Each car has (at most) an inbound title — the one we get from whoever sold it to us —
// and, once sold, an outbound title — the one we send to the DMV for the buyer. A sold car leaves on a temp tag
// that runs out after the rooftop's temp_tag_days; the work list shows what is still open.
import { addDays } from '@dmsamurai/shared/dates';
import type { FastifyInstance } from 'fastify';
import { sql } from 'kysely';
import { z } from 'zod';
import { DESK, has, outbox, today } from './deals.js';
import { kysely } from './kysely.js';
import { HttpError, inDealership } from './tenant.js';
import { badInput, calendarDate } from './validate.js';

const CLERKS = ['owner', 'manager', 'office', 'f_and_i'];   // title paperwork, voiding tags
const SOLD = ['contracted', 'funded', 'finalized'];         // the car has left (or is leaving) with the buyer
const IN_STOCK = ['in_transit', 'in_recon', 'available', 'hold', 'pending_sale'];
export const TITLE_STATUS = {
  inbound: ['pending', 'awaiting_from_seller', 'awaiting_lien_release', 'in_hand', 'problem'],
  outbound: ['pending', 'sent_to_dmv', 'issued', 'delivered', 'problem'],
} as const;
const SOON = 7; // days: a tag this close to running out is flagged

const UUID = z.guid();
const text = (max: number) => z.string().trim().max(max).transform((v) => v || null).nullable().optional();
const day = calendarDate.nullable().optional();

const TitleInput = z.object({
  direction: z.enum(['inbound', 'outbound']),
  status: z.string(),
  titleState: z.string().trim().toUpperCase().regex(/^[A-Z]{2}$/, 'a 2-letter state').nullable().optional().or(z.literal('').transform(() => null)),
  titleNumber: text(30),
  lienholder: text(100),
  problemNote: text(500),
  trackingNumber: text(60),
  receivedAt: day, sentAt: day, completedAt: day,
}).superRefine((v, ctx) => {
  if (!(TITLE_STATUS[v.direction] as readonly string[]).includes(v.status)) ctx.addIssue({ code: 'custom', path: ['status'], message: 'not a status for this title' });
  if (v.status === 'problem' && !v.problemNote) ctx.addIssue({ code: 'custom', path: ['problemNote'], message: "say what's wrong" });
});

const TagInput = z.object({
  tagNumber: z.string().trim().toUpperCase().min(1, 'required').max(20),
  issuedOn: calendarDate,
  expiresOn: calendarDate.nullable().optional(), // left out: issued + the rooftop's temp_tag_days
  stateReference: text(60),
});
const VoidInput = z.object({ reason: z.string().trim().min(1, 'say why').max(200) });

export function registerTitleRoutes(app: FastifyInstance) {
  // one car: its titles, the sale they belong to, and that sale's temp tags
  app.get<{ Params: { unitId: string } }>('/api/titles/unit/:unitId', (req) => {
    if (!UUID.safeParse(req.params.unitId).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      if (!has(staff, DESK)) throw new HttpError(403, 'forbidden');
      const k = kysely(db);
      const unit = await k.selectFrom('sales.inventory_unit').select(['id', 'status']).where('id', '=', req.params.unitId).executeTakeFirst();
      if (!unit) throw new HttpError(404, 'not_found');
      const titles = await k.selectFrom('sales.title_record')
        .select(['id', 'direction', 'status', 'title_state', 'title_number', 'lienholder', 'problem_note', 'tracking_number', 'received_at', 'sent_at', 'completed_at'])
        .where('inventory_unit_id', '=', unit.id).execute();
      const deal = await soldDeal(k, unit.id);
      const tags = deal ? await k.selectFrom('sales.temp_tag')
        .select(['id', 'tag_number', 'issued_on', 'expires_on', 'state_reference', 'voided_at', 'void_reason'])
        .where('deal_id', '=', deal.id).orderBy('issued_on', 'desc').orderBy('voided_at', 'desc').execute() : [];
      const { temp_tag_days } = await k.selectFrom('platform.dealership').select('temp_tag_days').where('id', '=', staff.dealershipId).executeTakeFirstOrThrow();
      return {
        today: await today(k, staff.dealershipId), tempTagDays: temp_tag_days,
        canEdit: has(staff, CLERKS), canIssueTag: has(staff, DESK), canVoidTag: has(staff, CLERKS),
        inbound: titles.find((t) => t.direction === 'inbound') ?? null,
        outbound: titles.find((t) => t.direction === 'outbound') ?? null,
        deal, tags,
      };
    });
  });

  app.post<{ Params: { unitId: string } }>('/api/titles/unit/:unitId', async (req, reply) => {
    if (!UUID.safeParse(req.params.unitId).success) throw new HttpError(404, 'not_found');
    const parsed = TitleInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      if (!has(staff, CLERKS)) throw new HttpError(403, 'forbidden');
      const k = kysely(db);
      const unit = await k.selectFrom('sales.inventory_unit').select(['id', 'vehicle_id']).where('id', '=', req.params.unitId).executeTakeFirst();
      if (!unit) throw new HttpError(404, 'not_found');
      if (v.direction === 'outbound' && !(await soldDeal(k, unit.id))) throw new HttpError(409, 'not_sold');
      const now = await today(k, staff.dealershipId);
      const before = await k.selectFrom('sales.title_record').selectAll()
        .where('inventory_unit_id', '=', unit.id).where('direction', '=', v.direction).executeTakeFirst();
      const inbound = v.direction === 'inbound';
      // each step's date: typed, else already on file, else today when the title reaches that step
      const row = {
        status: v.status, title_state: v.titleState ?? null, title_number: v.titleNumber ?? null, lienholder: v.lienholder ?? null,
        problem_note: v.status === 'problem' ? v.problemNote ?? null : null, tracking_number: v.trackingNumber ?? null,
        received_at: v.receivedAt ?? before?.received_at ?? (inbound && v.status === 'in_hand' ? now : null),
        sent_at: v.sentAt ?? before?.sent_at ?? (!inbound && v.status === 'sent_to_dmv' ? now : null),
        completed_at: !inbound && ['issued', 'delivered'].includes(v.status) ? v.completedAt ?? before?.completed_at ?? now : null,
      };
      if (before) await k.updateTable('sales.title_record').set(row).where('id', '=', before.id).execute();
      else {
        await k.insertInto('sales.title_record').values({
          ...row, dealership_id: staff.dealershipId, vehicle_id: unit.vehicle_id, inventory_unit_id: unit.id, direction: v.direction,
        }).execute();
      }
      await k.insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'title_record', record_id: before?.id ?? unit.id,
        action: before ? 'update' : 'insert', changed_fields: JSON.stringify({ direction: v.direction, from: before?.status ?? null, to: v.status }),
      }).execute();
      await outbox(k, staff.dealershipId, 'title.updated', 'inventory_unit', unit.id, { direction: v.direction, status: v.status });
      return { ok: true };
    });
  });

  app.post<{ Params: { id: string } }>('/api/deals/:id/temp-tags', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = TagInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      if (!has(staff, DESK)) throw new HttpError(403, 'forbidden');
      const k = kysely(db);
      const deal = await k.selectFrom('sales.deal').select(['id', 'status', 'deal_number']).where('id', '=', req.params.id).executeTakeFirst();
      if (!deal) throw new HttpError(404, 'not_found');
      if (!SOLD.includes(deal.status)) throw new HttpError(409, 'not_sold');
      const { temp_tag_days } = await k.selectFrom('platform.dealership').select('temp_tag_days').where('id', '=', staff.dealershipId).executeTakeFirstOrThrow();
      const expiresOn = v.expiresOn ?? addDays(v.issuedOn, temp_tag_days);
      if (expiresOn <= v.issuedOn) throw new HttpError(400, 'invalid_input', [{ path: 'expiresOn', message: 'after the day it was issued' }]);
      const live = await k.selectFrom('sales.temp_tag').select('id').where('deal_id', '=', deal.id).where('voided_at', 'is', null).executeTakeFirst();
      if (live) throw new HttpError(409, 'live_tag_exists');
      const taken = await k.selectFrom('sales.temp_tag').select('id').where('tag_number', '=', v.tagNumber).executeTakeFirst();
      if (taken) throw new HttpError(400, 'invalid_input', [{ path: 'tagNumber', message: 'this tag number was already used' }]);
      const tag = await k.insertInto('sales.temp_tag').values({
        dealership_id: staff.dealershipId, deal_id: deal.id, tag_number: v.tagNumber, issued_on: v.issuedOn, expires_on: expiresOn,
        state_reference: v.stateReference ?? null,
      }).returning('id').executeTakeFirstOrThrow();
      await outbox(k, staff.dealershipId, 'temp_tag.issued', 'deal', deal.id, { tagNumber: v.tagNumber, expiresOn });
      return { id: tag.id, expiresOn };
    });
  });

  app.post<{ Params: { id: string } }>('/api/temp-tags/:id/void', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = VoidInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      if (!has(staff, CLERKS)) throw new HttpError(403, 'forbidden');
      const k = kysely(db);
      const tag = await k.updateTable('sales.temp_tag').set({ voided_at: sql`now()`, void_reason: parsed.data.reason })
        .where('id', '=', req.params.id).where('voided_at', 'is', null).returning(['id', 'deal_id', 'tag_number']).executeTakeFirst();
      if (!tag) throw new HttpError(409, 'not_live');
      await outbox(k, staff.dealershipId, 'temp_tag.voided', 'deal', tag.deal_id ?? tag.id, { tagNumber: tag.tag_number });
      return { ok: true };
    });
  });

  // the work list: cars in stock whose title isn't in hand yet, and sold cars whose buyer's title isn't done
  app.get('/api/titles', (req) =>
    inDealership(req, async (db, staff) => {
      if (!has(staff, DESK)) throw new HttpError(403, 'forbidden');
      const k = kysely(db);
      const now = await today(k, staff.dealershipId);
      const { rows } = await sql<Row>`
        SELECT iu.id AS unit_id, iu.stock_number, v.vin, v.model_year, v.make, v.model, iu.status AS unit_status,
               CASE WHEN s.id IS NULL THEN 'inbound' ELSE 'outbound' END AS kind,
               CASE WHEN s.id IS NULL THEN coalesce(ti.status, 'pending') ELSE coalesce(tout.status, 'pending') END AS title_status,
               CASE WHEN s.id IS NULL THEN ti.problem_note ELSE tout.problem_note END AS problem_note,
               ti.status AS inbound_status,
               s.id AS deal_id, s.deal_number, s.contract_date, s.buyer,
               tag.tag_number, tag.expires_on AS tag_expires, (tag.expires_on - ${now}::date) AS days_left
          FROM sales.inventory_unit iu
          JOIN master.vehicle v ON v.id = iu.vehicle_id
          LEFT JOIN LATERAL (
            SELECT d.id, d.deal_number, d.contract_date,
                   coalesce(c.business_name, concat_ws(' ', c.first_name, c.last_name)) AS buyer
              FROM sales.deal d JOIN master.customer c ON c.id = d.buyer_id
             WHERE d.inventory_unit_id = iu.id AND d.status IN ('contracted','funded','finalized')
             ORDER BY d.created_at DESC LIMIT 1) s ON true
          LEFT JOIN sales.title_record ti ON ti.inventory_unit_id = iu.id AND ti.direction = 'inbound'
          LEFT JOIN sales.title_record tout ON tout.inventory_unit_id = iu.id AND tout.direction = 'outbound'
          LEFT JOIN sales.temp_tag tag ON tag.deal_id = s.id AND tag.voided_at IS NULL
         WHERE (s.id IS NULL AND iu.status = ANY(${IN_STOCK}) AND coalesce(ti.status, 'pending') <> 'in_hand')
            OR (s.id IS NOT NULL AND coalesce(tout.status, 'pending') NOT IN ('issued','delivered'))
         ORDER BY (s.id IS NULL), tag.expires_on NULLS FIRST, iu.stock_number`.execute(k);
      const out = rows.filter((r) => r.kind === 'outbound');
      return {
        today: now,
        counts: {
          notInHand: rows.length - out.length,
          buyersWaiting: out.length,
          noTag: out.filter((r) => !r.tag_number).length,
          tagsSoon: out.filter((r) => r.days_left != null && r.days_left >= 0 && r.days_left <= SOON).length,
          tagsExpired: out.filter((r) => r.days_left != null && r.days_left < 0).length,
        },
        rows,
      };
    }));
}

interface Row {
  unit_id: string; stock_number: string; vin: string; model_year: number; make: string; model: string; unit_status: string;
  kind: 'inbound' | 'outbound'; title_status: string; problem_note: string | null; inbound_status: string | null;
  deal_id: string | null; deal_number: string | null; contract_date: string | null; buyer: string | null;
  tag_number: string | null; tag_expires: string | null; days_left: number | null;
}

/** the sale this car left on (the newest that wasn't cancelled or unwound) */
async function soldDeal(k: ReturnType<typeof kysely>, unitId: string) {
  return (await k.selectFrom('sales.deal').select(['id', 'deal_number', 'status', 'contract_date'])
    .where('inventory_unit_id', '=', unitId).where('status', 'in', SOLD).orderBy('created_at', 'desc').executeTakeFirst()) ?? null;
}

