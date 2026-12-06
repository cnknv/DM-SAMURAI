// SPDX-License-Identifier: AGPL-3.0-or-later
// VIN decoding through NHTSA's free vPIC service (US government, no account or key needed).
// Optional: VIN_DECODER=off turns it off and the screens just ask for year/make/model by hand.
// Only the VIN leaves the server, only when someone types one in, and outside any transaction.
import type { FastifyInstance } from 'fastify';
import { fromVpic, VIN, type Vpic } from '@dmsamurai/shared/vin';
import { HttpError, requireSession } from './tenant.js';

const enabled = (process.env.VIN_DECODER ?? 'nhtsa') !== 'off';

export function registerVinRoutes(app: FastifyInstance) {
  app.get<{ Params: { vin: string } }>('/api/vin/:vin', async (req) => {
    await requireSession(req);
    if (!enabled) throw new HttpError(404, 'decoder_off');
    const vin = req.params.vin.toUpperCase();
    if (!VIN.test(vin)) throw new HttpError(400, 'bad_vin');
    let res: Response;
    try {
      res = await fetch(`https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/${vin}?format=json`, { signal: AbortSignal.timeout(8000) });
    } catch {
      throw new HttpError(502, 'decoder_unavailable');
    }
    if (!res.ok) throw new HttpError(502, 'decoder_unavailable');
    const r = ((await res.json()) as { Results?: Vpic[] }).Results?.[0];
    const out = r && fromVpic(r);
    if (!out?.make) throw new HttpError(404, 'vin_not_found');
    return out;
  });
}
