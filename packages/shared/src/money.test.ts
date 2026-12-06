// SPDX-License-Identifier: AGPL-3.0-or-later
import { describe, expect, it } from 'vitest';
import { money, toCents } from './money.js';

describe('money', () => {
  it('adds without float error', () => {
    expect(toCents(money('0.10').plus(money('0.20')))).toBe('0.30');
  });

  it('rounds half-up to cents only at the end', () => {
    expect(toCents(money('2.345'))).toBe('2.35');
    expect(toCents(money('2.344'))).toBe('2.34');
    expect(toCents(money('-2.345'))).toBe('-2.35'); // half away from zero
    // 8.25% tax on 19.99 = 1.649175 → 1.65
    expect(toCents(money('19.99').times(money('0.0825')))).toBe('1.65');
  });

  it('keeps full precision between steps', () => {
    // 100 / 3 * 3 rounds to 100.00, not 99.99
    expect(toCents(money('100').dividedBy(3).times(3))).toBe('100.00');
  });

  it('refuses non-amounts', () => {
    expect(() => money('12,50')).toThrow();
    expect(() => money('abc')).toThrow();
    expect(() => money('')).toThrow();
  });
});
