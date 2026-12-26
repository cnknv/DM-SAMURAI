// SPDX-License-Identifier: AGPL-3.0-or-later
// Repair-order math. Used by the API (what is invoiced and posted) and the browser (the live totals), so both agree.
// Amounts are strings in, strings out. Each labor, parts and sublet line is rounded to cents, then added up.
// Who pays for a job: the customer; the shop (internal on a lot car, goodwill, our own warranty); or a service-contract
// company (a claim, less the deductible the customer pays). Putting the bill on a customer's loan is a way to pay, not a pay type.
import { Money, money, toCents } from './money.js';

export const PAY_TYPES = ['customer', 'internal', 'goodwill', 'dealer_warranty', 'service_contract'] as const;
export type PayType = (typeof PAY_TYPES)[number];
export const JOB_STATUSES = ['recommended', 'approved', 'declined', 'completed'] as const;
export type JobStatus = (typeof JOB_STATUSES)[number];

/** taxable: left out = taxed (most parts are) */
export interface RoPart { quantity: string; unitCost: string; unitPrice: string; taxable?: boolean }
/** work sent out to another shop: what they bill us, and what we charge */
export interface RoSublet { cost: string; price: string }
export interface RoJob { payType: PayType; status: JobStatus; hours: string; rate: string; parts: RoPart[]; sublets?: RoSublet[] }
export interface RoFee { amount: string; taxable: boolean }

export interface RoTotals {
  labor: string;      // customer-pay labor on approved and completed jobs
  parts: string;      // customer-pay parts at their price
  sublet: string;     // customer-pay sublet at its price
  fees: string;
  taxable: string;    // taxable parts + taxable fees
  tax: string;
  deductible: string; // the service-contract deductible the customer pays (never more than the claim)
  total: string;      // what the customer owes
  pending: string;    // recommended customer-pay work not yet approved (before tax)
  claimLabor: string; // service-contract jobs, at their price
  claimParts: string;
  claimSublet: string;
  claimTotal: string; // what the claim is for, before the deductible
  claimNet: string;   // what the contract company owes: claimTotal − deductible
  shopLabor: string;  // internal, goodwill and dealer-warranty jobs: labor at the job's rate (the shop's cost)
  shopParts: string;  // and their parts at cost
  shopSublet: string; // and their sublet at cost
  shopTotal: string;  // on an internal RO, what is added to the car's cost
  subletCost: string; // every sublet line on working jobs, at cost: what the outside shops bill us
}

const sum = (xs: Money[]) => xs.reduce((a, b) => a.plus(b), money('0'));
export const lineLabor = (j: Pick<RoJob, 'hours' | 'rate'>) => toCents(money(j.hours || '0').times(money(j.rate || '0')));
export const linePrice = (p: RoPart) => toCents(money(p.quantity || '0').times(money(p.unitPrice || '0')));
const lineCost = (p: RoPart) => toCents(money(p.quantity || '0').times(money(p.unitCost || '0')));
const subletPrice = (j: RoJob) => sum((j.sublets ?? []).map((s) => money(s.price || '0')));
const subletCost = (j: RoJob) => sum((j.sublets ?? []).map((s) => money(s.cost || '0')));

/** shortcut: labor and sublet are never taxed, nor claim work (true in most states); add per-rooftop settings for the states that do */
export function roTotals(jobs: RoJob[], fees: RoFee[], taxRatePercent: string, deductible = '0'): RoTotals {
  const working = jobs.filter((j) => j.status === 'approved' || j.status === 'completed');
  const cust = working.filter((j) => j.payType === 'customer');
  const claim = working.filter((j) => j.payType === 'service_contract');
  const shop = working.filter((j) => j.payType !== 'customer' && j.payType !== 'service_contract');
  const labor = sum(cust.map((j) => money(lineLabor(j))));
  const parts = sum(cust.flatMap((j) => j.parts.map((p) => money(linePrice(p)))));
  const sublet = sum(cust.map(subletPrice));
  const feeTotal = sum(fees.map((f) => money(f.amount)));
  const taxedParts = sum(cust.flatMap((j) => j.parts.filter((p) => p.taxable !== false).map((p) => money(linePrice(p)))));
  const taxable = taxedParts.plus(sum(fees.filter((f) => f.taxable).map((f) => money(f.amount))));
  const tax = money(toCents(taxable.times(money(taxRatePercent || '0')).dividedBy(100)));
  const pending = sum(jobs.filter((j) => j.status === 'recommended' && j.payType === 'customer')
    .map((j) => money(lineLabor(j)).plus(sum(j.parts.map((p) => money(linePrice(p))))).plus(subletPrice(j))));
  const claimLabor = sum(claim.map((j) => money(lineLabor(j))));
  const claimParts = sum(claim.flatMap((j) => j.parts.map((p) => money(linePrice(p)))));
  const claimSublet = sum(claim.map(subletPrice));
  const claimTotal = claimLabor.plus(claimParts).plus(claimSublet);
  const ded = Money.min(money(deductible || '0'), claimTotal);
  const shopLabor = sum(shop.map((j) => money(lineLabor(j))));
  const shopParts = sum(shop.flatMap((j) => j.parts.map((p) => money(lineCost(p)))));
  const shopSublet = sum(shop.map(subletCost));
  return {
    labor: toCents(labor), parts: toCents(parts), sublet: toCents(sublet), fees: toCents(feeTotal), taxable: toCents(taxable), tax: toCents(tax),
    deductible: toCents(ded), total: toCents(labor.plus(parts).plus(sublet).plus(feeTotal).plus(tax).plus(ded)), pending: toCents(pending),
    claimLabor: toCents(claimLabor), claimParts: toCents(claimParts), claimSublet: toCents(claimSublet), claimTotal: toCents(claimTotal),
    claimNet: toCents(claimTotal.minus(ded)),
    shopLabor: toCents(shopLabor), shopParts: toCents(shopParts), shopSublet: toCents(shopSublet),
    shopTotal: toCents(shopLabor.plus(shopParts).plus(shopSublet)), subletCost: toCents(sum(working.map(subletCost))),
  };
}
