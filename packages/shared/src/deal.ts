// SPDX-License-Identifier: AGPL-3.0-or-later
// Deal math for the desk. Used by the API (what gets stored and posted) and the browser (live recap),
// so both always agree. Amounts are strings in, strings out; rounding happens once, at the end of each figure.
import { Money, money, toCents } from './money.js';

export interface DealFee {
  amount: string;
  taxable: boolean;     // the state taxes this fee
  government: boolean;  // passed through to the state (title, registration); not dealer income
}

export interface DealTrade {
  allowance: string;   // what the buyer is credited for their car
  payoff: string;      // what they still owe on it (the dealer pays it off)
  taxCredit: boolean;  // the state taxes the price minus the allowance (most do)
}

export interface DealInput {
  sellingPrice: string;
  discount: string;
  fees: DealFee[];
  taxRatePercent: string; // 8.25 = 8.25 %
  downPayment: string;
  trade?: DealTrade | null;
}

export interface DealTotals {
  vehiclePrice: string;   // selling price − discount
  dealerFees: string;     // doc fee etc. (dealer income)
  governmentFees: string; // title, registration… (owed to the state)
  taxableAmount: string;
  salesTax: string;
  totalPrice: string;     // cash price: vehicle + fees + tax
  tradeAllowance: string;
  tradePayoff: string;
  netTrade: string;       // allowance − payoff; negative = negative equity, added to what's owed
  downPayment: string;
  balanceDue: string;     // total − net trade − down: financed (outside finance) or still to collect (cash)
}

const sum = (xs: Money[]) => xs.reduce((a, b) => a.plus(b), money('0'));

export function dealTotals(d: DealInput): DealTotals {
  const vehicle = money(d.sellingPrice).minus(money(d.discount));
  const dealerFees = sum(d.fees.filter((f) => !f.government).map((f) => money(f.amount)));
  const govFees = sum(d.fees.filter((f) => f.government).map((f) => money(f.amount)));
  const allowance = money(d.trade?.allowance ?? '0');
  const payoff = money(d.trade?.payoff ?? '0');
  const beforeTrade = vehicle.plus(sum(d.fees.filter((f) => f.taxable).map((f) => money(f.amount))));
  // a trade worth more than the car can't make the taxable amount negative
  const taxable = Money.max(money('0'), d.trade?.taxCredit ? beforeTrade.minus(allowance) : beforeTrade);
  // tax is rounded to cents on its own, then added: that's the figure on the contract and the return
  const tax = money(toCents(taxable.times(money(d.taxRatePercent)).dividedBy(100)));
  const total = vehicle.plus(dealerFees).plus(govFees).plus(tax);
  return {
    vehiclePrice: toCents(vehicle),
    dealerFees: toCents(dealerFees),
    governmentFees: toCents(govFees),
    taxableAmount: toCents(taxable),
    salesTax: toCents(tax),
    totalPrice: toCents(total),
    tradeAllowance: toCents(allowance),
    tradePayoff: toCents(payoff),
    netTrade: toCents(allowance.minus(payoff)),
    downPayment: toCents(money(d.downPayment)),
    balanceDue: toCents(total.minus(allowance).plus(payoff).minus(money(d.downPayment))),
  };
}

/** Level monthly payment for `principal` over `months` at `aprPercent` (estimate; the lender's figure wins). */
export function monthlyPayment(principal: string, aprPercent: string, months: number): string {
  const p = money(principal);
  const r = money(aprPercent).dividedBy(1200);
  if (r.isZero()) return toCents(p.dividedBy(months));
  return toCents(p.times(r).dividedBy(money('1').minus(r.plus(1).pow(-months))));
}
