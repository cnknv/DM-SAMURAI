// SPDX-License-Identifier: AGPL-3.0-or-later
// Facebook: a vehicle catalog feed for Meta Commerce Manager, and the "Post to Marketplace" helper.
// Meta has no API for posting to Marketplace or to a personal profile, so nothing here logs in to Facebook:
// - the feed is a CSV at a secret link that Meta fetches on its own schedule (automotive inventory ads);
// - the helper gives a salesperson the listing text and JPEG photos to post by hand from their own profile.
// Also the listing export: picked cars as a CSV plus their photos in one .zip, to upload to CarGurus, Carfax and other sites by hand.
// The public routes show only what the dealer advertises: available retail cars, their price and photos.
import { randomBytes } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import type pg from 'pg';
import sharp from 'sharp';
import { z } from 'zod';
import {
  bodyStyle, bodyStyleLabel, csvRow, drivetrain, fuelType, listingDescription, listingTitle, transmission, type FeedVehicle,
} from '@dmsamurai/shared/vehicle-feed';
import { pool } from './db.js';
import { requireOwner } from './rooftop.js';
import { files } from './storage.js';
import { HttpError, inDealership, type Staff } from './tenant.js';
import { badInput } from './validate.js';
import { zip } from './zip.js';

const UUID = z.guid();
const TOKEN = /^[A-Za-z0-9_-]{43}$/;
const MAX_IMAGES = 20; // Meta's limit per vehicle
// shortcut: the export .zip is built in memory (up to 50 cars x 20 photos); stream it if dealers need bigger exports
const MAX_EXPORT = 50;
const HELPER_ROLES = ['owner', 'manager', 'office', 'sales'];
const newToken = () => randomBytes(32).toString('base64url');
const base = () => process.env.PUBLIC_URL?.replace(/\/$/, '');
const photoKey = (d: string, u: string, p: string) => `photos/${d}/${u}/${p}-large.webp`;

interface Car extends FeedVehicle {
  id: string; status: string; received_date: string | null; photos: string[];
}

const Coordinate = z.string().trim().regex(/^-?\d{1,3}(\.\d{1,6})?$/, 'up to 6 decimals, like 30.267153');
const Settings = z.object({
  enabled: z.boolean(),
  latitude: z.union([z.literal(''), Coordinate.refine((v) => Math.abs(Number(v)) <= 90, 'between -90 and 90')]),
  longitude: z.union([z.literal(''), Coordinate.refine((v) => Math.abs(Number(v)) <= 180, 'between -180 and 180')]),
  listingUrl: z.union([z.literal(''), z.url({ protocol: /^https$/ }).max(500)]),
  footer: z.string().trim().max(1000),
}).superRefine((v, ctx) => {
  if (!v.enabled) return;
  if (!v.latitude) ctx.addIssue({ code: 'custom', path: ['latitude'], message: 'required' });
  if (!v.longitude) ctx.addIssue({ code: 'custom', path: ['longitude'], message: 'required' });
});

/** Retail cars marked available, with their photo ids in display order. */
async function availableCars(db: pg.PoolClient, unitId?: string) {
  const { rows } = await db.query<Car>(
    `SELECT iu.id, iu.stock_number, iu.list_price, iu.odometer_in, iu.status, iu.received_date::text,
            v.vin, v.model_year, v.make, v.model, v.trim, v.body_style, v.exterior_color, v.interior_color,
            v.engine, v.transmission, v.drivetrain, v.fuel_type, v.title_brand,
            coalesce((SELECT array_agg(p.id ORDER BY p.sort_order, p.created_at) FROM sales.inventory_photo p
                       WHERE p.inventory_unit_id = iu.id), '{}') AS photos
       FROM sales.inventory_unit iu JOIN master.vehicle v ON v.id = iu.vehicle_id
      WHERE iu.status = 'available' AND iu.sale_class = 'retail' AND ($1::uuid IS NULL OR iu.id = $1)
      ORDER BY iu.stock_number`, [unitId ?? null]);
  return rows;
}

/** Why Meta would reject this car (its required fields), or null when it can go in the feed. */
const skipReason = (c: Car) =>
  !c.list_price ? 'No list price' : !c.photos.length ? 'No photos' : c.odometer_in == null ? 'No mileage' : null;

async function dealer(db: pg.PoolClient) {
  const { rows: [d] } = await db.query<{ name: string; city: string | null; state: string | null; postal_code: string | null; country: string; phone: string | null }>(
    'SELECT name, city, state, postal_code, country, phone FROM platform.dealership WHERE id = platform.current_dealership_id()');
  return d!;
}

async function feedRow(db: pg.PoolClient) {
  const { rows: [f] } = await db.query<{ enabled: boolean; token: string; latitude: string | null; longitude: string | null; listing_url: string | null; footer: string | null }>(
    'SELECT enabled, token, latitude::text, longitude::text, listing_url, footer FROM platform.facebook_feed');
  return f ?? null;
}

/** A public feed request: the token names the rooftop, then RLS limits every read to it. */
async function inFeed<T>(token: string, fn: (db: pg.PoolClient, dealershipId: string) => Promise<T>): Promise<T> {
  if (!TOKEN.test(token)) throw new HttpError(404, 'not_found');
  const db = await pool.connect();
  try {
    await db.query('BEGIN READ ONLY');
    const { rows: [r] } = await db.query<{ id: string | null }>('SELECT platform.facebook_feed_dealership($1) AS id', [token]);
    if (!r?.id) throw new HttpError(404, 'not_found');
    await db.query("SELECT set_config('app.dealership_id', $1, true)", [r.id]);
    const out = await fn(db, r.id);
    await db.query('COMMIT');
    return out;
  } catch (err) {
    await db.query('ROLLBACK');
    throw err;
  } finally {
    db.release();
  }
}

const escapeHtml = (s: string) => s.replace(/[&<>"']/g, (ch) => `&#${ch.charCodeAt(0)};`);
const toJpeg = (webp: Buffer) => sharp(webp).jpeg({ quality: 85, mozjpeg: true }).toBuffer();

export function registerFacebookRoutes(app: FastifyInstance) {
  // ---- settings (owners: it lives on the Integrations screen) ----
  app.get('/api/admin/integrations/facebook', (req) =>
    inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const [f, d, cars] = await Promise.all([feedRow(db), dealer(db), availableCars(db)]);
      const skipped = cars.map((c) => ({ c, reason: skipReason(c) })).filter((x) => x.reason)
        .map(({ c, reason }) => ({ id: c.id, stockNumber: c.stock_number, name: listingTitle(c), reason }));
      return {
        enabled: f?.enabled ?? false, latitude: f?.latitude ?? '', longitude: f?.longitude ?? '',
        listingUrl: f?.listing_url ?? '', footer: f?.footer ?? '',
        feedUrl: f && base() ? `${base()}/feeds/facebook/${f.token}/vehicles.csv` : null,
        listed: cars.length - skipped.length, skipped,
        missingAddress: !d.city || !d.state,
      };
    }));

  app.post('/api/admin/integrations/facebook', async (req, reply) => {
    const parsed = Settings.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      await db.query(
        `INSERT INTO platform.facebook_feed (dealership_id, enabled, token, latitude, longitude, listing_url, footer, updated_by)
         VALUES (platform.current_dealership_id(), $1, $2, $3, $4, $5, $6, $7)
         ON CONFLICT (dealership_id) DO UPDATE SET enabled = $1, latitude = $3, longitude = $4, listing_url = $5,
           footer = $6, updated_by = $7, updated_at = now()`,
        [v.enabled, newToken(), v.latitude || null, v.longitude || null, v.listingUrl || null, v.footer || null, staff.appUserId]);
      await audit(db, staff, { facebookFeed: { enabled: v.enabled } });
      return { ok: true };
    });
  });

  // the old link stops working at once: for a link that was shared by mistake
  app.post('/api/admin/integrations/facebook/new-link', (req) =>
    inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const { rowCount } = await db.query('UPDATE platform.facebook_feed SET token = $1, updated_by = $2, updated_at = now()', [newToken(), staff.appUserId]);
      if (!rowCount) throw new HttpError(409, 'feed_not_set_up');
      await audit(db, staff, { facebookFeed: { newLink: true } });
      return { ok: true };
    }));

  // ---- public: what Meta fetches ----
  app.get<{ Params: { token: string } }>('/feeds/facebook/:token/vehicles.csv', (req, reply) =>
    inFeed(req.params.token, async (db) => {
      const [f, d, all] = await Promise.all([feedRow(db), dealer(db), availableCars(db)]);
      const cars = all.filter((c) => !skipReason(c));
      const root = `${base()}/feeds/facebook/${req.params.token}`;
      const images = Math.min(MAX_IMAGES, Math.max(1, ...cars.map((c) => c.photos.length)));
      const header = ['vehicle_id', 'title', 'description', 'url', 'make', 'model', 'year', 'mileage.value', 'mileage.unit',
        'body_style', 'price', 'exterior_color', 'state_of_vehicle', 'vin', 'trim', 'transmission', 'drivetrain', 'fuel_type',
        'interior_color', 'availability', 'date_first_on_lot', 'stock_number', 'dealer_name', 'dealer_phone',
        'latitude', 'longitude', 'address.city', 'address.region', 'address.postal_code', 'address.country',
        ...Array.from({ length: images }, (_, i) => `image[${i}].url`)];
      const rows = cars.map((c) => csvRow([
        c.vin, listingTitle(c), listingDescription(c, f?.footer),
        f?.listing_url ? f.listing_url.replaceAll('{vin}', c.vin).replaceAll('{stock}', encodeURIComponent(c.stock_number)) : `${root}/cars/${c.id}`,
        c.make, c.model, c.model_year, c.odometer_in, 'MI', bodyStyle(c.body_style), `${c.list_price} USD`,
        c.exterior_color || 'Other', 'Used', c.vin, c.trim, transmission(c.transmission), drivetrain(c.drivetrain), fuelType(c.fuel_type),
        c.interior_color, 'available', c.received_date, c.stock_number, d.name, d.phone,
        f?.latitude, f?.longitude, d.city, d.state, d.postal_code, d.country,
        ...Array.from({ length: images }, (_, i) => (c.photos[i] ? `${root}/photos/${c.photos[i]}` : '')),
      ]));
      return reply.type('text/csv; charset=utf-8').header('cache-control', 'no-store')
        .send(`${[csvRow(header), ...rows].join('\r\n')}\r\n`);
    }));

  // Meta takes JPEG; ours are stored as WebP
  app.get<{ Params: { token: string; photoId: string } }>('/feeds/facebook/:token/photos/:photoId', (req, reply) => {
    if (!UUID.safeParse(req.params.photoId).success) throw new HttpError(404, 'not_found');
    return inFeed(req.params.token, async (db, dealershipId) => {
      const { rows: [p] } = await db.query<{ inventory_unit_id: string }>(
        `SELECT p.inventory_unit_id FROM sales.inventory_photo p JOIN sales.inventory_unit iu ON iu.id = p.inventory_unit_id
          WHERE p.id = $1 AND iu.status = 'available' AND iu.sale_class = 'retail'`, [req.params.photoId]);
      const data = p && await files.get(photoKey(dealershipId, p.inventory_unit_id, req.params.photoId));
      if (!data) throw new HttpError(404, 'not_found');
      return reply.type('image/jpeg').header('cache-control', 'public, max-age=86400').send(await toJpeg(data));
    });
  });

  // the car page the feed links to when the dealer has no website of their own
  app.get<{ Params: { token: string; id: string } }>('/feeds/facebook/:token/cars/:id', (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inFeed(req.params.token, async (db) => {
      const [f, d, [c]] = await Promise.all([feedRow(db), dealer(db), availableCars(db, req.params.id)]);
      if (!c || skipReason(c)) {
        return reply.code(404).type('text/html; charset=utf-8').send('<!doctype html><meta charset="utf-8"><title>Sold</title><p>This car is no longer available.</p>');
      }
      const e = escapeHtml;
      // Intl formats the decimal string exactly (never through a JS number)
      const price = new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format(c.list_price as Intl.StringNumericLiteral);
      const photo = (id: string) => `${base()}/feeds/facebook/${req.params.token}/photos/${id}`;
      const where = [d.city, d.state].filter(Boolean).join(', ');
      const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${e(listingTitle(c))} · ${e(d.name)}</title>
<style>body{font:16px/1.5 system-ui,sans-serif;max-width:60rem;margin:0 auto;padding:1rem;color:#1d1918}
.photos{display:grid;grid-template-columns:repeat(auto-fill,minmax(16rem,1fr));gap:.5rem}.photos img{width:100%;border-radius:.5rem}
.price{font-size:1.75rem;font-weight:700}pre{white-space:pre-wrap;font:inherit}</style></head><body>
<h1>${e(listingTitle(c))}</h1><p class="price">${e(price)}</p>
<div class="photos">${c.photos.slice(0, MAX_IMAGES).map((p, i) => `<img src="${photo(p)}" alt="Photo ${i + 1}" loading="lazy">`).join('')}</div>
<pre>${e(listingDescription(c, f?.footer))}</pre>
<p><strong>${e(d.name)}</strong>${where ? ` · ${e(where)}` : ''}${d.phone ? ` · <a href="tel:${e(d.phone)}">${e(d.phone)}</a>` : ''}</p>
</body></html>`;
      return reply.type('text/html; charset=utf-8').header('cache-control', 'no-store').send(html);
    });
  });

  // ---- the "Post to Marketplace" helper ----
  app.get<{ Params: { id: string } }>('/api/inventory/:id/marketplace', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireHelperRole(staff);
      const [f, [c]] = await Promise.all([feedRow(db), availableCars(db, req.params.id)]);
      if (!c) throw new HttpError(409, 'not_available');
      return {
        title: listingTitle(c), description: listingDescription(c, f?.footer), price: c.list_price, mileage: c.odometer_in,
        year: c.model_year, make: c.make, model: c.model, bodyStyle: bodyStyleLabel(c.body_style),
        exteriorColor: c.exterior_color, interiorColor: c.interior_color,
        fuel: c.fuel_type ? fuelType(c.fuel_type).charAt(0) + fuelType(c.fuel_type).slice(1).toLowerCase() : null,
        transmission: transmission(c.transmission) || null, cleanTitle: c.title_brand === 'clean', photos: c.photos.slice(0, MAX_IMAGES),
      };
    });
  });

  // all of a car's photos (Facebook's 20 at most) as JPEGs in one .zip: browsers block a page starting many downloads
  app.get<{ Params: { id: string } }>('/api/inventory/:id/photos.zip', (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireHelperRole(staff);
      const { rows } = await db.query<{ id: string; stock_number: string }>(
        `SELECT p.id, iu.stock_number FROM sales.inventory_photo p JOIN sales.inventory_unit iu ON iu.id = p.inventory_unit_id
          WHERE iu.id = $1 ORDER BY p.sort_order, p.created_at LIMIT ${MAX_IMAGES}`, [req.params.id]);
      if (!rows.length) throw new HttpError(404, 'no_photos');
      const stock = rows[0]!.stock_number.replace(/[^A-Za-z0-9_-]/g, '');
      const entries = await Promise.all(rows.map(async (p, i) => {
        const data = await files.get(photoKey(staff.dealershipId, req.params.id, p.id));
        return data && { name: `${stock}-${String(i + 1).padStart(2, '0')}.jpg`, data: await toJpeg(data) };
      }));
      return reply.type('application/zip').header('content-disposition', `attachment; filename="${stock}-photos.zip"`)
        .send(zip(entries.flatMap((e) => (e ? [e] : []))));
    });
  });

  // listing export: the picked cars (any status) as vehicles.csv + photos/<stock>-01.jpg …, for listing sites' upload pages
  app.post('/api/inventory/export', async (req, reply) => {
    const parsed = z.object({ ids: z.array(UUID).min(1).max(MAX_EXPORT) }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const ids = [...new Set(parsed.data.ids)];
    return inDealership(req, async (db, staff) => {
      requireHelperRole(staff);
      const [f, d] = await Promise.all([feedRow(db), dealer(db)]);
      const { rows: cars } = await db.query<Car>(
        `SELECT iu.id, iu.stock_number, iu.list_price, iu.odometer_in, iu.status, iu.received_date::text,
                v.vin, v.model_year, v.make, v.model, v.trim, v.body_style, v.exterior_color, v.interior_color,
                v.engine, v.transmission, v.drivetrain, v.fuel_type, v.title_brand,
                coalesce((SELECT array_agg(p.id ORDER BY p.sort_order, p.created_at) FROM sales.inventory_photo p
                           WHERE p.inventory_unit_id = iu.id), '{}') AS photos
           FROM sales.inventory_unit iu JOIN master.vehicle v ON v.id = iu.vehicle_id
          WHERE iu.id = ANY($1::uuid[]) ORDER BY iu.stock_number`, [ids]);
      if (cars.length !== ids.length) throw new HttpError(404, 'not_found'); // another rooftop's car, or deleted
      const photos: { name: string; data: Buffer }[] = [];
      const rows: string[] = [];
      for (const c of cars) {
        const stock = c.stock_number.replace(/[^A-Za-z0-9_-]/g, '') || c.vin;
        const names: string[] = [];
        // one car at a time: a few dozen photos in memory, not hundreds
        for (const [i, id] of c.photos.slice(0, MAX_IMAGES).entries()) {
          const data = await files.get(photoKey(staff.dealershipId, c.id, id));
          if (!data) continue;
          const name = `photos/${stock}-${String(i + 1).padStart(2, '0')}.jpg`;
          photos.push({ name, data: await toJpeg(data) });
          names.push(name.slice('photos/'.length));
        }
        rows.push(csvRow([
          c.stock_number, c.vin, c.model_year, c.make, c.model, c.trim, c.odometer_in, c.list_price, 'Used',
          bodyStyleLabel(c.body_style), c.exterior_color, c.interior_color, c.engine, transmission(c.transmission) || null,
          drivetrain(c.drivetrain) || null, fuelType(c.fuel_type) || null, c.title_brand, listingTitle(c), listingDescription(c, f?.footer),
          names.length, names.join('|'), d.name, d.phone, d.city, d.state, d.postal_code,
        ]));
      }
      const header = ['Stock Number', 'VIN', 'Year', 'Make', 'Model', 'Trim', 'Mileage', 'Price', 'Condition', 'Body Style',
        'Exterior Color', 'Interior Color', 'Engine', 'Transmission', 'Drivetrain', 'Fuel Type', 'Title', 'Listing Title', 'Description',
        'Photo Count', 'Photo Files', 'Dealer Name', 'Dealer Phone', 'Dealer City', 'Dealer State', 'Dealer ZIP'];
      const csv = Buffer.from(`\uFEFF${[csvRow(header), ...rows].join('\r\n')}\r\n`, 'utf8'); // the BOM: Excel then reads it as UTF-8
      const day = new Date().toISOString().slice(0, 10);
      return reply.type('application/zip').header('content-disposition', `attachment; filename="inventory-export-${day}.zip"`)
        .send(zip([{ name: 'vehicles.csv', data: csv }, ...photos]));
    });
  });

  // one photo as a JPEG download, to upload to Facebook by hand; the rooftop comes in ?dealership= (tenant.ts)
  app.get<{ Params: { photoId: string } }>('/api/photos/:photoId/jpg', (req, reply) => {
    if (!UUID.safeParse(req.params.photoId).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireHelperRole(staff);
      const { rows: [p] } = await db.query<{ inventory_unit_id: string; stock_number: string; n: number }>(
        `SELECT p.inventory_unit_id, iu.stock_number,
                (SELECT count(*) FROM sales.inventory_photo q WHERE q.inventory_unit_id = p.inventory_unit_id
                   AND (q.sort_order, q.created_at) <= (p.sort_order, p.created_at))::int AS n
           FROM sales.inventory_photo p JOIN sales.inventory_unit iu ON iu.id = p.inventory_unit_id WHERE p.id = $1`,
        [req.params.photoId]);
      const data = p && await files.get(photoKey(staff.dealershipId, p.inventory_unit_id, req.params.photoId));
      if (!data) throw new HttpError(404, 'not_found');
      const name = `${p.stock_number.replace(/[^A-Za-z0-9_-]/g, '')}-${String(p.n).padStart(2, '0')}.jpg`;
      return reply.type('image/jpeg').header('content-disposition', `attachment; filename="${name}"`).send(await toJpeg(data));
    });
  });
}

function requireHelperRole(staff: Staff) {
  if (!staff.roles.some((r) => HELPER_ROLES.includes(r))) throw new HttpError(403, 'not_allowed');
}

async function audit(db: pg.PoolClient, staff: Staff, changes: object) {
  await db.query(
    `INSERT INTO platform.audit_log (dealership_id, user_id, table_name, record_id, action, changed_fields)
     VALUES ($1, $2, 'facebook_feed', $1, 'update', $3)`, [staff.dealershipId, staff.appUserId, JSON.stringify(changes)]);
}
