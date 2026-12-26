// SPDX-License-Identifier: AGPL-3.0-or-later
// Service appointments: the API's shapes and the words the screens use. Times are the rooftop's wall clock,
// 'YYYY-MM-DDTHH:MM', so the browser's own time zone never shifts them.
import type { Tone } from '../inventory/inventory';

export interface Appointment {
  id: string; status: string; starts_at: string; ends_at: string; estimated_hours: string | null; concern: string | null;
  transport: string | null; source: string | null; customer_id: string; customer_name: string; phone: string | null; email: string | null;
  vehicle_id: string | null; vehicle_description: string | null; vehicle: string; technician_id: string | null; technician: string | null;
  ro_id: string | null; ro_number: string | null; link?: string;
}
export interface Slot { startsAt: string; time: string; technicians?: { id: string; name: string }[] }

export const APPT_STATUS: Record<string, string> = {
  scheduled: 'Booked', confirmed: 'Confirmed', arrived: 'Checked in', no_show: 'No-show', cancelled: 'Cancelled', converted: 'RO opened',
};
export const APPT_TONE: Record<string, Tone> = {
  scheduled: 'info', confirmed: 'success', arrived: 'warning', no_show: 'danger', cancelled: 'neutral', converted: 'neutral',
};
export const TRANSPORT: Record<string, string> = { waiter: 'Waiting', drop_off: 'Dropping off', loaner: 'Needs a loaner', ride: 'Needs a ride' };
export const SOURCE: Record<string, string> = { phone: 'Staff', online: 'Online', walk_in: 'Walk-in', reminder: 'Reminder', text: 'Text', sales_handoff: 'Sales' };
export const LENGTHS: Record<string, string> = { '0.5': '30 minutes', '1': '1 hour', '1.5': '1½ hours', '2': '2 hours', '3': '3 hours', '4': '4 hours', '8': 'All day (8 hours)' };
export const WEEKDAYS = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'] as const; // ISO 1..7

/** '13:30' → '1:30 PM' */
export function clock(hhmm: string) {
  const [h, m] = hhmm.split(':').map(Number);
  return `${((h! + 11) % 12) + 1}:${String(m).padStart(2, '0')} ${h! < 12 ? 'AM' : 'PM'}`;
}
/** 'YYYY-MM-DD' → a Date at local noon (for weekday and month names only, never for times) */
const noon = (d: string) => new Date(`${d.slice(0, 10)}T12:00:00`);
/** 'YYYY-MM-DD' → 'Monday, December 28' */
export const dayLabel = (d: string, weekday: 'long' | 'short' = 'long') =>
  noon(d).toLocaleDateString('en-US', { weekday, month: weekday === 'long' ? 'long' : 'short', day: 'numeric' });
/** 'YYYY-MM-DDTHH:MM' → 'Monday, December 28 at 8:30 AM' */
export const whenLabel = (t: string) => `${dayLabel(t)} at ${clock(t.slice(11, 16))}`;
/** 'YYYY-MM-DD' plus n days */
export function addDays(d: string, n: number) {
  const x = noon(d);
  x.setDate(x.getDate() + n);
  return `${x.getFullYear()}-${String(x.getMonth() + 1).padStart(2, '0')}-${String(x.getDate()).padStart(2, '0')}`;
}
/** today in the browser, 'YYYY-MM-DD' */
export const todayLocal = () => addDays(new Date().toLocaleDateString('en-CA'), 0);
/** the Monday on or before the date */
export const mondayOf = (d: string) => addDays(d, -((noon(d).getDay() + 6) % 7));
/** 'HH:MM' → minutes after midnight */
export const minutes = (hhmm: string) => Number(hhmm.slice(0, 2)) * 60 + Number(hhmm.slice(3, 5));
