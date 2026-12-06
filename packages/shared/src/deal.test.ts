// SPDX-License-Identifier: AGPL-3.0-or-later
import { describe, expect, it } from 'vitest';
import { dealTotals, monthlyPayment } from './deal.js';

const doc = { amount: '150.00', taxable: false, government: false };
const title = { amount: '33.00', taxable: false, government: true };
const reg = { amount: '51.75', taxable: false, government: true };

describe('dealTotals', () => {
  it('cash deal, Texas-style: 6.25 % on the car, doc fee not taxed', () => {
    expect(dealTotals({ sellingPrice: '15995.00', discount: '500.00', fees: [doc, title, reg], taxRatePercent: '6.25', downPayment: '0' }))
      .toEqual({
        vehiclePrice: '15495.00', dealerFees: '150.00', governmentFees: '84.75', taxableAmount: '15495.00',
        salesTax: '968.44',            // 15495 × 6.25 % = 968.4375 → 968.44
        totalPrice: '16698.19',        // 15495 + 150 + 84.75 + 968.44
        tradeAllowance: '0.00', tradePayoff: '0.00', netTrade: '0.00',
        downPayment: '0.00', balanceDue: '16698.19',
      });
  });

  it('taxes a fee when the state does, and rounds tax half-up once', () => {
    const t = dealTotals({ sellingPrice: '9999.99', discount: '0', fees: [{ ...doc, taxable: true }], taxRatePercent: '8.25', downPayment: '2000' });
    expect(t.taxableAmount).toBe('10149.99');
    expect(t.salesTax).toBe('837.37');  // 10149.99 × 8.25 % = 837.374175 → 837.37
    expect(t.totalPrice).toBe('10987.36');
    expect(t.balanceDue).toBe('8987.36');
  });

  it('no tax, no fees', () => {
    expect(dealTotals({ sellingPrice: '5000', discount: '0', fees: [], taxRatePercent: '0', downPayment: '5000' }))
      .toMatchObject({ salesTax: '0.00', totalPrice: '5000.00', balanceDue: '0.00' });
  });

  it('a down payment over the total shows as a negative balance (the desk refuses it)', () => {
    expect(dealTotals({ sellingPrice: '1000', discount: '0', fees: [], taxRatePercent: '0', downPayment: '1200' }).balanceDue).toBe('-200.00');
  });
});

describe('dealTotals with a trade-in', () => {
  const base = { sellingPrice: '20000', discount: '0', fees: [doc], taxRatePercent: '6.25', downPayment: '1000' };

  it('taxes the price minus the allowance, and takes the net trade off what is owed', () => {
    expect(dealTotals({ ...base, trade: { allowance: '6000', payoff: '2500', taxCredit: true } })).toMatchObject({
      taxableAmount: '14000.00',
      salesTax: '875.00',        // 14000 × 6.25 %
      totalPrice: '21025.00',    // 20000 + 150 + 875
      tradeAllowance: '6000.00', tradePayoff: '2500.00', netTrade: '3500.00',
      balanceDue: '16525.00',    // 21025 − 6000 + 2500 − 1000
    });
  });

  it('no tax credit in states that tax the full price', () => {
    expect(dealTotals({ ...base, trade: { allowance: '6000', payoff: '0', taxCredit: false } })).toMatchObject({
      taxableAmount: '20000.00', salesTax: '1250.00', totalPrice: '21400.00', balanceDue: '14400.00',
    });
  });

  it('negative equity: owing more than the trade is worth adds to the balance', () => {
    expect(dealTotals({ ...base, trade: { allowance: '4000', payoff: '7250.50', taxCredit: true } })).toMatchObject({
      taxableAmount: '16000.00', salesTax: '1000.00', netTrade: '-3250.50',
      balanceDue: '23400.50',    // 21150 − 4000 + 7250.50 − 1000
    });
  });

  it('a trade worth more than the car never makes tax negative', () => {
    expect(dealTotals({ ...base, downPayment: '0', trade: { allowance: '25000', payoff: '0', taxCredit: true } })).toMatchObject({
      taxableAmount: '0.00', salesTax: '0.00', totalPrice: '20150.00', balanceDue: '-4850.00',
    });
  });
});

describe('monthlyPayment', () => {
  it('amortizes', () => {
    expect(monthlyPayment('15000.00', '9.99', 60)).toBe('318.63');
    expect(monthlyPayment('8987.36', '19.9', 48)).toBe('273.01'); // checked with Python decimal
  });
  it('0 % splits evenly', () => {
    expect(monthlyPayment('12000', '0', 48)).toBe('250.00');
  });
});
