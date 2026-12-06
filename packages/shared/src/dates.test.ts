// SPDX-License-Identifier: AGPL-3.0-or-later
import { describe, expect, it } from 'vitest';
import { addDays, addMonths, daysBetween, isCalendarDate, todayIn } from './dates.js';

describe('calendar dates', () => {
  it('adds days across month, year and DST changes', () => {
    expect(addDays('2026-01-31', 1)).toBe('2026-02-01');
    expect(addDays('2026-12-31', 1)).toBe('2027-01-01');
    expect(addDays('2026-03-07', 1)).toBe('2026-03-08'); // US DST starts
    expect(addDays('2026-11-01', 1)).toBe('2026-11-02'); // US DST ends
  });

  it('keeps month-end in range', () => {
    expect(addMonths('2026-01-31', 1)).toBe('2026-02-28');
    expect(addMonths('2028-01-31', 1)).toBe('2028-02-29');
    expect(addMonths('2026-01-15', 12)).toBe('2027-01-15');
  });

  it('counts whole days, including across DST', () => {
    expect(daysBetween('2026-03-01', '2026-03-31')).toBe(30);
    expect(daysBetween('2026-11-02', '2026-11-01')).toBe(-1);
  });

  it('validates', () => {
    expect(isCalendarDate('2026-02-29')).toBe(false);
    expect(isCalendarDate('2026-2-1')).toBe(false);
    expect(isCalendarDate('2028-02-29')).toBe(true);
  });

  it("gives today's date in the dealership's time zone", () => {
    const lateEveningInChicago = new Date('2026-12-05T04:30:00Z'); // 22:30 on Dec 4 in Chicago
    expect(todayIn('America/Chicago', lateEveningInChicago)).toBe('2026-12-04');
    expect(todayIn('UTC', lateEveningInChicago)).toBe('2026-12-05');
  });
});
