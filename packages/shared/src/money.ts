// SPDX-License-Identifier: AGPL-3.0-or-later
// Money is never a JS number. NUMERIC columns arrive from `pg` as strings: wrap them with money().
// Do all math on Money values; round only at the end with toCents().
import { Decimal } from 'decimal.js';

export const Money = Decimal.clone({ precision: 40, rounding: Decimal.ROUND_HALF_UP });
export type Money = InstanceType<typeof Money>;

/** Accepts a string (as `pg` returns NUMERIC) or an existing Money; a JS number is a type error on purpose. */
export function money(value: string | Money): Money {
  if (typeof value === 'string' && !/^-?\d+(\.\d+)?$/.test(value.trim())) {
    throw new Error(`not a money amount: "${value}"`);
  }
  return new Money(value);
}

/** Final rounding: half-up to cents, as the string to store in a NUMERIC(12,2) column or show. */
export function toCents(value: Money): string {
  return value.toDecimalPlaces(2, Money.ROUND_HALF_UP).toFixed(2);
}
