// SPDX-License-Identifier: AGPL-3.0-or-later
// Turning spreadsheet text into what the API takes, for the CSV imports (ImportCsvModal). Anything that doesn't
// convert is passed through as typed, so the API's own check names the problem on that row.
const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9]/g, '');

/** an option's key or its label, any case ("In recon" → in_recon); blank → fallback */
export const choice = (v: string, options: Readonly<Record<string, string>>, fallback: string) =>
  !v ? fallback : (Object.keys(options).find((k) => norm(k) === norm(v) || norm(options[k]!) === norm(v)) ?? v);
/** "$1,250.00" → "1250.00" (money stays a string) */
export const amount = (v: string) => v.replace(/[$,\s]/g, '');
/** "58,210" → 58210 (mileage, years: not money) */
export const whole = (v: string) => (v ? Number(v.replace(/[,\s]/g, '')) : undefined);
/** 12/1/2026 or 12/1/26 → 2026-12-01; YYYY-MM-DD as is */
export const isoDate = (v: string) => {
  const m = /^(\d{1,2})\/(\d{1,2})\/(\d{4}|\d{2})$/.exec(v);
  return m ? `${m[3]!.length === 2 ? `20${m[3]}` : m[3]}-${m[1]!.padStart(2, '0')}-${m[2]!.padStart(2, '0')}` : v;
};
export const yesNo = (v: string) => (/^(y|yes|true|1)$/i.test(v) ? true : /^(n|no|false|0)$/i.test(v) ? false : null);

// Format checks, run on every row before anything is saved: each returns what's wrong, or null.
// A blank value passes (required columns are checked by the import itself).
export type Check = (v: string, row: Record<string, string>) => string | null;
export const isMoney: Check = (v) => (!v || /^\d{1,9}(\.\d{1,2})?$/.test(amount(v)) ? null : 'not an amount like 1250.00');
export const isWhole = (min: number, max: number): Check => (v) => {
  const n = whole(v);
  return n === undefined || (Number.isInteger(n) && n >= min && n <= max) ? null : `a whole number from ${min} to ${max}`;
};
export const isDate: Check = (v) => {
  if (!v) return null;
  const d = isoDate(v);
  const t = new Date(`${d}T00:00:00Z`);
  const ok = /^\d{4}-\d{2}-\d{2}$/.test(d) && !Number.isNaN(t.getTime()) && t.toISOString().startsWith(d); // 2026-02-30 rolls over: refused
  return ok ? null : 'not a date like 2026-12-01 or 12/1/2026';
};
export const isOneOf = (options: Readonly<Record<string, string>>): Check => (v) =>
  !v || options[choice(v, options, '')] ? null : `use one of: ${Object.values(options).join(', ')}`;
export const isEmail: Check = (v) => (!v || /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v) ? null : 'not an email address');
export const isYesNo: Check = (v) => (!v || yesNo(v) !== null ? null : 'Yes or No');
/** needed when any of `others` is filled in (an address is all or nothing) */
export const neededWith = (others: string[], what: string): Check => (v, row) => (!v && others.some((k) => row[k]) ? `needed for ${what}` : null);
