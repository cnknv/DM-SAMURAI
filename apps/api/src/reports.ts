// SPDX-License-Identifier: AGPL-3.0-or-later
// Reports: the home page figures and the Reports screen (sales, service, loans by date range).
// Money is summed in SQL and returned as strings. Repair-order moments are counted on the
// rooftop's own calendar day.
import { money, toCents } from '@dmsamurai/shared/money';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import type { DB } from '@dmsamurai/shared/db-types';
import { z } from 'zod';
import { has, requireRole } from './deals.js';
import { kysely } from './kysely.js';
import { VIEWERS as LOAN_VIEWERS } from './loans.js';
import { HttpError, inDealership } from './tenant.js';
import { badInput, calendarDate } from './validate.js';

export const REPORT_VIEWERS = ['owner', 'manager', 'office'];
const COST_VIEWERS = ['owner', 'manager', 'office', 'f_and_i'];
const SERVICE_VIEWERS = ['owner', 'manager', 'office', 'service_advisor'];

const Range = z.object({ from: calendarDate, to: calendarDate })
  .refine((r) => r.from <= r.to, { path: ['to'], message: 'must be on or after the start' });

async function rooftop(k: Kysely<DB>, id: string) {
  const { rows: [r] } = await sql<{ tz: string; today: string; sells_cars: boolean; has_service: boolean }>`
    SELECT timezone AS tz, (now() AT TIME ZONE timezone)::date::text AS today, sells_cars, has_service
      FROM platform.dealership WHERE id = ${id}`.execute(k);
  return r!;
}

// customer-pay repair orders invoiced in [from, to], on the rooftop's calendar
const invoicedIn = (tz: string, from: string, to: string) =>
  sql`ro.status IN ('invoiced', 'closed') AND (ro.invoiced_at AT TIME ZONE ${tz})::date BETWEEN ${from}::date AND ${to}::date`;

export function registerReportRoutes(app: FastifyInstance) {
  // Home page: this month so far against the same days last month, 12-month service and loan charts
  app.get('/api/reports/home', (req) =>
    inDealership(req, async (db, staff) => {
      const k = kysely(db);
      const r = await rooftop(k, staff.dealershipId);
      const { rows: [p] } = await sql<{ from: string; prev_from: string; prev_to: string; first_month: string }>`
        SELECT date_trunc('month', ${r.today}::date)::date::text AS from,
               (date_trunc('month', ${r.today}::date) - interval '1 month')::date::text AS prev_from,
               LEAST(${r.today}::date - interval '1 month', date_trunc('month', ${r.today}::date) - interval '1 day')::date::text AS prev_to,
               (date_trunc('month', ${r.today}::date) - interval '11 months')::date::text AS first_month`.execute(k);
      const periods = [[p!.from, r.today], [p!.prev_from, p!.prev_to]] as const;

      const sales = r.sells_cars ? await Promise.all(periods.map(([f, t]) => sql<{ n: number; gross: string }>`
        SELECT count(*)::int AS n, coalesce(sum(front_gross), 0)::text AS gross FROM sales.deal
         WHERE status = 'finalized' AND contract_date BETWEEN ${f}::date AND ${t}::date`.execute(k).then((x) => x.rows[0]!))) : null;

      const seesService = r.has_service && has(staff, SERVICE_VIEWERS);
      const serviceNow = seesService ? await Promise.all(periods.map(([f, t]) => sql<{ total: string }>`
        SELECT coalesce(sum(ro.grand_total - coalesce(ro.tax_total, 0)), 0)::text AS total FROM service.repair_order ro
         WHERE ro.ro_type = 'customer' AND ${invoicedIn(r.tz, f, t)}`.execute(k).then((x) => x.rows[0]!.total))) : null;
      const serviceMonths = seesService ? (await sql<{ month: string; labor: string; parts: string; other: string; hours: string }>`
        SELECT to_char(m, 'YYYY-MM') AS month,
               coalesce(sum(ro.labor_total) FILTER (WHERE ro.ro_type = 'customer'), 0)::text AS labor,
               coalesce(sum(ro.parts_total) FILTER (WHERE ro.ro_type = 'customer'), 0)::text AS parts,
               coalesce(sum(coalesce(ro.sublet_total, 0) + coalesce(ro.fees_total, 0)) FILTER (WHERE ro.ro_type = 'customer'), 0)::text AS other,
               coalesce((SELECT sum(jt.flagged_hours) FROM service.ro_job_technician jt JOIN service.ro_job j ON j.id = jt.ro_job_id
                          JOIN service.repair_order r2 ON r2.id = j.repair_order_id
                         WHERE r2.status IN ('invoiced', 'closed')
                           AND date_trunc('month', (r2.invoiced_at AT TIME ZONE ${r.tz})::date) = m), 0)::text AS hours
          FROM generate_series(${p!.first_month}::date, ${p!.from}::date, interval '1 month') AS m
          LEFT JOIN service.repair_order ro ON ro.status IN ('invoiced', 'closed')
                AND date_trunc('month', (ro.invoiced_at AT TIME ZONE ${r.tz})::date) = m
         GROUP BY m ORDER BY m`.execute(k)).rows : null;

      const seesLoans = r.sells_cars && has(staff, LOAN_VIEWERS);
      const collected = seesLoans ? await Promise.all(periods.map(([f, t]) => sql<{ total: string }>`
        SELECT coalesce(-sum(principal_delta + interest_delta + fees_delta), 0)::text AS total FROM bhph.loan_ledger
         WHERE txn_type IN ('payment', 'payment_reversal') AND effective_date BETWEEN ${f}::date AND ${t}::date`
        .execute(k).then((x) => x.rows[0]!.total))) : null;
      const buckets = seesLoans ? (await sql<{ key: string; n: number; balance: string }>`
        SELECT b.key, count(l.id)::int AS n, coalesce(sum(l.principal_balance), 0)::text AS balance
          FROM (VALUES ('current', 0, 0, 1), ('1_30', 1, 30, 2), ('31_60', 31, 60, 3), ('61_90', 61, 90, 4), ('90_plus', 91, 1000000, 5))
               AS b(key, lo, hi, ord)
          LEFT JOIN bhph.loan_account l ON l.status = 'active' AND l.days_past_due BETWEEN b.lo AND b.hi
         GROUP BY b.key, b.ord ORDER BY b.ord`.execute(k)).rows : null;
      const loanMonths = seesLoans ? (await sql<{ month: string; collected: string }>`
        SELECT to_char(m, 'YYYY-MM') AS month, coalesce(-sum(g.principal_delta + g.interest_delta + g.fees_delta), 0)::text AS collected
          FROM generate_series(${p!.first_month}::date, ${p!.from}::date, interval '1 month') AS m
          LEFT JOIN bhph.loan_ledger g ON g.txn_type IN ('payment', 'payment_reversal') AND date_trunc('month', g.effective_date) = m
         GROUP BY m ORDER BY m`.execute(k)).rows : null;

      const pair = <T>(x: readonly T[] | null) => (x ? { now: x[0]!, prev: x[1]! } : null);
      const pastDue = buckets?.filter((b) => b.key !== 'current');
      return {
        today: r.today, prevFrom: p!.prev_from, prevTo: p!.prev_to,
        kpis: {
          carsSold: pair(sales?.map((s) => s.n) ?? null),
          frontGross: has(staff, COST_VIEWERS) ? pair(sales?.map((s) => s.gross) ?? null) : null,
          serviceSales: pair(serviceNow),
          collected: pair(collected),
          pastDue: pastDue ? { count: pastDue.reduce((n, b) => n + b.n, 0),
            balance: toCents(pastDue.reduce((sum, b) => sum.plus(money(b.balance)), money('0'))) } : null,
        },
        service: serviceMonths,
        loans: buckets ? { buckets, months: loanMonths } : null,
      };
    }));

  app.get('/api/reports/sales', async (req, reply) => {
    const parsed = Range.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { from, to } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, REPORT_VIEWERS);
      const { rows } = await sql<{ id: string; date: string; deal_number: string; stock_number: string; vehicle: string; buyer: string;
        deal_type: string; salesperson: string | null; price: string; front: string; back: string }>`
        SELECT d.id, d.contract_date::text AS date, d.deal_number, iu.stock_number,
               concat_ws(' ', v.model_year, v.make, v.model) AS vehicle,
               coalesce(c.business_name, concat_ws(' ', c.first_name, c.last_name)) AS buyer, d.deal_type,
               nullif(concat_ws(' ', u.first_name, u.last_name), '') AS salesperson,
               d.selling_price::text AS price, coalesce(d.front_gross, 0)::text AS front, coalesce(d.back_gross, 0)::text AS back
          FROM sales.deal d
          JOIN sales.inventory_unit iu ON iu.id = d.inventory_unit_id
          JOIN master.vehicle v ON v.id = iu.vehicle_id
          JOIN master.customer c ON c.id = d.buyer_id
          LEFT JOIN platform.app_user u ON u.id = d.salesperson_id
         WHERE d.status = 'finalized' AND d.contract_date BETWEEN ${from}::date AND ${to}::date
         ORDER BY d.contract_date, d.deal_number`.execute(kysely(db));
      const { rows: [t] } = await sql<{ price: string; front: string; back: string }>`
        SELECT coalesce(sum(selling_price), 0)::text AS price, coalesce(sum(front_gross), 0)::text AS front,
               coalesce(sum(back_gross), 0)::text AS back
          FROM sales.deal WHERE status = 'finalized' AND contract_date BETWEEN ${from}::date AND ${to}::date`.execute(kysely(db));
      return {
        totals: { deals: rows.length, ...t! },
        deals: rows.map((r) => ({ id: r.id, date: r.date, dealNumber: r.deal_number, stockNumber: r.stock_number, vehicle: r.vehicle,
          buyer: r.buyer, dealType: r.deal_type, salesperson: r.salesperson, price: r.price, frontGross: r.front, backGross: r.back })),
      };
    });
  });

  app.get('/api/reports/service', async (req, reply) => {
    const parsed = Range.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { from, to } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, REPORT_VIEWERS);
      const k = kysely(db);
      const { tz } = await rooftop(k, staff.dealershipId);
      const { rows: types } = await sql<{ ro_type: string; ros: number; labor: string; parts: string; other: string; tax: string; total: string }>`
        SELECT ro.ro_type, count(*)::int AS ros, coalesce(sum(ro.labor_total), 0)::text AS labor, coalesce(sum(ro.parts_total), 0)::text AS parts,
               coalesce(sum(coalesce(ro.sublet_total, 0) + coalesce(ro.fees_total, 0)), 0)::text AS other,
               coalesce(sum(ro.tax_total), 0)::text AS tax, coalesce(sum(ro.grand_total), 0)::text AS total
          FROM service.repair_order ro WHERE ${invoicedIn(tz, from, to)}
         GROUP BY ro.ro_type ORDER BY ro.ro_type`.execute(k);
      const { rows: techs } = await sql<{ name: string; jobs: number; hours: string }>`
        SELECT concat_ws(' ', u.first_name, u.last_name) AS name, count(DISTINCT j.id)::int AS jobs, sum(jt.flagged_hours)::text AS hours
          FROM service.ro_job_technician jt
          JOIN service.ro_job j ON j.id = jt.ro_job_id
          JOIN service.repair_order ro ON ro.id = j.repair_order_id
          JOIN platform.app_user u ON u.id = jt.technician_id
         WHERE ${invoicedIn(tz, from, to)}
         GROUP BY u.id, u.first_name, u.last_name ORDER BY sum(jt.flagged_hours) DESC, 1`.execute(k);
      const { rows: payTypes } = await sql<{ pay_type: string; jobs: number; labor: string; hours: string }>`
        SELECT j.pay_type, count(*)::int AS jobs, coalesce(sum(j.labor_sale), 0)::text AS labor,
               coalesce(sum((SELECT sum(flagged_hours) FROM service.ro_job_technician jt WHERE jt.ro_job_id = j.id)), 0)::text AS hours
          FROM service.ro_job j JOIN service.repair_order ro ON ro.id = j.repair_order_id
         WHERE j.status = 'completed' AND ${invoicedIn(tz, from, to)}
         GROUP BY j.pay_type ORDER BY sum(j.labor_sale) DESC NULLS LAST`.execute(k);
      return {
        types: types.map((t) => ({ roType: t.ro_type, ros: t.ros, labor: t.labor, parts: t.parts, other: t.other, tax: t.tax, total: t.total })),
        technicians: techs,
        payTypes: payTypes.map((p) => ({ payType: p.pay_type, jobs: p.jobs, labor: p.labor, hours: p.hours })),
      };
    });
  });

  app.get('/api/reports/loans', async (req, reply) => {
    const parsed = Range.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { from, to } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, REPORT_VIEWERS);
      const k = kysely(db);
      const { rows: [portfolio] } = await sql<{ active: number; principal: string; interest: string; fees: string; over_30: number }>`
        SELECT count(*)::int AS active, coalesce(sum(principal_balance), 0)::text AS principal,
               coalesce(sum(interest_due), 0)::text AS interest, coalesce(sum(fees_due), 0)::text AS fees,
               count(*) FILTER (WHERE days_past_due > 30)::int AS over_30
          FROM bhph.loan_account WHERE status = 'active'`.execute(k);
      const { rows: buckets } = await sql<{ key: string; n: number; balance: string }>`
        SELECT b.key, count(l.id)::int AS n, coalesce(sum(l.principal_balance), 0)::text AS balance
          FROM (VALUES ('current', 0, 0, 1), ('1_30', 1, 30, 2), ('31_60', 31, 60, 3), ('61_90', 61, 90, 4), ('90_plus', 91, 1000000, 5))
               AS b(key, lo, hi, ord)
          LEFT JOIN bhph.loan_account l ON l.status = 'active' AND l.days_past_due BETWEEN b.lo AND b.hi
         GROUP BY b.key, b.ord ORDER BY b.ord`.execute(k);
      const { rows: [inRange] } = await sql<{ payments: number; principal: string; interest: string; fees: string;
        new_loans: number; new_principal: string; charged_off: number; charge_off_amount: string }>`
        SELECT (SELECT count(*)::int FROM bhph.loan_payment WHERE reversed_at IS NULL AND effective_date BETWEEN ${from}::date AND ${to}::date) AS payments,
               coalesce(-sum(principal_delta) FILTER (WHERE txn_type IN ('payment', 'payment_reversal')), 0)::text AS principal,
               coalesce(-sum(interest_delta) FILTER (WHERE txn_type IN ('payment', 'payment_reversal')), 0)::text AS interest,
               coalesce(-sum(fees_delta) FILTER (WHERE txn_type IN ('payment', 'payment_reversal')), 0)::text AS fees,
               (SELECT count(*)::int FROM bhph.loan_account WHERE contract_date BETWEEN ${from}::date AND ${to}::date) AS new_loans,
               (SELECT coalesce(sum(principal), 0)::text FROM bhph.loan_account WHERE contract_date BETWEEN ${from}::date AND ${to}::date) AS new_principal,
               count(DISTINCT loan_account_id) FILTER (WHERE txn_type = 'charge_off')::int AS charged_off,
               coalesce(-sum(principal_delta + interest_delta + fees_delta) FILTER (WHERE txn_type = 'charge_off'), 0)::text AS charge_off_amount
          FROM bhph.loan_ledger WHERE effective_date BETWEEN ${from}::date AND ${to}::date`.execute(k);
      if (!portfolio || !inRange) throw new HttpError(500, 'report_failed');
      return {
        portfolio: { active: portfolio.active, principal: portfolio.principal, interest: portfolio.interest, fees: portfolio.fees, over30: portfolio.over_30 },
        buckets,
        collected: { payments: inRange.payments, principal: inRange.principal, interest: inRange.interest, fees: inRange.fees },
        newLoans: { count: inRange.new_loans, principal: inRange.new_principal },
        chargeOffs: { count: inRange.charged_off, amount: inRange.charge_off_amount },
      };
    });
  });
}
