// SPDX-License-Identifier: AGPL-3.0-or-later
// Calendar dates (due dates, contract dates, interest accrual) are 'YYYY-MM-DD' strings, never Date.
// date-fns does the calendar math on local midnights, which is DST-safe for whole days.
import { addDays as fnsAddDays, addMonths as fnsAddMonths, differenceInCalendarDays, format, isValid, parse } from 'date-fns';

export type CalendarDate = string;

const FORMAT = 'yyyy-MM-dd';

function toDate(day: CalendarDate): Date {
  const d = parse(day, FORMAT, new Date(2000, 0, 1));
  if (!/^\d{4}-\d{2}-\d{2}$/.test(day) || !isValid(d)) throw new Error(`not a calendar date: "${day}"`);
  return d;
}

export const isCalendarDate = (value: string): boolean => {
  try { toDate(value); return true; } catch { return false; }
};

export const addDays = (day: CalendarDate, days: number): CalendarDate => format(fnsAddDays(toDate(day), days), FORMAT);

/** Month-end is kept in range: 2026-01-31 + 1 month = 2026-02-28. */
export const addMonths = (day: CalendarDate, months: number): CalendarDate =>
  format(fnsAddMonths(toDate(day), months), FORMAT);

/** Whole days from `from` to `to` (negative if `to` is earlier). */
export const daysBetween = (from: CalendarDate, to: CalendarDate): number =>
  differenceInCalendarDays(toDate(to), toDate(from));

/** Today's date in a time zone, e.g. the dealership's 'America/Chicago'. */
export const todayIn = (timeZone: string, now: Date = new Date()): CalendarDate =>
  new Intl.DateTimeFormat('en-CA', { timeZone, year: 'numeric', month: '2-digit', day: '2-digit' }).format(now);
