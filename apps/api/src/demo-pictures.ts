// SPDX-License-Identifier: AGPL-3.0-or-later
// Demo pictures for cars that have no photos (seed photos where they match, else drawn), for rooftops loaded
// with ./db/seed scripts. Also swaps earlier drawn pictures for seed photos.
//   docker compose exec -w /app/api app node dist/demo-pictures.js <dealership-id>
// Runs as the app's database role inside that rooftop, like everything else (RLS applies).
import { pool } from './db.js';
import { drawDemoPictures } from './demo.js';

const dealershipId = process.argv[2];
if (!dealershipId) {
  console.error('usage: node dist/demo-pictures.js <dealership-id>');
  process.exit(2);
}
try {
  const n = await drawDemoPictures(dealershipId);
  console.log(`pictures added for ${n} car${n === 1 ? '' : 's'}`);
} catch (err) {
  console.error(err instanceof Error ? err.message : err);
  process.exitCode = 1;
} finally {
  await pool.end();
}
