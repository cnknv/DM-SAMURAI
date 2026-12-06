// SPDX-License-Identifier: AGPL-3.0-or-later
// VINs: format check and turning a NHTSA vPIC decode into our vehicle fields.

/** 17 characters, never I, O or Q */
export const VIN = /^[A-HJ-NPR-Z0-9]{17}$/;

export type Vpic = Record<string, string | undefined>;

// "TOYOTA" → "Toyota", "MERCEDES-BENZ" → "Mercedes-Benz"; already mixed case is kept ("BMW" stays: 3 letters)
const tidyMake = (m: string) => (m.length > 3 && m === m.toUpperCase() ? m.toLowerCase().replace(/(^|[\s-])\p{L}/gu, (c) => c.toUpperCase()) : m);

export function fromVpic(r: Vpic) {
  const s = (k: string) => (r[k] ?? '').trim();
  const year = Number(s('ModelYear'));
  return {
    modelYear: year >= 1981 ? year : null,
    make: tidyMake(s('Make')),
    model: s('Model'),
    // "L/LE/SE/XLE" means the VIN doesn't say which: leave it for the user
    trim: s('Trim').includes('/') ? '' : s('Trim'),
    bodyStyle: s('BodyClass').split('/')[0]!.trim(),
    // vPIC error codes: 0 = clean; anything else (bad check digit, unknown maker…) is worth showing
    warning: s('ErrorCode').split(',').every((c) => c.trim() === '0') ? null : s('ErrorText').replace(/^\d+ - /, '') || null,
  };
}
