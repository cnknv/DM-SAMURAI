// SPDX-License-Identifier: AGPL-3.0-or-later
// Meta (Facebook) vehicle catalog: our vehicle fields mapped to Meta's values, the listing text that the
// feed and the "Post to Marketplace" helper share, and CSV writing.
// Field names and allowed values: Meta Marketing API, "Automotive inventory ads" reference.

export interface FeedVehicle {
  vin: string;
  stock_number: string;
  model_year: number;
  make: string;
  model: string;
  trim: string | null;
  body_style: string | null;
  exterior_color: string | null;
  interior_color: string | null;
  engine: string | null;
  transmission: string | null;
  drivetrain: string | null;
  fuel_type: string | null;
  title_brand: string;
  odometer_in: number | null;
  list_price: string | null; // NUMERIC as a string: never a JS number
}

const TITLE_BRANDS: Record<string, string> = {
  salvage: 'Salvage', rebuilt: 'Rebuilt', flood: 'Flood', lemon_buyback: 'Lemon buyback', hail: 'Hail', junk: 'Junk',
  tmu: 'True mileage unknown',
};

/** Free-text body style (from the VIN decoder) → Meta's body_style; order matters (minivan before van). */
export function bodyStyle(s: string | null): string {
  const b = (s ?? '').toLowerCase();
  const rules: [RegExp, string][] = [
    [/convertible|cabriolet|roadster/, 'CONVERTIBLE'],
    [/minivan/, 'MINIVAN'],
    [/crossover|\bcuv\b/, 'CROSSOVER'],
    [/sport utility|\bsuv\b/, 'SUV'],
    [/pickup|truck/, 'TRUCK'],
    [/\bvan\b/, 'VAN'],
    [/wagon/, 'WAGON'],
    [/hatchback|liftback/, 'HATCHBACK'],
    [/coupe/, 'COUPE'],
    [/sedan|saloon/, 'SEDAN'],
  ];
  return rules.find(([re]) => re.test(b))?.[1] ?? 'OTHER';
}

export function fuelType(f: string | null): string {
  return ({ gas: 'GASOLINE', diesel: 'DIESEL', hybrid: 'HYBRID', phev: 'HYBRID', ev: 'ELECTRIC' } as Record<string, string>)[f ?? ''] ?? 'OTHER';
}

/** '' when unknown: the field is optional and a wrong guess is worse than none. */
export function transmission(t: string | null): string {
  if (/manual|\bmt\b/i.test(t ?? '')) return 'Manual';
  if (/auto|cvt|dct|dual.clutch/i.test(t ?? '')) return 'Automatic';
  return '';
}

export function drivetrain(d: string | null): string {
  const s = d ?? '';
  if (/4x4|4wd|four.wheel/i.test(s)) return '4X4';
  if (/awd|all.wheel/i.test(s)) return 'AWD';
  if (/fwd|front.wheel/i.test(s)) return 'FWD';
  if (/rwd|rear.wheel/i.test(s)) return 'RWD';
  if (/4x2/i.test(s)) return '4X2';
  return '';
}

/** "Sedan", "SUV", "Other": Meta's body_style as people read it. */
export function bodyStyleLabel(s: string | null): string {
  const v = bodyStyle(s);
  return v === 'SUV' ? 'SUV' : v.charAt(0) + v.slice(1).toLowerCase().replace('_', ' ');
}

export const listingTitle = (v: FeedVehicle) => [v.model_year, v.make, v.model, v.trim].filter(Boolean).join(' ');

/** Plain listing text: no links or all-caps (Meta's rules), with the rooftop's own closing words. Max 5000 chars. */
export function listingDescription(v: FeedVehicle, footer?: string | null): string {
  const dot = (...parts: (string | null | undefined)[]) => parts.filter(Boolean).join(' · ');
  const miles = v.odometer_in == null ? null : `${v.odometer_in.toLocaleString('en-US')} miles`;
  const lines = [
    listingTitle(v),
    '',
    dot(miles, transmission(v.transmission) || v.transmission, drivetrain(v.drivetrain) || v.drivetrain,
      v.fuel_type && v.fuel_type !== 'other' ? fuelType(v.fuel_type).charAt(0) + fuelType(v.fuel_type).slice(1).toLowerCase() : null),
    dot(v.exterior_color && `Exterior: ${v.exterior_color}`, v.interior_color && `Interior: ${v.interior_color}`),
    v.engine ? `Engine: ${v.engine}` : null,
    TITLE_BRANDS[v.title_brand] ? `Title: ${TITLE_BRANDS[v.title_brand]}` : null,
    dot(`VIN: ${v.vin}`, `Stock #${v.stock_number}`),
  ].filter((l) => l !== null);
  const text = footer?.trim() ? `${lines.join('\n')}\n\n${footer.trim()}` : lines.join('\n');
  return text.slice(0, 5000);
}

/** One CSV cell: quoted when it holds a comma, quote or line break; quotes doubled. */
export function csvCell(v: string | number | null | undefined): string {
  const s = v == null ? '' : String(v);
  return /[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

export const csvRow = (cells: (string | number | null | undefined)[]) => cells.map(csvCell).join(',');
