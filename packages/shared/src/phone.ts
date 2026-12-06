// SPDX-License-Identifier: AGPL-3.0-or-later
// Phone numbers are stored in E.164 (+15125550123). Input is read as a US number unless it starts with +.
import { parsePhoneNumberFromString } from 'libphonenumber-js';

/** E.164, or null when it isn't a possible phone number. */
export function toE164(input: string): string | null {
  const p = parsePhoneNumberFromString(input.trim(), 'US');
  return p?.isPossible() ? p.number : null;
}

/** For screens: (512) 555-0123 for US numbers, international format otherwise. */
export function formatPhone(e164: string): string {
  const p = parsePhoneNumberFromString(e164);
  if (!p) return e164;
  return p.country === 'US' || p.countryCallingCode === '1' ? p.formatNational() : p.formatInternational();
}
