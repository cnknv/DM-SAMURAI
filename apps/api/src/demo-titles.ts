// SPDX-License-Identifier: AGPL-3.0-or-later
// Demo titles and temp tags, for trying the Titles & tags page. Part of the demo loans run (demo-loans.ts): it goes through
// the app's own API with that run's short-lived owner login. Safe to run again: a car that already has a title record is skipped.
//   Sold cars: our title in hand; the buyer's title given to the buyer (sold over 30 days ago), at the DMV (8–30 days), or not
//   sent yet (this week), with one stuck as a problem; a temp tag from the sale day for sales in the last 60 days, one voided
//   and re-issued, and the newest sale left without one.
//   Cars in stock: most titles in hand, some still with the seller or waiting on a lien release.
import { randomInt } from 'node:crypto';
import { addDays, daysBetween } from '@dmsamurai/shared/dates';
import type pg from 'pg';

type Api = <T = { id: string }>(path: string, body?: unknown) => Promise<T>;
interface Ctx { db: pg.Client; dealershipId: string; today: string }

const titleNo = () => String(randomInt(10_000_000, 99_999_999));
const tagNo = () => `T${randomInt(1_000_000, 9_999_999)}`;

export async function loadDemoTitles(api: Api, { db, dealershipId, today }: Ctx): Promise<string> {
  const { rows: [shop] } = await db.query<{ state: string }>('SELECT state FROM platform.dealership WHERE id = $1', [dealershipId]);
  const state = shop!.state;
  const { rows: sold } = await db.query<{ deal: string; unit: string; sold: string }>(
    `SELECT d.id AS deal, d.inventory_unit_id AS unit, coalesce(d.contract_date, d.created_at::date)::text AS sold
       FROM sales.deal d WHERE d.dealership_id = $1 AND d.status IN ('contracted', 'funded', 'finalized')
        AND NOT EXISTS (SELECT 1 FROM sales.title_record t WHERE t.inventory_unit_id = d.inventory_unit_id)
      ORDER BY sold DESC`, [dealershipId]);
  const { rows: stock } = await db.query<{ unit: string; bought: string | null }>(
    `SELECT u.id AS unit, u.received_date::text AS bought FROM sales.inventory_unit u
      WHERE u.dealership_id = $1 AND u.status IN ('in_transit', 'in_recon', 'available', 'hold', 'pending_sale')
        AND NOT EXISTS (SELECT 1 FROM sales.title_record t WHERE t.inventory_unit_id = u.id)
      ORDER BY u.stock_number`, [dealershipId]);

  let tags = 0, problem = false;
  for (const [i, s] of sold.entries()) {
    const ago = daysBetween(s.sold, today);
    await api(`/api/titles/unit/${s.unit}`, { direction: 'inbound', status: 'in_hand', titleState: state, titleNumber: titleNo(), receivedAt: addDays(s.sold, -12) });
    const sent = addDays(s.sold, 3);
    const out = ago > 30 ? { status: 'delivered', sentAt: sent, completedAt: addDays(s.sold, 24) }
      : ago >= 8 && !problem ? { status: 'problem', sentAt: sent, problemNote: 'DMV sent it back: odometer reading missing on the reassignment.' }
      : ago >= 8 ? { status: 'sent_to_dmv', sentAt: sent, trackingNumber: `9400${randomInt(100_000_000, 999_999_999)}` }
      : { status: 'pending' };
    if (out.status === 'problem') problem = true;
    await api(`/api/titles/unit/${s.unit}`, { direction: 'outbound', titleState: state, ...out });
    if (ago > 60 || i === 0) continue; // older tags have run out; the newest sale is still waiting on its tag
    if (i === 1) {
      const first = await api(`/api/deals/${s.deal}/temp-tags`, { tagNumber: tagNo(), issuedOn: s.sold });
      await api(`/api/temp-tags/${first.id}/void`, { reason: 'Printed with the wrong VIN' });
    }
    await api(`/api/deals/${s.deal}/temp-tags`, { tagNumber: tagNo(), issuedOn: s.sold, stateReference: `ET-${randomInt(100_000, 999_999)}` });
    tags++;
  }
  for (const [i, u] of stock.entries()) {
    const t = i % 6 === 1 ? { status: 'awaiting_from_seller' }
      : i % 6 === 4 ? { status: 'awaiting_lien_release', lienholder: 'Capital Area Credit Union' }
      : { status: 'in_hand', titleNumber: titleNo(), receivedAt: u.bought && u.bought <= today ? u.bought : today }; // came with the car
    await api(`/api/titles/unit/${u.unit}`, { direction: 'inbound', titleState: state, ...t });
  }
  return `${sold.length} sold-car titles, ${tags} temp tags, ${stock.length} stock titles`;
}
