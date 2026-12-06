// SPDX-License-Identifier: AGPL-3.0-or-later
// Vehicle photos. Each upload is decoded and re-encoded with sharp: that rejects anything that isn't
// really an image, turns phone photos upright, and drops their metadata (GPS location of the lot,
// camera serial). Two WebP versions are kept: large (listing / full view) and thumb (lists, grid).
import { randomUUID } from 'node:crypto';
import multipart from '@fastify/multipart';
import type { FastifyInstance } from 'fastify';
import sharp from 'sharp';
import { z } from 'zod';
import { kysely } from './kysely.js';
import { files } from './storage.js';
import { HttpError, inDealership, requireSession, type Staff } from './tenant.js';
import { badInput } from './validate.js';

const MAX_PHOTOS = 60;            // per vehicle; listing sites take 30–50
const MAX_UPLOAD = 20 * 1024 * 1024;
const TYPES = ['image/jpeg', 'image/png', 'image/webp'];
const SIZES = ['large', 'thumb'] as const;
type Size = (typeof SIZES)[number];

// lot staff and salespeople take the pictures; service and technicians don't
const PHOTO_ROLES = ['owner', 'manager', 'office', 'sales'];
function requirePhotoRole(staff: Staff) {
  if (!staff.roles.some((r) => PHOTO_ROLES.includes(r))) throw new HttpError(403, 'not_allowed');
}

const UUID = z.guid();
const key = (dealershipId: string, unitId: string, photoId: string, size: Size) =>
  `photos/${dealershipId}/${unitId}/${photoId}-${size}.webp`;
export const keys = (d: string, u: string, p: string) => SIZES.map((s) => key(d, u, p, s));

export async function toWebp(input: Buffer) {
  try {
    const img = sharp(input, { limitInputPixels: 100_000_000 }).rotate(); // rotate(): follow the EXIF orientation
    const large = await img.clone()
      .resize({ width: 1920, height: 1920, fit: 'inside', withoutEnlargement: true })
      .webp({ quality: 82 }).toBuffer({ resolveWithObject: true });
    const thumb = await img.clone().resize({ width: 480, height: 360, fit: 'cover' }).webp({ quality: 75 }).toBuffer();
    return { large: large.data, thumb, width: large.info.width, height: large.info.height };
  } catch {
    throw new HttpError(415, 'not_an_image');
  }
}

export async function registerPhotoRoutes(app: FastifyInstance) {
  await app.register(multipart, { limits: { fileSize: MAX_UPLOAD, files: 1, fields: 0 } });

  app.get<{ Params: { id: string } }>('/api/inventory/:id/photos', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db) =>
      kysely(db).selectFrom('sales.inventory_photo').select(['id', 'width', 'height', 'sort_order', 'created_at'])
        .where('inventory_unit_id', '=', req.params.id).orderBy('sort_order').orderBy('created_at').execute());
  });

  // one photo per request: the browser sends a batch one by one and can show progress
  app.post<{ Params: { id: string } }>('/api/inventory/:id/photos', async (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    await requireSession(req); // before spending CPU on the image
    if (!req.isMultipart()) throw new HttpError(400, 'no_file');
    const file = await req.file();
    if (!file) throw new HttpError(400, 'no_file');
    if (!TYPES.includes(file.mimetype)) throw new HttpError(415, 'not_an_image');
    let input: Buffer;
    try {
      input = await file.toBuffer();
    } catch (err) {
      if ((err as { code?: string }).code === 'FST_REQ_FILE_TOO_LARGE') throw new HttpError(413, 'file_too_large');
      throw err;
    }
    const photo = await toWebp(input);

    return inDealership(req, async (db, staff) => {
      requirePhotoRole(staff);
      const k = kysely(db);
      const unit = await k.selectFrom('sales.inventory_unit').select('id').where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!unit) throw new HttpError(404, 'not_found');
      const { n, next } = await k.selectFrom('sales.inventory_photo')
        .select((s) => [s.fn.countAll<string>().as('n'), s.fn.coalesce(s.fn.max('sort_order'), s.val(-1)).as('next')])
        .where('inventory_unit_id', '=', unit.id).executeTakeFirstOrThrow();
      if (Number(n) >= MAX_PHOTOS) throw new HttpError(409, 'too_many_photos');

      const id = randomUUID();
      const [largeKey, thumbKey] = keys(staff.dealershipId, unit.id, id);
      await files.put(largeKey!, photo.large);
      await files.put(thumbKey!, photo.thumb);
      try {
        await k.insertInto('sales.inventory_photo').values({
          id, inventory_unit_id: unit.id, sort_order: Number(next) + 1, width: photo.width, height: photo.height,
          bytes: photo.large.length + photo.thumb.length, uploaded_by: staff.appUserId,
        }).execute();
        await k.insertInto('platform.outbox_event').values({
          dealership_id: staff.dealershipId, event_type: 'inventory.photos_changed', aggregate_type: 'inventory_unit',
          aggregate_id: unit.id, payload: JSON.stringify({ added: id }),
        }).execute();
      } catch (err) {
        // shortcut: files from a transaction that fails later, at COMMIT, are left behind; add a sweep job if that shows up
        await files.remove(keys(staff.dealershipId, unit.id, id));
        throw err;
      }
      return { id, width: photo.width, height: photo.height };
    });
  });

  // new order: every photo of the vehicle, main photo first
  app.post<{ Params: { id: string } }>('/api/inventory/:id/photos/order', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = z.object({ ids: z.array(UUID).min(1).max(MAX_PHOTOS) }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { ids } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requirePhotoRole(staff);
      const { rows } = await db.query<{ id: string }>(
        'SELECT id FROM sales.inventory_photo WHERE inventory_unit_id = $1 FOR UPDATE', [req.params.id]);
      const current = new Set(rows.map((r) => r.id));
      if (ids.length !== current.size || new Set(ids).size !== ids.length || !ids.every((i) => current.has(i))) {
        throw new HttpError(409, 'photos_changed'); // someone else added or removed one: reload
      }
      await db.query(
        `UPDATE sales.inventory_photo p SET sort_order = o.ord - 1
           FROM unnest($1::uuid[]) WITH ORDINALITY AS o(id, ord) WHERE p.id = o.id`, [ids]);
      await db.query(
        `INSERT INTO platform.outbox_event (dealership_id, event_type, aggregate_type, aggregate_id, payload)
         VALUES ($1, 'inventory.photos_changed', 'inventory_unit', $2, '{"reordered":true}')`, [staff.dealershipId, req.params.id]);
      return { ok: true };
    });
  });

  app.post<{ Params: { id: string; photoId: string } }>('/api/inventory/:id/photos/:photoId/delete', (req) => {
    if (!UUID.safeParse(req.params.id).success || !UUID.safeParse(req.params.photoId).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requirePhotoRole(staff);
      const { rowCount } = await db.query(
        'DELETE FROM sales.inventory_photo WHERE id = $1 AND inventory_unit_id = $2', [req.params.photoId, req.params.id]);
      if (!rowCount) throw new HttpError(404, 'not_found');
      await db.query(
        `INSERT INTO platform.outbox_event (dealership_id, event_type, aggregate_type, aggregate_id, payload)
         VALUES ($1, 'inventory.photos_changed', 'inventory_unit', $2, $3)`,
        [staff.dealershipId, req.params.id, JSON.stringify({ removed: req.params.photoId })]);
      // the files go once the row is gone; if this fails the image just becomes unreachable
      await files.remove(keys(staff.dealershipId, req.params.id, req.params.photoId));
      return { ok: true };
    });
  });

  // the image itself, for <img src>; the rooftop comes in ?dealership= (tenant.ts)
  app.get<{ Params: { photoId: string; size: string } }>('/api/photos/:photoId/:size', (req, reply) => {
    const size = req.params.size as Size;
    if (!UUID.safeParse(req.params.photoId).success || !SIZES.includes(size)) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      const photo = await kysely(db).selectFrom('sales.inventory_photo').select(['id', 'inventory_unit_id'])
        .where('id', '=', req.params.photoId).executeTakeFirst();
      if (!photo) throw new HttpError(404, 'not_found');
      const data = await files.get(key(staff.dealershipId, photo.inventory_unit_id, photo.id, size));
      if (!data) throw new HttpError(404, 'not_found');
      // photos never change (a replacement gets a new id), so the browser can keep them
      return reply.type('image/webp').header('cache-control', 'private, max-age=31536000, immutable').send(data);
    });
  });
}
