// SPDX-License-Identifier: AGPL-3.0-or-later
// Expected cents were worked out independently (Python Decimal, same rules: daily simple interest, half-up per period).
import { describe, expect, it } from 'vitest';
import { money } from './money.js';
import { dueDate, interestFor, paymentsFor, planLoan, splitPayment } from './loan.js';

describe('planLoan', () => {
  it('0 % APR: equal payments, the last takes the leftover cent', () => {
    const p = planLoan({ principal: '1000.00', aprPercent: '0', payments: 3, frequency: 'monthly', contractDate: '2026-01-15', firstDueDate: '2026-02-15' });
    expect([p.payment, p.finalPayment, p.financeCharge, p.totalOfPayments, p.maturityDate]).toEqual(['333.33', '333.34', '0.00', '1000.00', '2026-04-15']);
  });

  it('weekly BHPH note: 8,500 at 24.99 % over 104 weeks', () => {
    const p = planLoan({ principal: '8500.00', aprPercent: '24.99', payments: 104, frequency: 'weekly', contractDate: '2026-03-02', firstDueDate: '2026-03-13' });
    expect([p.payment, p.finalPayment, p.financeCharge, p.totalOfPayments, p.maturityDate]).toEqual(['104.26', '104.18', '2342.96', '10842.96', '2028-03-03']);
    expect(p.schedule[0]).toMatchObject({ dueDate: '2026-03-13', payment: '104.26', interest: '64.02' }); // 8500 × 24.99 % ÷ 365 × 11 days
    expect(p.schedule.at(-1)!.balance).toBe('0.00');
  });

  it('monthly with a long first period (43 days) and a month-end contract date', () => {
    const p = planLoan({ principal: '12000.00', aprPercent: '18', payments: 36, frequency: 'monthly', contractDate: '2026-01-31', firstDueDate: '2026-03-15' });
    expect([p.payment, p.finalPayment, p.financeCharge, p.totalOfPayments, p.maturityDate]).toEqual(['436.75', '436.93', '3723.18', '15723.18', '2029-02-15']);
    expect(p.schedule[0]!.interest).toBe('254.47');
  });

  it('semimonthly: the due day and 15 days later', () => {
    const p = planLoan({ principal: '6000.00', aprPercent: '21.5', payments: 48, frequency: 'semimonthly', contractDate: '2026-05-01', firstDueDate: '2026-05-15' });
    expect([p.payment, p.finalPayment, p.financeCharge, p.totalOfPayments, p.maturityDate]).toEqual(['154.31', '154.37', '1406.94', '7406.94', '2028-04-30']);
    expect(p.schedule.slice(0, 3).map((s) => s.dueDate)).toEqual(['2026-05-15', '2026-05-30', '2026-06-15']);
  });

  it('refuses a first due date on or before the contract date', () => {
    expect(() => planLoan({ principal: '100', aprPercent: '10', payments: 1, frequency: 'monthly', contractDate: '2026-05-01', firstDueDate: '2026-05-01' })).toThrow();
  });
});

describe('dueDate', () => {
  it('keeps month-end in range', () => {
    expect(dueDate('2026-01-31', 'monthly', 1)).toBe('2026-02-28');
    expect(dueDate('2026-01-02', 'biweekly', 2)).toBe('2026-01-30');
  });
});

describe('interestFor', () => {
  it('balance × APR ÷ 365 × days, half-up', () => {
    expect(interestFor('5000.00', '29.9', 30)).toBe('122.88');  // 122.876…
    expect(interestFor('5000.00', '29.9', 0)).toBe('0.00');
    expect(interestFor('5000.00', '29.9', -3)).toBe('0.00');
  });
});

describe('splitPayment', () => {
  it('fees, then interest, then principal', () => {
    expect(splitPayment('100.00', { fees: '15.00', interest: '40.25', principal: '3000.00' })).toEqual({ fees: '15.00', interest: '40.25', principal: '44.75' });
    expect(splitPayment('10.00', { fees: '15.00', interest: '40.25', principal: '3000.00' })).toEqual({ fees: '10.00', interest: '0.00', principal: '0.00' });
  });
  it('exactly the payoff is fine; a cent more is not', () => {
    expect(splitPayment('110.01', { fees: '0.00', interest: '10.01', principal: '100.00' })).toEqual({ fees: '0.00', interest: '10.01', principal: '100.00' });
    expect(() => splitPayment('110.02', { fees: '0.00', interest: '10.01', principal: '100.00' })).toThrow();
  });
});

describe('paymentsFor', () => {
  it('rounds the count up so the payment stays at or under the target', () => {
    const n = paymentsFor('8500.00', '24.99', '105.00', 'weekly');
    expect(n).toBe(103);
    const p = planLoan({ principal: '8500.00', aprPercent: '24.99', payments: n!, frequency: 'weekly', contractDate: '2026-03-02', firstDueDate: '2026-03-09' });
    expect(money(p.payment).lte(money('105.00'))).toBe(true);
  });
  it('0 % APR and an exact fit', () => {
    expect(paymentsFor('1000.00', '0', '100.00', 'monthly')).toBe(10);
    expect(paymentsFor('1000.00', '0', '99.99', 'monthly')).toBe(11);
  });
  it('null when the payment does not cover the interest', () => {
    expect(paymentsFor('10000.00', '24', '40.00', 'weekly')).toBeNull(); // weekly interest is about 46.15
    expect(paymentsFor('0', '10', '50.00', 'weekly')).toBeNull();
  });
});
