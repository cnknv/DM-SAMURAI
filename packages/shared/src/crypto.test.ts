// SPDX-License-Identifier: AGPL-3.0-or-later
import { randomBytes } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import { createLocalCipher } from './crypto.js';

const env = (key = randomBytes(32).toString('base64'), id = 'k1') => ({ DS_MASTER_KEY: key, DS_MASTER_KEY_ID: id });

describe('createLocalCipher', () => {
  it('round-trips, with a fresh IV each time', () => {
    const c = createLocalCipher(env());
    const a = c.encrypt('123-45-6789');
    expect(c.decrypt(a)).toBe('123-45-6789');
    expect(c.encrypt('123-45-6789').equals(a)).toBe(false);
  });

  it('refuses a missing or wrong-length key', () => {
    expect(() => createLocalCipher({})).toThrow(/32 bytes/);
    expect(() => createLocalCipher(env(randomBytes(16).toString('base64')))).toThrow(/got 16 bytes/);
  });

  it('rejects tampered ciphertext', () => {
    const c = createLocalCipher(env());
    const blob = c.encrypt('secret');
    blob[blob.length - 1]! ^= 1;
    expect(() => c.decrypt(blob)).toThrow();
  });

  it('names the key a blob needs when it is not the current one', () => {
    const key = randomBytes(32).toString('base64');
    const blob = createLocalCipher(env(key, 'k1')).encrypt('x');
    expect(() => createLocalCipher(env(key, 'k2')).decrypt(blob)).toThrow(/"k1"/);
  });
});
