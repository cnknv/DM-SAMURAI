// SPDX-License-Identifier: AGPL-3.0-or-later
// VINs: format check and turning a NHTSA vPIC decode into our vehicle fields.

/** 17 characters, never I, O or Q */
export const VIN = /^[A-HJ-NPR-Z0-9]{17}$/;

export type Vpic = Record<string, string | undefined>;

// "TOYOTA" → "Toyota", "MERCEDES-BENZ" → "Mercedes-Benz"; already mixed case is kept ("BMW" stays: 3 letters)
const tidyMake = (m: string) => (m.length > 3 && m === m.toUpperCase() ? m.toLowerCase().replace(/(^|[\s-])\p{L}/gu, (c) => c.toUpperCase()) : m);

export const FUEL_TYPES = ['gas', 'diesel', 'hybrid', 'phev', 'ev', 'other'] as const;
type Fuel = (typeof FUEL_TYPES)[number];

function fuel(primary: string, electrification: string): Fuel | '' {
  // vPIC wording: "PHEV (Plug-in…)", "BEV (Battery Electric Vehicle)", "Strong HEV (…)", "Mild HEV (…)"
  if (/PHEV/i.test(electrification)) return 'phev';
  if (/\bBEV\b/i.test(electrification) || /^Electric/i.test(primary)) return 'ev';
  if (/HEV/i.test(electrification) && !/mild/i.test(electrification)) return 'hybrid'; // mild hybrids stay with their fuel
  if (/diesel/i.test(primary)) return 'diesel';
  if (/gasoline|flexible/i.test(primary)) return 'gas';
  return primary ? 'other' : '';
}

export function fromVpic(r: Vpic) {
  const s = (k: string) => (r[k] ?? '').trim();
  const year = Number(s('ModelYear'));
  const litres = Number(s('DisplacementL'));
  const cyl = s('EngineCylinders');
  return {
    modelYear: year >= 1981 ? year : null,
    make: tidyMake(s('Make')),
    model: s('Model'),
    // "L/LE/SE/XLE" means the VIN doesn't say which: leave it for the user
    trim: s('Trim').includes('/') ? '' : s('Trim'),
    bodyStyle: s('BodyClass').split('/')[0]!.trim(),
    // "2.5L 4-cyl Turbo"; electric cars have no displacement and get ''
    engine: [litres > 0 ? `${litres.toFixed(1)}L` : '', cyl ? `${cyl}-cyl` : '', s('Turbo') === 'Yes' ? 'Turbo' : '']
      .filter(Boolean).join(' '),
    // "AWD/All-Wheel Drive" → "AWD"; "4x2" stays
    drivetrain: s('DriveType').split('/')[0]!.trim(),
    fuelType: fuel(s('FuelTypePrimary'), s('ElectrificationLevel')),
    // vPIC error codes: 0 = clean; anything else (bad check digit, unknown maker…) is worth showing
    warning: s('ErrorCode').split(',').every((c) => c.trim() === '0') ? null : s('ErrorText').replace(/^\d+ - /, '') || null,
  };
}
