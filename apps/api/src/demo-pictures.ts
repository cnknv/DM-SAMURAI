// SPDX-License-Identifier: AGPL-3.0-or-later
// Draws demo pictures for cars that have no photos, for rooftops loaded with ./db/seed scripts.
//   docker compose exec -w /app/api app node dist/demo-pictures.js <dealership-id>
// Runs as the app's database role inside that rooftop, like everything else (RLS applies).
import { pool } from './db.js';
import { drawPictures } from './demo.js';
import { files } from './storage.js';

const dealershipId = process.argv[2];
if (!dealershipId) {
  console.error('usage: node dist/demo-pictures.js <dealership-id>');
  process.exit(2);
}
const db = await pool.connect();
const written: string[] = [];
try {
  await db.query('BEGIN');
  await db.query("SELECT set_config('app.dealership_id', $1, true)", [dealershipId]);
  // pictures are credited to the rooftop's first owner
  const { rows: [owner] } = await db.query<{ id: string }>(
    `SELECT u.id FROM platform.app_user u JOIN platform.user_role ur ON ur.user_id = u.id AND ur.dealership_id = $1
       JOIN platform.role r ON r.id = ur.role_id AND r.code = 'owner' ORDER BY u.created_at LIMIT 1`, [dealershipId]);
  if (!owner) throw new Error('no owner at that rooftop');
  await db.query("SELECT set_config('app.user_id', $1, true)", [owner.id]);
  const n = await drawPictures(db, dealershipId, owner.id, written);
  await db.query('COMMIT');
  console.log(`pictures drawn for ${n} car${n === 1 ? '' : 's'}`);
} catch (err) {
  await db.query('ROLLBACK').catch(() => {});
  await files.remove(written);
  console.error(err instanceof Error ? err.message : err);
  process.exitCode = 1;
} finally {
  db.release();
  await pool.end();
}
