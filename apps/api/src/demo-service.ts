// SPDX-License-Identifier: AGPL-3.0-or-later
// Demo service department, for trying the app: labor rates, a technician, a parts catalog with shelf stock and a supplier
// delivery, and repair orders at every step (estimate, in the shop, work done, unpaid, paid, lot-car recon).
// Part of the demo loans run (demo-loans.ts): it goes through the app's own API with that run's short-lived owner login,
// so the repair orders, stock and books are exactly what the screens make. Safe next to real data and safe to run again: it's skipped
// when its own customers are already there, keeps labor rates already set, and uses catalog parts that already exist.
// Names are made up; phones use the 555-01xx range reserved for fiction.
import { randomInt } from 'node:crypto';
import { addDays } from '@dmsamurai/shared/dates';
import type pg from 'pg';

type Api = <T = { id: string }>(path: string, body?: unknown) => Promise<T>;
interface Ctx { db: pg.Client; dealershipId: string; org: string; today: string }

const VIN_CHARS = 'ABCDEFGHJKLMNPRSTUVWXYZ0123456789';
const vin = (wmi: string) => (wmi + 'XYZ' + Array.from({ length: 6 }, () => VIN_CHARS[randomInt(VIN_CHARS.length)]).join('')).slice(0, 17);

// part # → the catalog part; onHand > 0 is shelf stock already there (starting stock in the books)
const PARTS = [
  { stockNumber: '', partNumber: 'D1210', brand: 'Acme', description: 'Brake pads, front, ceramic', category: 'Brakes', defaultCost: '32.50', defaultPrice: '74.99', isStocked: true, onHand: '8', minQty: '4', binLocation: 'A-1', warrantyMonths: 24, fits: 'Honda Civic 2012-2015, Accord' },
  { stockNumber: '', partNumber: 'R5521', brand: 'Acme', description: 'Brake rotor, front', category: 'Brakes', defaultCost: '41.25', defaultPrice: '89.95', isStocked: true, onHand: '6', minQty: '2', binLocation: 'A-2', warrantyMonths: 12, fits: 'Honda Civic 2012-2015' },
  { stockNumber: '', partNumber: 'FL-820S', brand: 'Motorcraft', description: 'Oil filter', category: 'Filters', defaultCost: '4.20', defaultPrice: '12.99', isStocked: true, onHand: '3', minQty: '10', binLocation: 'B-1', upc: '0031508208209', altNumbers: 'PH8A, 51515', fits: 'Ford F-150, Escape, Fusion' },
  { stockNumber: '', partNumber: 'OIL-5W30-QT', brand: 'Valvoline', description: 'Motor oil 5W-30, quart', category: 'Fluids', defaultCost: '5.10', defaultPrice: '9.49', isStocked: true, onHand: '48', minQty: '24', binLocation: 'B-4' },
  { stockNumber: '', partNumber: 'AF-1137', brand: 'Fram', description: 'Engine air filter', category: 'Filters', defaultCost: '9.80', defaultPrice: '24.99', isStocked: true, onHand: '5', minQty: '3', binLocation: 'B-2' },
  { stockNumber: '', partNumber: 'BAT-H6', brand: 'Interstate', description: 'Battery, group H6', category: 'Electrical', defaultCost: '118.00', defaultPrice: '189.99', isStocked: true, onHand: '4', minQty: '2', binLocation: 'C-1', coreCharge: '22.00', warrantyMonths: 36 },
  { stockNumber: '', partNumber: 'WB-22', brand: 'Bosch', description: 'Wiper blade, 22 in', category: 'Wipers', defaultCost: '6.00', defaultPrice: '14.99', isStocked: true, onHand: '12', minQty: '6', binLocation: 'D-1' },
  { stockNumber: '', partNumber: 'BF-DOT3', brand: 'Prestone', description: 'Brake fluid DOT 3, 32 oz', category: 'Fluids', defaultCost: '7.40', defaultPrice: '16.99', isStocked: true, onHand: '1', minQty: '3', binLocation: 'B-5' },
  { stockNumber: '', partNumber: 'ALT-2210R', brand: 'Acme', description: 'Alternator, remanufactured', category: 'Electrical', defaultCost: '138.00', defaultPrice: '279.99', isStocked: false, coreCharge: '45.00', warrantyMonths: 12, fits: 'Ford F-150 2015-2020' },
  { stockNumber: '', partNumber: 'TPMS-433', brand: 'Schrader', description: 'Tire pressure sensor', category: 'Tires', defaultCost: '28.00', defaultPrice: '64.99', isStocked: false },
] as const;

export async function loadDemoService(api: Api, { db, dealershipId, org, today }: Ctx): Promise<string> {
  const one = async <T>(text: string, values: unknown[] = []) => (await db.query<T & pg.QueryResultRow>(text, values)).rows[0];
  if (await one(`SELECT 1 FROM master.customer WHERE dealership_id = $1 AND first_name = 'Lena' AND last_name = 'Ortiz'`, [dealershipId])) {
    return 'service demo already loaded';
  }
  const shop = (await one<{ sells: boolean; has: boolean }>('SELECT sells_cars AS sells, has_service AS has FROM platform.dealership WHERE id = $1', [dealershipId]))!;
  if (!shop.has) return 'no repair shop at this rooftop: service demo skipped';

  // a technician to assign jobs to (no login: invite them from Admin → Users to let them sign in)
  const tech = (await one<{ id: string }>(`SELECT id FROM platform.app_user WHERE organization_id = $1 AND first_name = 'Tony' AND last_name = 'Navarro'`, [org]))
    ?? (await one<{ id: string }>(
      `INSERT INTO platform.app_user (organization_id, email, first_name, last_name) VALUES ($1, $2, 'Tony', 'Navarro') RETURNING id`,
      [org, `tony.navarro.${randomInt(1e6)}@example.com`]))!;
  await db.query(`INSERT INTO platform.user_role SELECT $1, $2, id FROM platform.role WHERE code = 'technician' ON CONFLICT DO NOTHING`, [tech.id, dealershipId]);

  // the shop's own rates win; the demo's when none are set
  const rates = await api<{ rates: { customer: string | null; internal: string | null } }>('/api/service/options');
  if (!rates.rates.customer || !rates.rates.internal) await api('/api/service/rates', { customer: rates.rates.customer ?? '125', internal: rates.rates.internal ?? '65' });

  // a part already in the catalog (same part # and brand) is used as it is
  const part: Record<string, { id: string; p: (typeof PARTS)[number] }> = {};
  const mine = new Set<string>();
  for (const p of PARTS) {
    const have = await one<{ id: string }>(
      `SELECT id FROM service.part WHERE dealership_id = $1 AND upper(part_number) = upper($2) AND coalesce(upper(brand), '') = upper($3)`, [dealershipId, p.partNumber, p.brand]);
    part[p.partNumber] = { id: have?.id ?? (await api('/api/service/parts', { ...p })).id, p };
    if (!have) mine.add(p.partNumber);
  }
  // a supplier's delivery, owed on account
  // only on parts the demo added: the shop's own may not be kept on the shelf
  if (mine.has('FL-820S')) {
    await api(`/api/service/parts/${part['FL-820S']!.id}/receive`, { quantity: '12', unitCost: '4.35', newVendor: 'Capital Auto Parts', invoiceNumber: `CAP-${randomInt(10000, 99999)}`, paid: false });
  }
  if (mine.has('WB-22')) await api(`/api/service/parts/${part['WB-22']!.id}/count`, { onHand: '11' }); // one went missing

  const line = (pn: string, quantity = '1') => {
    const { id, p } = part[pn]!;
    const lines: Record<string, unknown>[] = [{ partId: id, partNumber: p.partNumber, description: p.description, quantity, unitCost: p.defaultCost, unitPrice: p.defaultPrice, taxable: true }];
    // the core deposit is its own line, as the repair order screen adds it
    if ('coreCharge' in p) lines.push({ partNumber: '', description: `Core charge: ${p.description}`, quantity: '1', unitCost: '0', unitPrice: p.coreCharge, taxable: true });
    return lines;
  };
  const job = (j: { complaint: string; cause?: string; correction?: string; hours: string; status?: string; payType?: string; parts?: unknown[]; tech?: boolean }) => ({
    payType: j.payType ?? 'customer', status: j.status ?? 'approved', complaint: j.complaint, cause: j.cause ?? '', correction: j.correction ?? '',
    hours: j.hours, rate: j.payType === 'internal' ? '65' : '125', technicianId: j.tech === false ? null : tech.id, parts: j.parts ?? [],
  });
  const supplies = { code: 'shop_supplies', description: '', amount: '9.95', taxable: true };
  const promised = (days: number, hour: string) => `${addDays(today, days)}T${hour}`;
  const openRo = async (first: string, last: string, phone: string, car: [number, string, string, string], miles: number, concern: string, promisedAt: string | null) => {
    // someone at the rooftop already has this (made-up) phone: the repair order is theirs
    const known = await one<{ id: string }>(
      `SELECT c.id FROM master.customer c JOIN master.customer_contact_point p ON p.customer_id = c.id WHERE c.dealership_id = $1 AND p.value = $2 LIMIT 1`,
      [dealershipId, `+1${phone.replace(/\D/g, '')}`]);
    return api('/api/service/ros', {
      roType: 'customer', ...(known ? { customerId: known.id } : { newCustomer: { firstName: first, lastName: last, phone } }),
      vehicle: { vin: vin(car[3]), modelYear: car[0], make: car[1], model: car[2] }, mileageIn: miles, promisedAt, concern,
    });
  };
  const save = (id: string, miles: number | null, jobs: unknown[], fees: unknown[] = [supplies]) => api(`/api/service/ros/${id}`, { mileageIn: miles, jobs, fees });
  const finish = async (id: string, method: string, paid: boolean) => {
    await api(`/api/service/ros/${id}/approve`, { method });
    await api(`/api/service/ros/${id}/complete`, {});
    const ro = await api<{ totals: { total: string } }>(`/api/service/ros/${id}/invoice`, {});
    if (paid) await api(`/api/service/ros/${id}/payments`, { method: 'credit_card', amount: ro.totals.total, reference: '4417' });
  };
  let n = 0;

  // paid and closed: front brakes from the shelf
  let ro = await openRo('Lena', 'Ortiz', '512 555 0160', [2014, 'Honda', 'Civic', '19XFB2F5'], 118240, 'Grinding from the front when braking', null);
  await save(ro.id, 118240, [job({ complaint: 'Grinding from the front when braking', cause: 'Front pads at 2 mm, rotors scored', correction: 'Replaced front pads and rotors, road tested',
    hours: '1.8', parts: [...line('D1210'), ...line('R5521', '2')] })]);
  await finish(ro.id, 'in_person', true); n++;

  // invoiced, not paid yet: battery (with its core) and an oil change
  ro = await openRo('Samuel', 'Okafor', '512 555 0161', [2016, 'Ford', 'Fusion', '3FA6P0HD'], 96410, "Slow to start in the morning; due for an oil change", null);
  await save(ro.id, 96410, [
    job({ complaint: 'Slow to start in the morning', cause: 'Battery failed load test at 7.9 V', correction: 'Replaced battery, tested charging system: good', hours: '0.5', parts: line('BAT-H6') }),
    job({ complaint: 'Oil change', cause: 'Due by mileage', correction: 'Changed oil and filter, reset reminder', hours: '0.4', parts: [...line('FL-820S'), ...line('OIL-5W30-QT', '5')] }),
  ]);
  await finish(ro.id, 'phone_recorded', false); n++;

  // work done, waiting to be invoiced (the customer declined the tires)
  ro = await openRo('Priya', 'Raman', '512 555 0162', [2017, 'Toyota', 'Camry', '4T1BF1FK'], 74380, 'Check engine light; tire light on', promised(0, '17:00'));
  await save(ro.id, 74380, [
    job({ complaint: 'Check engine light', cause: 'P0171 lean: dirty air filter and a cracked intake boot', correction: 'Replaced air filter, sealed intake boot, cleared code, road tested', hours: '1.0', parts: line('AF-1137') }),
    job({ complaint: 'Tire pressure light', status: 'declined', hours: '0.6', parts: line('TPMS-433'), tech: false }),
  ]);
  await api(`/api/service/ros/${ro.id}/approve`, { method: 'text' });
  await api(`/api/service/ros/${ro.id}/complete`, {}); n++;

  // in the shop: approved, Tony hasn't written his notes yet (it's on his My jobs)
  ro = await openRo('Darnell', 'Brooks', '512 555 0163', [2015, 'Ford', 'F-150', '1FTEW1EF'], 131900, 'Battery light on, dims at idle', promised(1, '12:00'));
  await save(ro.id, 131900, [
    job({ complaint: 'Battery light on, lights dim at idle', hours: '1.6', parts: line('ALT-2210R') }),
    job({ complaint: 'Wipers streaking', hours: '0.1', parts: line('WB-22', '2') }),
  ]);
  await api(`/api/service/ros/${ro.id}/approve`, { method: 'phone_recorded' }); n++;

  // estimate: brake fluid flush recommended, waiting for the customer
  ro = await openRo('Helen', 'Park', '512 555 0164', [2013, 'Toyota', 'Corolla', '2T1BURHE'], 142050, 'Soft brake pedal', promised(2, '10:00'));
  await save(ro.id, 142050, [
    job({ complaint: 'Soft brake pedal', cause: 'Fluid dark, 3 % moisture', hours: '0.8', status: 'recommended', parts: line('BF-DOT3', '2') }),
    job({ complaint: 'Multi-point inspection', cause: 'Front tires at 4/32', correction: 'Inspected, noted tires', hours: '0.3', status: 'approved' }),
  ]); n++;

  // lot cars (when the rooftop sells cars): one recon in the shop, one posted to the car's cost
  if (shop.sells) {
    const recon = (await db.query<{ id: string; stock_number: string }>(
      `SELECT id, stock_number FROM sales.inventory_unit WHERE dealership_id = $1 AND status = 'in_recon' ORDER BY stock_number LIMIT 2`, [dealershipId])).rows;
    for (const [i, u] of recon.entries()) {
      ro = await api('/api/service/ros', { roType: 'internal', inventoryUnitId: u.id, concern: 'Safety inspection and recon' });
      await save(ro.id, null, [job({ payType: 'internal', complaint: 'Safety inspection and recon',
        ...(i === 0 ? { cause: 'Wipers torn, air filter dirty', correction: 'Replaced wipers and air filter, inspected: passed' } : {}),
        hours: i === 0 ? '1.5' : '2.0', parts: i === 0 ? [...line('WB-22', '2'), ...line('AF-1137')] : line('D1210') })], []);
      await api(`/api/service/ros/${ro.id}/approve`, {});
      if (i === 0) {
        await api(`/api/service/ros/${ro.id}/complete`, {});
        await api(`/api/service/ros/${ro.id}/invoice`, {});
      }
      n++;
    }
  }
  return `${n} repair orders, ${mine.size} parts`;
}
