// SPDX-License-Identifier: AGPL-3.0-or-later
// Demo buy-here-pay-here loans, more sold cars, a few open deals, the service department (demo-service.ts) and titles & temp tags (demo-titles.ts), for trying the app. Never run it on a real dealer's data.
//   docker compose exec -w /app/api app node dist/demo-loans.js [dealership-id]
// Also part of "Start with demo data" in the first-run wizard (setup.ts) and ./db/seed/load-demo.sh.
// Everything goes through the app's own API as a short-lived "Demo Data" owner, so the deals, loans, payments and books
// are exactly what the desk makes. Payments are back-dated to their due dates; collection calls are logged today.
// Safe to run again: a buyer who is already at the rooftop is skipped. Names are made up; phones use the 555-01xx range reserved for fiction.
import { createHash, randomBytes, randomInt } from 'node:crypto';
import { addDays } from '@dmsamurai/shared/dates';
import { monthlyPayment } from '@dmsamurai/shared/deal';
import { money, toCents } from '@dmsamurai/shared/money';
import { pathToFileURL } from 'node:url';
import pg from 'pg';
import { pool } from './db.js';
import { drawDemoPictures } from './demo.js';
import { loadDemoService } from './demo-service.js';
import { loadDemoTitles } from './demo-titles.js';

const fail = (msg: string): never => {
  throw new Error(`demo loans: ${msg}`);
};
const API = `http://localhost:${process.env.PORT ?? '3000'}`;

type Freq = 'weekly' | 'biweekly' | 'monthly';
const STEP: Record<Freq, number> = { weekly: 7, biweekly: 14, monthly: 30 };
interface Car { year: number; make: string; model: string; trim: string; body: string; color: string; miles: number; cost: number; price: number; wmi: string }
interface Buyer { first: string; last: string; phone: string; email?: string }
// unpaid: how many of the installments already due are left unpaid (0 = current); payoff: paid off today
interface Loan { car: Car; buyer: Buyer; ago: number; freq: Freq; payments: number; apr: string; down: number; unpaid: number; payoff?: boolean; calls?: 'promise' | 'no_answer' }

const car = (year: number, make: string, model: string, trim: string, body: string, color: string, miles: number, cost: number, price: number, wmi: string): Car =>
  ({ year, make, model, trim, body, color, miles, cost, price, wmi });
const LOANS: Loan[] = [
  { car: car(2014, 'Chevrolet', 'Malibu', 'LT', 'Sedan', 'Silver', 128400, 4200, 8995, '1G11C5SL'), buyer: { first: 'Marcus', last: 'Bell', phone: '512 555 0140' },
    ago: 126, freq: 'weekly', payments: 104, apr: '24.9', down: 1200, unpaid: 0 },
  { car: car(2015, 'Nissan', 'Altima', '2.5 S', 'Sedan', 'White', 117900, 4600, 9495, '1N4AL3AP'), buyer: { first: 'Yolanda', last: 'Reyes', phone: '512 555 0141', email: 'yreyes@example.com' },
    ago: 98, freq: 'biweekly', payments: 52, apr: '22.5', down: 1500, unpaid: 0 },
  { car: car(2016, 'Ford', 'Escape', 'SE', 'SUV', 'Blue', 109300, 5900, 11995, '1FMCU0GX'), buyer: { first: 'Derrick', last: 'Owens', phone: '512 555 0142' },
    ago: 160, freq: 'monthly', payments: 36, apr: '19.9', down: 2000, unpaid: 0 },
  { car: car(2013, 'Toyota', 'Camry', 'LE', 'Sedan', 'Gray', 141200, 4800, 9295, '4T1BF1FK'), buyer: { first: 'Shanice', last: 'Grant', phone: '512 555 0143', email: 'shanice.g@example.net' },
    ago: 112, freq: 'weekly', payments: 78, apr: '24.9', down: 1000, unpaid: 3, calls: 'promise' },
  { car: car(2012, 'Dodge', 'Grand Caravan', 'SXT', 'Van', 'Red', 152600, 3900, 7995, '2C4RDGCG'), buyer: { first: 'Hector', last: 'Morales', phone: '512 555 0144' },
    ago: 140, freq: 'biweekly', payments: 60, apr: '23.5', down: 900, unpaid: 5, calls: 'no_answer' },
  { car: car(2015, 'Honda', 'Civic', 'LX', 'Sedan', 'Black', 98700, 6200, 11495, '19XFB2F5'), buyer: { first: 'Brianna', last: 'Fox', phone: '512 555 0145', email: 'bfox@example.com' },
    ago: 210, freq: 'monthly', payments: 24, apr: '18.0', down: 2500, unpaid: 0, payoff: true },
  { car: car(2014, 'Hyundai', 'Elantra', 'GLS', 'Sedan', 'White', 121000, 3700, 7995, '5NPDH4AE'), buyer: { first: 'Andre', last: 'Collins', phone: '512 555 0146' },
    ago: 4, freq: 'weekly', payments: 78, apr: '24.9', down: 800, unpaid: 0 },
];
// sold for cash or through an outside lender, and two open deals (a BHPH quote and a cash quote)
const SALES: { car: Car; buyer: Buyer; ago: number; type: 'cash' | 'outside_finance' | 'bhph'; down?: number; open?: boolean }[] = [
  { car: car(2017, 'Toyota', 'RAV4', 'XLE', 'SUV', 'Silver', 88400, 13900, 18495, '2T3WFREV'), buyer: { first: 'Grace', last: 'Liu', phone: '512 555 0147', email: 'grace.liu@example.com' }, ago: 35, type: 'cash' },
  { car: car(2016, 'Chevrolet', 'Silverado 1500', 'LT', 'Crew Cab', 'Black', 112300, 17800, 23995, '3GCUKREC'), buyer: { first: 'Wade', last: 'Turner', phone: '512 555 0148' }, ago: 18, type: 'outside_finance', down: 4000 },
  { car: car(2018, 'Hyundai', 'Sonata', 'SE', 'Sedan', 'Blue', 64200, 9800, 14495, '5NPE24AF'), buyer: { first: 'Nadia', last: 'Haddad', phone: '512 555 0149', email: 'nadia.h@example.org' }, ago: 6, type: 'cash' },
  { car: car(2013, 'Ford', 'Fusion', 'SE', 'Sedan', 'Gray', 133800, 3600, 7495, '3FA6P0HR'), buyer: { first: 'Curtis', last: 'Hale', phone: '512 555 0150' }, ago: 1, type: 'bhph', down: 700, open: true },
  { car: car(2019, 'Kia', 'Forte', 'LXS', 'Sedan', 'White', 52100, 9100, 13995, '3KPF24AD'), buyer: { first: 'Monica', last: 'Price', phone: '512 555 0151', email: 'mprice@example.com' }, ago: 0, type: 'cash', open: true },
];

const VIN_CHARS = 'ABCDEFGHJKLMNPRSTUVWXYZ0123456789';
const vin = (c: Car) => (c.wmi + 'XYZ' + Array.from({ length: 6 }, () => VIN_CHARS[randomInt(VIN_CHARS.length)]).join('')).slice(0, 17);

/** Loads the demo loans and deals into a rooftop (the first one if none is named). Needs the API running on this machine.
 *  Run it after the SQL demo seeds: they use fixed customer and deal numbers. */
export async function loadDemoLoans(dealershipIdArg?: string): Promise<string> {
  const DB_URL = process.env.MIGRATION_DATABASE_URL ?? fail('MIGRATION_DATABASE_URL is not set');
  const ORIGIN = (process.env.PUBLIC_URL ?? fail('PUBLIC_URL is not set')).replace(/\/$/, '');
  const DEMO_EMAIL = `demo-data-${randomBytes(4).toString('hex')}@example.com`;
  const db = new pg.Client({ connectionString: DB_URL });
  await db.connect();
  const one = async <T>(text: string, values: unknown[] = []) => (await db.query<T & pg.QueryResultRow>(text, values)).rows[0];

  const dealershipId = dealershipIdArg
    ?? (await one<{ id: string }>('SELECT id FROM platform.dealership ORDER BY created_at LIMIT 1'))?.id
    ?? fail('no dealership yet: finish the /setup wizard first');
  const shop = await one<{ org: string; name: string; tz: string; state: string; doc_fee: string; tax: string }>(
    `SELECT organization_id AS org, name, timezone AS tz, state, coalesce(default_doc_fee, 0)::text AS doc_fee, coalesce(sales_tax_rate, 0)::text AS tax
       FROM platform.dealership WHERE id = $1`, [dealershipId]) ?? fail(`no dealership ${dealershipId}`);
  const owner = await one<{ id: string }>(
    `SELECT u.id FROM platform.app_user u JOIN platform.user_role ur ON ur.user_id = u.id AND ur.dealership_id = $1
       JOIN platform.role r ON r.id = ur.role_id AND r.code = 'owner' WHERE u.is_active ORDER BY u.created_at LIMIT 1`, [dealershipId])
    ?? fail('no owner at that rooftop');
  const today = (await one<{ d: string }>('SELECT (now() AT TIME ZONE $1)::date::text AS d', [shop.tz]))!.d;
  const day = (ago: number) => addDays(today, -ago);
  // the terms must pass the rooftop's own state rule
  const rule = await one<{ max_apr: string | null; fee_max: string | null; grace: number | null }>(
    'SELECT max_apr::text, late_fee_max_amount::text AS fee_max, late_fee_grace_days AS grace FROM bhph.state_rule WHERE state = $1', [shop.state]);
  const apr = (a: string) => (rule?.max_apr && money(a).gt(money(rule.max_apr)) ? rule.max_apr : a);
  const lateFee = rule?.fee_max && money(rule.fee_max).lt(15) ? rule.fee_max : '15';
  const grace = Math.max(10, rule?.grace ?? 0);

  // a short-lived owner login for the API calls
  const demo = (await one<{ id: string }>(
    `INSERT INTO platform.app_user (organization_id, email, first_name, last_name) VALUES ($1, $2, 'Demo', 'Data') RETURNING id`, [shop.org, DEMO_EMAIL]))!;
  await db.query(`INSERT INTO platform.user_role SELECT $1, $2, id FROM platform.role WHERE code = 'owner'`, [demo.id, dealershipId]);
  const token = randomBytes(32).toString('base64url');
  const password = randomBytes(24).toString('base64url');
  await db.query(`INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES ($1, 'invite', $2, now() + interval '10 minutes')`,
    [demo.id, createHash('sha256').update(token).digest()]);

  const jar = new Map<string, string>();
  async function api<T = { id: string }>(path: string, body?: unknown): Promise<T> {
    const res = await fetch(API + path, {
      method: body === undefined ? 'GET' : 'POST',
      headers: { 'content-type': 'application/json', origin: ORIGIN, cookie: [...jar].map(([k, v]) => `${k}=${v}`).join('; '), 'x-dealership-id': dealershipId },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    for (const c of res.headers.getSetCookie()) {
      const [pair] = c.split(';');
      const eq = pair!.indexOf('=');
      jar.set(pair!.slice(0, eq), pair!.slice(eq + 1));
    }
    const text = await res.text();
    if (!res.ok) throw new Error(`${path} → ${res.status} ${text}`);
    return (text ? JSON.parse(text) : {}) as T;
  }

  let loans = 0, sold = 0, open = 0, service = '', titles = '';
  try {
    await api('/api/password-link/use', { token, password });
    await api('/api/auth/sign-in/email', { email: DEMO_EMAIL, password });
    // owners need two-factor to take payments; this login is gone when the script ends
    await db.query(`UPDATE auth."user" SET "twoFactorEnabled" = true WHERE email = $1`, [DEMO_EMAIL]);

    let lenderId = (await one<{ id: string }>(
      `SELECT id FROM sales.lender WHERE organization_id = $1 AND lender_type <> 'floorplan' ORDER BY name LIMIT 1`, [shop.org]))?.id;
    lenderId ??= (await api('/api/lenders', { name: 'Capital Area Credit Union', lenderType: 'credit_union' })).id;

    async function sell(c: Car, b: Buyer, ago: number, type: 'cash' | 'outside_finance' | 'bhph', down: number, terms: Record<string, unknown> | null, finalize: boolean) {
      const unit = await api('/api/inventory', {
        vin: vin(c), modelYear: c.year, make: c.make, model: c.model, trim: c.trim, bodyStyle: c.body, exteriorColor: c.color, fuelType: 'gas',
        odometer: c.miles, source: 'auction', purchaseDate: day(ago + 20), purchasePrice: String(c.cost), buyerFee: '350', paidStatus: 'paid',
        status: 'available', listPrice: String(c.price),
      });
      const deal = await api('/api/deals', {
        inventoryUnitId: unit.id, dealType: type, source: 'walk_in',
        newBuyer: { firstName: b.first, lastName: b.last, phone: b.phone, email: b.email ?? '' },
      });
      // cash collects the whole total and an outside lender quotes a payment: send the desk once to learn the totals, then again
      const desk = (downPayment: string, terms: Record<string, unknown> | null) => ({
        dealType: type, sellingPrice: String(c.price), taxRatePercent: shop.tax, fees: [{ code: 'doc_fee', amount: shop.doc_fee }],
        downPayment, paymentMethod: 'cash', contractDate: day(ago), odometerOut: c.miles + 30,
        ...(type === 'bhph' ? { bhph: terms } : type === 'outside_finance' ? { financing: terms } : {}),
      });
      await api(`/api/deals/${deal.id}`, desk(String(down), terms));
      if (type !== 'bhph') {
        const { totals: t } = await api<{ totals: { balanceDue: string; downPayment: string } }>(`/api/deals/${deal.id}`);
        if (type === 'cash') await api(`/api/deals/${deal.id}`, desk(toCents(money(t.balanceDue).plus(money(t.downPayment))), null));
        else await api(`/api/deals/${deal.id}`, desk(String(down), { ...terms, payment: monthlyPayment(t.balanceDue, String(terms!.apr), Number(terms!.termMonths)) }));
      }
      if (finalize) await api(`/api/deals/${deal.id}/finalize`, {});
      return deal.id;
    }

    const have = async (b: Buyer) => !!(await one(
      'SELECT 1 FROM master.customer WHERE dealership_id = $1 AND first_name = $2 AND last_name = $3', [dealershipId, b.first, b.last]));
    for (const l of LOANS) {
      if (await have(l.buyer)) continue;
      const first = addDays(day(l.ago), STEP[l.freq]);
      const dealId = await sell(l.car, l.buyer, l.ago, 'bhph', l.down,
        { apr: apr(l.apr), payments: l.payments, frequency: l.freq, firstDueDate: first, lateFeeAmount: lateFee, lateFeeGraceDays: grace }, true);
      const loan = (await one<{ id: string }>('SELECT id FROM bhph.loan_account WHERE deal_id = $1', [dealId]))!;
      const due = (await db.query<{ due_date: string; amount_due: string }>(
        `SELECT due_date::text, amount_due::text FROM bhph.payment_schedule WHERE loan_account_id = $1 AND due_date <= $2 ORDER BY installment_no`,
        [loan.id, today])).rows;
      const methods = ['cash', 'debit_card', 'money_order', 'cash'];
      for (const [i, s] of due.slice(0, due.length - l.unpaid).entries()) {
        await api(`/api/loans/${loan.id}/payments`, { amount: s.amount_due, method: methods[i % methods.length], effectiveDate: s.due_date });
      }
      if (l.payoff) {
        const { payoff } = await api<{ payoff: { total: string } }>(`/api/loans/${loan.id}`);
        await api(`/api/loans/${loan.id}/payments`, { amount: payoff.total, method: 'check', reference: '2210' });
      }
      if (l.calls === 'promise') {
        await api(`/api/loans/${loan.id}/activities`, { activityType: 'call_out', contacted: 'none', outcome: 'no_answer' });
        await api(`/api/loans/${loan.id}/activities`, {
          activityType: 'call_out', contacted: 'borrower', outcome: 'promise', note: 'Paid late after a hospital stay. Catching up on payday.',
          promise: { amount: due.at(-1)!.amount_due, date: addDays(today, 3) },
        });
      } else if (l.calls === 'no_answer') {
        await api(`/api/loans/${loan.id}/activities`, { activityType: 'call_out', contacted: 'none', outcome: 'left_message', note: 'Voicemail full.' });
        await api(`/api/loans/${loan.id}/activities`, { activityType: 'sms', contacted: 'borrower', outcome: 'no_answer', note: 'Texted the payment amount and due date.' });
        await api(`/api/loans/${loan.id}/activities`, { activityType: 'call_out', contacted: 'reference', outcome: 'other', note: 'Sister says he changed jobs. Gave her our number.' });
      }
      loans++;
    }

    for (const s of SALES) {
      if (await have(s.buyer)) continue;
      const terms = s.type === 'outside_finance'
        ? { lenderId, apr: '7.49', termMonths: 60, firstPaymentDate: addDays(day(s.ago), 45), approvalNumber: `APP-${randomInt(10000, 99999)}` }
        : s.type === 'bhph'
          ? { apr: apr('24.9'), payments: 78, frequency: 'weekly', firstDueDate: addDays(day(s.ago), 7), lateFeeAmount: lateFee, lateFeeGraceDays: grace }
          : null;
      await sell(s.car, s.buyer, s.ago, s.type, s.down ?? 0, terms, !s.open);
      if (s.open) open++; else sold++;
    }
    service = await loadDemoService(api, { db, dealershipId, org: shop.org, today });
    titles = await loadDemoTitles(api, { db, dealershipId, today });
  } finally {
    // the demo login goes away; its deals are credited to the owner
    await db.query('UPDATE sales.deal SET salesperson_id = $1 WHERE salesperson_id = $2', [owner.id, demo.id]).catch(() => {});
    await db.query('UPDATE sales.lead SET assigned_user_id = $1 WHERE assigned_user_id = $2', [owner.id, demo.id]).catch(() => {});
    await db.query('DELETE FROM platform.user_role WHERE user_id = $1', [demo.id]);
    const auth = await one<{ s: string | null }>('SELECT auth_subject AS s FROM platform.app_user WHERE id = $1', [demo.id]);
    await db.query('UPDATE platform.app_user SET is_active = false, auth_subject = NULL WHERE id = $1', [demo.id]);
    if (auth?.s) await db.query('DELETE FROM auth."user" WHERE id = $1', [auth.s]);
    await db.end();
  }
  await drawDemoPictures(dealershipId);
  return `${shop.name}: ${loans} loans, ${sold} more sold cars, ${open} open deals; service: ${service}; titles: ${titles}`;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    console.log(await loadDemoLoans(process.argv[2]));
    console.log('Late fees and days past due catch up at the next hourly loan run (the worker).');
  } catch (err) {
    console.error(err instanceof Error ? err.message : err);
    process.exitCode = 1;
  } finally {
    await pool.end();
  }
}
