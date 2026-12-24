// SPDX-License-Identifier: AGPL-3.0-or-later
import { describe, expect, it } from 'vitest';
import { roTotals, type RoJob } from './ro.js';

const pads = { quantity: '1', unitCost: '38.10', unitPrice: '64.99' };
const rotor = { quantity: '2', unitCost: '41.255', unitPrice: '89.95' };
const job = (o: Partial<RoJob>): RoJob => ({ payType: 'customer', status: 'approved', hours: '0', rate: '0', parts: [], ...o });

describe('roTotals', () => {
  it('customer brake job: labor untaxed, parts and shop supplies taxed at 8.25 %', () => {
    expect(roTotals([job({ hours: '1.8', rate: '125.00', parts: [pads, rotor] })],
      [{ amount: '12.50', taxable: true }, { amount: '5.00', taxable: false }], '8.25'))
      .toEqual({
        labor: '225.00', parts: '244.89',  // 64.99 + 2 × 89.95
        fees: '17.50', taxable: '257.39',  // 244.89 + 12.50
        tax: '21.23',                      // 257.39 × 8.25 % = 21.234675 → 21.23
        total: '508.62',                   // 225 + 244.89 + 17.50 + 21.23
        pending: '0.00', shopLabor: '0.00', shopParts: '0.00', shopTotal: '0.00',
      });
  });

  it('declined work is left out; recommended work shows as pending', () => {
    const t = roTotals([
      job({ hours: '0.5', rate: '120', parts: [{ quantity: '5', unitCost: '4', unitPrice: '7.99' }] }),
      job({ status: 'declined', hours: '3', rate: '120' }),
      job({ status: 'recommended', hours: '1.25', rate: '120', parts: [pads] }),
    ], [], '6.25');
    expect(t.labor).toBe('60.00');
    expect(t.parts).toBe('39.95');
    expect(t.tax).toBe('2.50');            // 39.95 × 6.25 % = 2.496875 → 2.50
    expect(t.total).toBe('102.45');
    expect(t.pending).toBe('214.99');      // 150 + 64.99
  });

  it('internal and goodwill jobs cost the shop: labor at the rate, parts at cost, nothing charged', () => {
    const t = roTotals([
      job({ payType: 'internal', hours: '2.3', rate: '65.00', parts: [rotor] }),
      job({ payType: 'goodwill', status: 'completed', hours: '0.3', rate: '65.00' }),
    ], [], '8.25');
    expect(t.total).toBe('0.00');
    expect(t.shopLabor).toBe('169.00');    // 149.50 + 19.50
    expect(t.shopParts).toBe('82.51');     // 2 × 41.255 = 82.51
    expect(t.shopTotal).toBe('251.51');
  });

  it('rounds each labor line half-up before adding', () => {
    // 0.3 × 99.99 = 29.997 → 30.00, twice = 60.00 (not 59.99)
    expect(roTotals([job({ hours: '0.3', rate: '99.99' }), job({ hours: '0.3', rate: '99.99' })], [], '0').labor).toBe('60.00');
  });
  it('a part marked not taxable is charged but not taxed', () => {
    const t = roTotals([{ payType: 'customer', status: 'approved', hours: '0', rate: '0', parts: [
      { quantity: '1', unitCost: '50', unitPrice: '100.00' },
      { quantity: '1', unitCost: '0', unitPrice: '18.00', taxable: false }, // a core charge, untaxed here
    ] }], [], '8.25');
    expect(t).toMatchObject({ parts: '118.00', taxable: '100.00', tax: '8.25', total: '126.25' });
  });
});
