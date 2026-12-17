// SPDX-License-Identifier: AGPL-3.0-or-later
// "Start with demo data" in the first-run wizard: the same seed files as ./db/seed/load-demo.sh
// (inventory, customers, deals, trade-ins, all posted to the books), plus a drawn picture of each car.
// Runs as the app's own database role inside the new rooftop (RLS applies), never as the owner.
// The VIN registry is shared by every dealership in the database, so each load gets its own VIN serials.
import { randomInt, randomUUID } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import sharp from 'sharp';
import type pg from 'pg';
import { pool } from './db.js';
import { keys, toWebp } from './photos.js';
import { files } from './storage.js';

const SEED_DIR = process.env.DS_SEED_DIR ?? '/app/db/seed';
const SEEDS = ['demo.sql', 'demo-deals.sql', 'demo-trades.sql'];

/** psql script → plain SQL: drop meta-commands and its own BEGIN/COMMIT; the caller's transaction wraps it */
export function seedSql(script: string, vinOffset: number): string {
  return script.split('\n')
    .filter((l) => !l.startsWith('\\') && l !== 'BEGIN;' && l !== 'COMMIT;' && !l.startsWith("SELECT set_config('seed.dealership_id'"))
    .join('\n')
    // same offset for every literal, so the scripts' own "already loaded?" checks still match
    .replace(/'([A-HJ-NPR-Z0-9]{12})(\d{5})'/g, (_m, head: string, serial: string) =>
      `'${head}${String((Number(serial) + vinOffset) % 100_000).padStart(5, '0')}'`);
}

const PAINT: Record<string, string> = {
  white: '#EEF0F2', black: '#1E1F22', silver: '#BFC4C9', gray: '#6C7176', blue: '#2C5DA6', red: '#B4252B',
};

/** a side view of the car, in its colour: a stand-in for real photos */
export function carSvg(color: string | null, body: string | null): string {
  const paint = PAINT[(color ?? '').toLowerCase()] ?? '#8A8F94';
  const b = (body ?? '').toLowerCase();
  const tall = /suv|van/.test(b);
  const truck = /cab|pickup|truck/.test(b);
  const roofY = tall || truck ? 250 : 290;
  // the car faces right (headlight on the right): trucks have the cab at the front and an open bed behind,
  // SUVs and vans a flat roof to an upright tailgate, sedans a sloped rear window
  const base = roofY + 140;
  const [rearBottom, rearTop, frontTop, frontBottom] = truck ? [780, 820, 1150, 1250] : tall ? [215, 235, 1130, 1250] : [420, 560, 1080, 1220];
  const cabin = `M${rearBottom} ${base} L${rearTop} ${roofY} L${frontTop} ${roofY} L${frontBottom} ${base} Z`;
  const glass = `M${rearBottom + 45} ${base - 15} L${rearTop + 30} ${roofY + 20} L${frontTop - 15} ${roofY + 20} L${frontBottom - 35} ${base - 15} Z`;
  const wheel = (x: number) =>
    `<circle cx="${x}" cy="610" r="92" fill="#16171A"/><circle cx="${x}" cy="610" r="50" fill="#9EA3A8"/><circle cx="${x}" cy="610" r="14" fill="#4A4E52"/>`;
  return `<svg xmlns="http://www.w3.org/2000/svg" width="1600" height="1000" viewBox="0 0 1600 1000">
  <defs><linearGradient id="sky" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#DCE6EF"/><stop offset="1" stop-color="#F6F3EE"/></linearGradient></defs>
  <rect width="1600" height="1000" fill="url(#sky)"/>
  <rect y="690" width="1600" height="310" fill="#B9B5AD"/>
  <ellipse cx="800" cy="700" rx="600" ry="34" fill="#000" opacity=".18"/>
  <path d="${cabin}" fill="${paint}" stroke="#00000033" stroke-width="4"/>
  <path d="${glass}" fill="#2B3540" opacity=".85"/>
  <path d="M220 ${roofY + 140} L1380 ${roofY + 140} Q1420 ${roofY + 150} 1420 ${roofY + 200} L1420 640 L180 640 L180 ${roofY + 200} Q180 ${roofY + 150} 220 ${roofY + 140} Z"
        fill="${paint}" stroke="#00000033" stroke-width="4"/>
  <rect x="1360" y="${roofY + 175}" width="50" height="26" rx="6" fill="#F4E7B0"/>
  <rect x="190" y="${roofY + 175}" width="40" height="26" rx="6" fill="#C2312F"/>
  <line x1="200" y1="${roofY + 260}" x2="1400" y2="${roofY + 260}" stroke="#00000026" stroke-width="5"/>
  ${wheel(430)}${wheel(1170)}
</svg>`;
}

/**
 * One drawn picture for every car at the rooftop that has no photos yet (real uploads are left alone).
 * Runs in the caller's transaction, with app.dealership_id already set; `written` collects the files so
 * the caller can remove them if the transaction fails. Photo counts follow by trigger.
 */
export async function drawPictures(db: pg.PoolClient, dealershipId: string, appUserId: string, written: string[]): Promise<number> {
  const { rows: cars } = await db.query<{ id: string; exterior_color: string | null; body_style: string | null }>(
    `SELECT iu.id, v.exterior_color, v.body_style FROM sales.inventory_unit iu JOIN master.vehicle v ON v.id = iu.vehicle_id
      WHERE iu.dealership_id = $1 AND NOT EXISTS (SELECT 1 FROM sales.inventory_photo p WHERE p.inventory_unit_id = iu.id)`,
    [dealershipId]);
  for (const car of cars) {
    const photo = await toWebp(await sharp(Buffer.from(carSvg(car.exterior_color, car.body_style))).png().toBuffer());
    const id = randomUUID();
    const [large, thumb] = keys(dealershipId, car.id, id);
    await files.put(large!, photo.large);
    await files.put(thumb!, photo.thumb);
    written.push(large!, thumb!);
    await db.query(
      `INSERT INTO sales.inventory_photo (id, inventory_unit_id, sort_order, width, height, bytes, uploaded_by)
       VALUES ($1, $2, 0, $3, $4, $5, $6)`,
      [id, car.id, photo.width, photo.height, photo.large.length + photo.thumb.length, appUserId]);
  }
  return cars.length;
}

/** drawPictures in its own transaction, credited to the rooftop's first owner. Returns how many cars got one. */
export async function drawDemoPictures(dealershipId: string): Promise<number> {
  const db = await pool.connect();
  const written: string[] = [];
  try {
    await db.query('BEGIN');
    await db.query("SELECT set_config('app.dealership_id', $1, true)", [dealershipId]);
    const { rows: [owner] } = await db.query<{ id: string }>(
      `SELECT u.id FROM platform.app_user u JOIN platform.user_role ur ON ur.user_id = u.id AND ur.dealership_id = $1
         JOIN platform.role r ON r.id = ur.role_id AND r.code = 'owner' ORDER BY u.created_at LIMIT 1`, [dealershipId]);
    if (!owner) throw new Error('no owner at that rooftop');
    await db.query("SELECT set_config('app.user_id', $1, true)", [owner.id]);
    const n = await drawPictures(db, dealershipId, owner.id, written);
    await db.query('COMMIT');
    return n;
  } catch (err) {
    await db.query('ROLLBACK').catch(() => {});
    await files.remove(written);
    throw err;
  } finally {
    db.release();
  }
}

/** Loads the demo into a rooftop that was just created. One transaction: all of it, or none of it. */
export async function loadDemoData(dealershipId: string, authSubject: string): Promise<void> {
  const scripts = await Promise.all(SEEDS.map((f) => readFile(join(SEED_DIR, f), 'utf8')));
  const db = await pool.connect();
  const written: string[] = [];
  try {
    await db.query('BEGIN');
    await db.query(`SELECT set_config('app.dealership_id', $1, true), set_config('seed.dealership_id', $1, true)`, [dealershipId]);
    const { rows: [me] } = await db.query<{ id: string }>('SELECT id FROM platform.app_user WHERE auth_subject = $1', [authSubject]);
    if (!me) throw new Error('demo data: owner not found');
    const appUserId = me.id;
    await db.query("SELECT set_config('app.user_id', $1, true)", [appUserId]);
    const offset = randomInt(1, 100_000);
    for (const s of scripts) await db.query(seedSql(s, offset));

    await drawPictures(db, dealershipId, appUserId, written);
    await db.query('COMMIT');
  } catch (err) {
    await db.query('ROLLBACK').catch(() => {});
    await files.remove(written);
    throw err;
  } finally {
    db.release();
  }
}
