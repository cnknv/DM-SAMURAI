// SPDX-License-Identifier: AGPL-3.0-or-later
// Field encryption for PII (SSN, DOB, driver's licence) and integration secrets.
// Everything goes through FieldCipher so the hosted version can plug in a cloud KMS.
import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';

export interface FieldCipher {
  encrypt(plaintext: string): Buffer;
  decrypt(blob: Buffer): string;
}

// Blob (stored in BYTEA): version(1) | keyIdLength(1) | keyId | iv(12) | authTag(16) | ciphertext.
// The key id travels inside the blob, so keys can be rotated without schema changes.
const VERSION = 1;
const IV_LEN = 12;
const TAG_LEN = 16;

/** AES-256-GCM with DS_MASTER_KEY. Throws (so the app refuses to start) if the key is missing or not 32 bytes. */
export function createLocalCipher(env: NodeJS.ProcessEnv = process.env): FieldCipher {
  const key = Buffer.from(env.DS_MASTER_KEY ?? '', 'base64');
  if (key.length !== 32) {
    throw new Error(`DS_MASTER_KEY must be 32 bytes, base64-encoded (got ${key.length} bytes)`);
  }
  const keyId = Buffer.from(env.DS_MASTER_KEY_ID || 'k1', 'utf8');
  if (keyId.length > 255) throw new Error('DS_MASTER_KEY_ID is too long');

  return {
    encrypt(plaintext) {
      const iv = randomBytes(IV_LEN);
      const cipher = createCipheriv('aes-256-gcm', key, iv);
      const body = Buffer.concat([cipher.update(plaintext, 'utf8'), cipher.final()]);
      return Buffer.concat([Buffer.from([VERSION, keyId.length]), keyId, iv, cipher.getAuthTag(), body]);
    },
    decrypt(blob) {
      if (blob[0] !== VERSION) throw new Error('unknown ciphertext version');
      const idLen = blob[1] ?? 0;
      const blobKeyId = blob.subarray(2, 2 + idLen);
      if (!blobKeyId.equals(keyId)) {
        throw new Error(`ciphertext was encrypted with key "${blobKeyId.toString('utf8')}", not the current key`);
      }
      let at = 2 + idLen;
      const iv = blob.subarray(at, (at += IV_LEN));
      const tag = blob.subarray(at, (at += TAG_LEN));
      const decipher = createDecipheriv('aes-256-gcm', key, iv);
      decipher.setAuthTag(tag);
      return Buffer.concat([decipher.update(blob.subarray(at)), decipher.final()]).toString('utf8');
    },
  };
}
