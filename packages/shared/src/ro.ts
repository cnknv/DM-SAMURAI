// SPDX-License-Identifier: AGPL-3.0-or-later
// Repair-order math. Used by the API (what is invoiced and posted) and the browser (the live totals), so both agree.
// Amounts are strings in, strings out. Each labor and parts line is rounded to cents, then added up.
import { Money, money, toCents } from './money.js';

export const PAY_TYPES = ['customer', 'internal', 'goodwill', 'dealer_warranty'] as const;
export type PayType = (typeof PAY_TYPES)[number];
export const JOB_STATUSES = ['recommended', 'approved', 'declined', 'completed'] as const;
export type JobStatus = (typeof JOB_STATUSES)[number];

/** taxable: left out = taxed (most parts are) */
export interface RoPart { quantity: string; unitCost: string; unitPrice: string; taxable?: boolean }
export interface RoJob { payType: PayType; status: JobStatus; hours: string; rate: string; parts: RoPart[] }
export interface RoFee { amount: string; taxable: boolean }

export interface RoTotals {
  labor: string;      // customer-pay labor on approved and completed jobs
  parts: string;      // customer-pay parts at their price
  fees: string;
  taxable: string;    // taxable parts + taxable fees
  tax: string;
  total: string;      // what the customer owes
  pending: string;    // recommended customer-pay work not yet approved (before tax)
  shopLabor: string;  // internal, goodwill and dealer-warranty jobs: labor at the job's rate (the shop's cost)
  shopParts: string;  // and their parts at cost
  shopTotal: string;  // on an internal RO, what is added to the car's cost
}

const sum = (xs: Money[]) => xs.reduce((a, b) => a.plus(b), money('0'));
export const lineLabor = (j: Pick<RoJob, 'hours' | 'rate'>) => toCents(money(j.hours || '0').times(money(j.rate || '0')));
export const linePrice = (p: RoPart) => toCents(money(p.quantity || '0').times(money(p.unitPrice || '0')));
const lineCost = (p: RoPart) => toCents(money(p.quantity || '0').times(money(p.unitCost || '0')));

/** shortcut: labor is never taxed (true in most states); add a per-rooftop "tax labor" setting for the states that do */
export function roTotals(jobs: RoJob[], fees: RoFee[], taxRatePercent: string): RoTotals {
  const working = jobs.filter((j) => j.status === 'approved' || j.status === 'completed');
  const cust = working.filter((j) => j.payType === 'customer');
  const shop = working.filter((j) => j.payType !== 'customer');
  const labor = sum(cust.map((j) => money(lineLabor(j))));
  const parts = sum(cust.flatMap((j) => j.parts.map((p) => money(linePrice(p)))));
  const feeTotal = sum(fees.map((f) => money(f.amount)));
  const taxedParts = sum(cust.flatMap((j) => j.parts.filter((p) => p.taxable !== false).map((p) => money(linePrice(p)))));
  const taxable = taxedParts.plus(sum(fees.filter((f) => f.taxable).map((f) => money(f.amount))));
  const tax = money(toCents(taxable.times(money(taxRatePercent || '0')).dividedBy(100)));
  const pending = sum(jobs.filter((j) => j.status === 'recommended' && j.payType === 'customer')
    .map((j) => money(lineLabor(j)).plus(sum(j.parts.map((p) => money(linePrice(p)))))));
  const shopLabor = sum(shop.map((j) => money(lineLabor(j))));
  const shopParts = sum(shop.flatMap((j) => j.parts.map((p) => money(lineCost(p)))));
  return {
    labor: toCents(labor), parts: toCents(parts), fees: toCents(feeTotal), taxable: toCents(taxable), tax: toCents(tax),
    total: toCents(labor.plus(parts).plus(feeTotal).plus(tax)), pending: toCents(pending),
    shopLabor: toCents(shopLabor), shopParts: toCents(shopParts), shopTotal: toCents(shopLabor.plus(shopParts)),
  };
}
