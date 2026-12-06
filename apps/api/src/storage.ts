// SPDX-License-Identifier: AGPL-3.0-or-later
// File storage behind one small interface. Self-hosters get the local disk (a Docker volume, backed
// up with the database); the hosted version can plug in object storage without touching the routes.
// Keys are built by the app from UUIDs only (never from user input), so they can't escape the folder.
import { mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';

export interface FileStore {
  put(key: string, data: Buffer): Promise<void>;
  get(key: string): Promise<Buffer | null>;
  remove(keys: string[]): Promise<void>;
}

const SAFE_KEY = /^[a-z0-9-]+(\/[a-z0-9-]+)*\.[a-z0-9]+$/;

export function localStore(root: string): FileStore {
  const base = resolve(root);
  const path = (key: string) => {
    if (!SAFE_KEY.test(key)) throw new Error(`bad storage key: ${key}`);
    return join(base, key);
  };
  return {
    async put(key, data) {
      const file = path(key);
      await mkdir(dirname(file), { recursive: true });
      await writeFile(file, data);
    },
    async get(key) {
      try {
        return await readFile(path(key));
      } catch (err) {
        if ((err as NodeJS.ErrnoException).code === 'ENOENT') return null;
        throw err;
      }
    },
    async remove(keys) {
      await Promise.all(keys.map((k) => rm(path(k), { force: true })));
    },
  };
}

export const files: FileStore = localStore(process.env.UPLOADS_DIR ?? '/app/data/uploads');
