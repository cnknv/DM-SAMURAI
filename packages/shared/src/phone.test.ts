// SPDX-License-Identifier: AGPL-3.0-or-later
import { expect, it } from 'vitest';
import { formatPhone, toE164 } from './phone.js';

it('normalizes US numbers however they are typed', () => {
  for (const v of ['512-555-0123', '(512) 555 0123', '5125550123', '+1 512 555 0123', '1-512-555-0123']) expect(toE164(v)).toBe('+15125550123');
  expect(toE164('+52 55 1234 5678')).toBe('+525512345678');
  expect(toE164('555-0123')).toBeNull();
  expect(toE164('hello')).toBeNull();
  expect(formatPhone('+15125550123')).toBe('(512) 555-0123');
});
