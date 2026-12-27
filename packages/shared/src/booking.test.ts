// SPDX-License-Identifier: AGPL-3.0-or-later
import { describe, expect, it } from 'vitest';
import { appointmentFromToken, appointmentToken, appointmentUrl, estimateFromToken, estimateToken, visitFromToken, visitToken } from './booking.js';

// a made-up test key (32 bytes of 7s), not a secret
const env = { DS_MASTER_KEY: Buffer.alloc(32, 7).toString('base64'), PUBLIC_URL: 'https://shop.example/' };  // ggignore
const other = { DS_MASTER_KEY: Buffer.alloc(32, 8).toString('base64') };  // ggignore
const id = '0b6f1c2e-6d0a-4c4e-9a51-3f2f1d0c9e11';

describe('appointment links', () => {
  it('round-trips the id', () => expect(appointmentFromToken(appointmentToken(id, env), env)).toBe(id));
  it('refuses a token signed with another key', () => expect(appointmentFromToken(appointmentToken(id, other), env)).toBeNull());
  it('refuses another id with a valid signature', () => {
    const sig = appointmentToken(id, env).split('.')[1];
    expect(appointmentFromToken(`1b6f1c2e-6d0a-4c4e-9a51-3f2f1d0c9e11.${sig}`, env)).toBeNull();
  });
  it('refuses junk', () => {
    for (const t of ['', 'x', `${id}`, `${id}.`, 'not-a-uuid.abc']) expect(appointmentFromToken(t, env)).toBeNull();
  });
  it("a visit link doesn't open an appointment, nor the other way", () => {
    expect(visitFromToken(visitToken(id, env), env)).toBe(id);
    expect(appointmentFromToken(visitToken(id, env), env)).toBeNull();
    expect(visitFromToken(appointmentToken(id, env), env)).toBeNull();
  });
  it("an estimate link opens only the estimate", () => {
    expect(estimateFromToken(estimateToken(id, env), env)).toBe(id);
    expect(appointmentFromToken(estimateToken(id, env), env)).toBeNull();
    expect(visitFromToken(estimateToken(id, env), env)).toBeNull();
    expect(estimateFromToken(appointmentToken(id, env), env)).toBeNull();
  });
  it('builds the URL without a double slash', () => expect(appointmentUrl(id, env)).toMatch(/^https:\/\/shop\.example\/appointment\/[0-9a-f-]{36}\.[\w-]{22}$/));
});
