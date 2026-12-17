// SPDX-License-Identifier: AGPL-3.0-or-later
// BHPH loan math: the payment schedule and Truth in Lending figures at signing, interest between payments, and how a
// payment is split. Used by the API (what is stored and posted) and the browser (the desk's live figures), so both agree.
// Interest is simple daily interest on the principal balance: balance × APR ÷ 365 × days, rounded half-up to the cent.
import { addDays, addMonths, daysBetween, type CalendarDate } from './dates.js';
import { Money, money, toCents } from './money.js';

export const FREQUENCIES = ['weekly', 'biweekly', 'semimonthly', 'monthly'] as const;
export type Frequency = (typeof FREQUENCIES)[number];
const PER_YEAR: Record<Frequency, number> = { weekly: 52, biweekly: 26, semimonthly: 24, monthly: 12 };

export interface LoanInput {
  principal: string;          // amount financed
  aprPercent: string;         // 19.9 = 19.9 %
  payments: number;
  frequency: Frequency;
  contractDate: CalendarDate; // interest starts here
  firstDueDate: CalendarDate;
}

export interface Installment { n: number; dueDate: CalendarDate; payment: string; interest: string; principal: string; balance: string }

export interface LoanPlan {
  payment: string;            // the regular payment
  finalPayment: string;       // the last one absorbs the rounding
  financeCharge: string;
  totalOfPayments: string;
  maturityDate: CalendarDate;
  schedule: Installment[];
}

/** due date of installment i (0-based). Semimonthly: the first due day, and 15 days after it, every month. */
export function dueDate(first: CalendarDate, frequency: Frequency, i: number): CalendarDate {
  switch (frequency) {
    case 'weekly': return addDays(first, 7 * i);
    case 'biweekly': return addDays(first, 14 * i);
    case 'monthly': return addMonths(first, i);
    case 'semimonthly': return i % 2 === 0 ? addMonths(first, i / 2) : addDays(addMonths(first, (i - 1) / 2), 15);
  }
}

/** interest on `balance` for `days` days */
export function interestFor(balance: string, aprPercent: string, days: number): string {
  if (days <= 0) return '0.00';
  return toCents(money(balance).times(money(aprPercent)).dividedBy(36500).times(days));
}

function simulate(l: LoanInput, payment: Money) {
  const schedule: Installment[] = [];
  let balance = money(l.principal);
  let prev = l.contractDate;
  for (let i = 0; i < l.payments; i++) {
    const due = dueDate(l.firstDueDate, l.frequency, i);
    const interest = money(interestFor(toCents(balance), l.aprPercent, daysBetween(prev, due)));
    const last = i === l.payments - 1;
    const pay = last ? balance.plus(interest) : Money.min(payment, balance.plus(interest));
    const principal = pay.minus(interest);
    balance = balance.minus(principal);
    schedule.push({ n: i + 1, dueDate: due, payment: toCents(pay), interest: toCents(interest), principal: toCents(principal), balance: toCents(balance) });
    prev = due;
  }
  return schedule;
}

/** The level payment, and the schedule if every payment is made on its due date. */
export function planLoan(l: LoanInput): LoanPlan {
  if (l.payments < 1) throw new Error('payments must be at least 1');
  if (l.firstDueDate <= l.contractDate) throw new Error('the first payment is due after the contract date');
  const p = money(l.principal);
  const r = money(l.aprPercent).dividedBy(100 * PER_YEAR[l.frequency]);
  let payment = money(toCents(r.isZero() ? p.dividedBy(l.payments) : p.times(r).dividedBy(money('1').minus(r.plus(1).pow(-l.payments)))));
  // the estimate assumes even periods; with real day counts (a long first period…) the last payment drifts.
  // Nudge the payment until the last one is as close to it as cents allow.
  let schedule = simulate(l, payment);
  for (let tries = 0; tries < 50; tries++) {
    const drift = money(schedule[schedule.length - 1]!.payment).minus(payment);
    const step = money(toCents(drift.dividedBy(l.payments)));
    if (step.isZero()) break;
    payment = payment.plus(step);
    schedule = simulate(l, payment);
  }
  const sum = (k: 'payment' | 'interest') => schedule.reduce((a, s) => a.plus(money(s[k])), money('0'));
  return {
    payment: toCents(payment), finalPayment: schedule[schedule.length - 1]!.payment,
    financeCharge: toCents(sum('interest')), totalOfPayments: toCents(sum('payment')),
    maturityDate: schedule[schedule.length - 1]!.dueDate, schedule,
  };
}

/** How many payments of at most `payment` pay off `principal` (even periods, like the first guess in planLoan).
 *  Rounded up, so the level payment for that count is at or under `payment`. null when the payment never pays it off. */
export function paymentsFor(principal: string, aprPercent: string, payment: string, frequency: Frequency): number | null {
  const p = money(principal), a = money(payment);
  if (!p.gt(0) || !a.gt(0)) return null;
  const r = money(aprPercent).dividedBy(100 * PER_YEAR[frequency]);
  const n = r.isZero() ? p.dividedBy(a) : (() => {
    const left = money('1').minus(p.times(r).dividedBy(a));
    return left.gt(0) ? left.ln().negated().dividedBy(r.plus(1).ln()) : null;
  })();
  return n ? n.toDecimalPlaces(6).ceil().toNumber() : null; // 6 places: so 10.0000000001 counts as 10
}

export interface Split { fees: string; interest: string; principal: string }

/** A payment pays fees first, then interest, then principal. Throws if it is more than the payoff. */
export function splitPayment(amount: string, owed: Split): Split {
  let left = money(amount);
  const take = (due: string) => { const t = Money.min(left, money(due)); left = left.minus(t); return toCents(t); };
  const out = { fees: take(owed.fees), interest: take(owed.interest), principal: take(owed.principal) };
  if (left.gt(0)) throw new Error('more than the payoff');
  return out;
}
