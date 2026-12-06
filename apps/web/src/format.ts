// SPDX-License-Identifier: AGPL-3.0-or-later
// Display formatting. Money arrives from the API as a decimal string and is formatted as a string:
// Intl.NumberFormat formats strings exactly, so no float rounding (CLAUDE.md rule 1).
const usd = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' });
const usdWhole = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', maximumFractionDigits: 0 });
const int = new Intl.NumberFormat('en-US');

type Formattable = Parameters<Intl.NumberFormat['format']>[0];

/** '16995.00' → '$16,995.00'; whole: '$16,995'. Empty for null. */
export const formatMoney = (v: string | null | undefined, whole = false) =>
  v == null || v === '' ? '' : (whole ? usdWhole : usd).format(v as Formattable);

export const formatInt = (v: number | string | null | undefined) => (v == null || v === '' ? '' : int.format(v as Formattable));

/** 'YYYY-MM-DD' → 'Dec 5, 2026', without time-zone shifts. */
export const formatDate = (v: string | null | undefined) => {
  if (!v) return '';
  const [y, m, d] = v.slice(0, 10).split('-').map(Number);
  return new Date(y!, m! - 1, d!).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' });
};

/** Timestamp (ISO string) → local date and time. */
export const formatMoment = (v: string | null | undefined) =>
  v ? new Date(v).toLocaleString('en-US', { dateStyle: 'medium', timeStyle: 'short' }) : '';
