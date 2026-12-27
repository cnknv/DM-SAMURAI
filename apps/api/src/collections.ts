// SPDX-License-Identifier: AGPL-3.0-or-later
// Collections tools on a BHPH loan (the queue, calls and promises are in loans.ts):
//  * a collector per loan, for "My accounts" and the work list
//  * deferral: skip N payments; every unpaid installment moves N periods later, so the maturity date moves too
//  * repossession: order (after the state's right-to-cure notice) → recovered (the loan is "repossessed": no more late
//    fees; paying in full redeems it) → notice of sale sent → back in stock after the state's notice period, at the
//    car's value, which is credited to the loan (fees, interest, then principal). Or reinstated: the loan is active again.
//  * charge-off: what's left is written off as a credit loss; the loan is closed.
// Each money change is one ledger row plus a balanced entry in the same transaction (rules 5 and 6). State limits come
// from bhph.state_rule (rule 8).
import { daysBetween } from '@dmsamurai/shared/dates';
import type { DB } from '@dmsamurai/shared/db-types';
import { dueDate, splitPayment, type Frequency } from '@dmsamurai/shared/loan';
import { money, toCents } from '@dmsamurai/shared/money';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import { z } from 'zod';
import { has, outbox, requireRole, today } from './deals.js';
import { kysely } from './kysely.js';
import { accrueInterest, nextDue, TAKERS, VIEWERS } from './loans.js';
import { HttpError, inDealership, type Staff } from './tenant.js';
import { amount, badInput, calendarDate } from './validate.js';

const MANAGERS = ['owner', 'manager']; // deferrals, repossessions, charge-offs
const UUID = z.guid();
const note = z.string().trim().max(1000).optional();
const OPEN_REPO = ['ordered', 'recovered'];

const DeferralInput = z.object({ installments: z.number().int().min(1).max(6), fee: amount('9999.99').optional(), note });
const RepoInput = z.discriminatedUnion('step', [
  z.object({ step: z.literal('order'), voluntary: z.boolean().default(false), vendorId: UUID.nullable().optional(), rightToCureSentAt: calendarDate.optional(), note }),
  z.object({ step: z.literal('cancel'), note }),
  z.object({ step: z.literal('recovered'), recoveredAt: calendarDate, location: z.string().trim().max(200).optional(), personalProperty: z.string().trim().max(2000).optional() }),
  z.object({ step: z.literal('notice'), sentAt: calendarDate }),
  z.object({ step: z.literal('reinstate'), note }),
  z.object({ step: z.literal('stock'), value: amount('9999999.99'), listPrice: amount('9999999.99').optional() }),
]);

const lockLoan = async (k: Kysely<DB>, id: string) => {
  if (!UUID.safeParse(id).success) throw new HttpError(404, 'not_found');
  const loan = await k.selectFrom('bhph.loan_account').selectAll().where('id', '=', id).forUpdate().executeTakeFirst();
  if (!loan) throw new HttpError(404, 'not_found');
  return loan;
};
const stateRule = (k: Kysely<DB>, dealershipId: string) => k.selectFrom('platform.dealership as d').leftJoin('bhph.state_rule as r', 'r.state', 'd.state')
  .select(['d.state', 'r.right_to_cure_days', 'r.post_repo_notice_days', 'r.deferral_fee_max_amount']).where('d.id', '=', dealershipId).executeTakeFirstOrThrow();
const openRepo = (k: Kysely<DB>, loanId: string) => k.selectFrom('bhph.repossession').selectAll()
  .where('loan_account_id', '=', loanId).where('status', 'in', OPEN_REPO).orderBy('created_at', 'desc').executeTakeFirst();
const bad = (path: string, message: string) => new HttpError(400, 'invalid_input', [{ path, message }]);

async function entry(k: Kysely<DB>, e: { dealershipId: string; journal: string; date: string; loanId: string; description: string;
  lines: { code: string; control: string; debit?: string; credit?: string }[] }) {
  const { id } = await k.insertInto('platform.accounting_entry').values({
    dealership_id: e.dealershipId, journal_code: e.journal, accounting_date: e.date, source_type: 'loan_account', source_id: e.loanId, description: e.description,
  }).returning('id').executeTakeFirstOrThrow();
  const lines = e.lines.map((l) => ({ entry_id: id, posting_code: l.code, control_number: l.control, debit: l.debit ?? '0', credit: l.credit ?? '0' }))
    .filter((l) => !money(l.debit).isZero() || !money(l.credit).isZero());
  await k.insertInto('platform.accounting_line').values(lines).execute();
}

/** what the loan page needs for these tools */
export async function collectionsInfo(k: Kysely<DB>, loanId: string, staff: Staff) {
  const [repo, deferrals, collectors, rule, loan] = await Promise.all([
    k.selectFrom('bhph.repossession as r').leftJoin('master.vendor as v', 'v.id', 'r.assigned_to_vendor_id')
      .leftJoin('sales.inventory_unit as iu', 'iu.id', 'r.resale_inventory_unit_id')
      .select(['r.id', 'r.status', 'r.ordered_at', 'r.voluntary_surrender', 'r.right_to_cure_sent_at', 'r.recovered_at', 'r.recovery_location',
        'r.personal_property_inventory', 'r.redemption_notice_sent_at', 'r.redeemed_at', 'r.reinstated_at', 'r.note', 'v.name as vendor',
        'r.resale_inventory_unit_id', 'iu.stock_number as resale_stock_number'])
      .where('r.loan_account_id', '=', loanId).where('r.status', '<>', 'cancelled').orderBy('r.created_at', 'desc').executeTakeFirst(),
    k.selectFrom('bhph.payment_deferral as p').leftJoin('platform.app_user as u', 'u.id', 'p.approved_by')
      .select(['p.id', 'p.installments_deferred', 'p.fee', 'p.new_maturity_date', 'p.created_at', sql<string | null>`nullif(concat_ws(' ', u.first_name, u.last_name), '')`.as('approved_by')])
      .where('p.loan_account_id', '=', loanId).orderBy('p.created_at', 'desc').execute(),
    k.selectFrom('platform.app_user as u').innerJoin('platform.user_role as ur', 'ur.user_id', 'u.id').innerJoin('platform.role as r', 'r.id', 'ur.role_id')
      .select(['u.id', sql<string>`concat_ws(' ', u.first_name, u.last_name)`.as('name')]).distinct()
      .where('ur.dealership_id', '=', staff.dealershipId).where('r.code', 'in', VIEWERS).where('u.is_active', '=', true)
      .orderBy('name').execute(),
    stateRule(k, staff.dealershipId),
    k.selectFrom('bhph.loan_account as l').leftJoin('platform.app_user as u', 'u.id', 'l.collector_id')
      .select(['l.collector_id', sql<string | null>`nullif(concat_ws(' ', u.first_name, u.last_name), '')`.as('collector')])
      .where('l.id', '=', loanId).executeTakeFirstOrThrow(),
  ]);
  return {
    collector: { id: loan.collector_id, name: loan.collector }, collectors, repo: repo ?? null, deferrals,
    stateRules: { state: rule.state, rightToCureDays: rule.right_to_cure_days, postRepoNoticeDays: rule.post_repo_notice_days, deferralFeeMax: rule.deferral_fee_max_amount },
    canManage: has(staff, MANAGERS),
  };
}

export function registerCollectionRoutes(app: FastifyInstance) {
  // who works the loan (anyone who can see loans here), or no one
  app.post<{ Params: { id: string } }>('/api/loans/:id/collector', async (req, reply) => {
    const parsed = z.object({ userId: UUID.nullable() }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, TAKERS);
      const k = kysely(db);
      const loan = await lockLoan(k, req.params.id);
      const { userId } = parsed.data;
      if (userId) {
        const ok = await k.selectFrom('platform.user_role as ur').innerJoin('platform.role as r', 'r.id', 'ur.role_id').select('ur.user_id')
          .where('ur.user_id', '=', userId).where('ur.dealership_id', '=', staff.dealershipId).where('r.code', 'in', VIEWERS).executeTakeFirst();
        if (!ok) throw bad('userId', "can't work loans here");
      }
      await k.updateTable('bhph.loan_account').set({ collector_id: userId, updated_at: sql`now()` }).where('id', '=', loan.id).execute();
      return { ok: true };
    });
  });

  // Skip N payments: every unpaid installment moves N periods later (from the contract's own dates, so a second
  // deferral adds to the first), the maturity date follows, and an optional fee (capped by the state) is owed.
  app.post<{ Params: { id: string } }>('/api/loans/:id/deferral', async (req, reply) => {
    const parsed = DeferralInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    const fee = v.fee && money(v.fee).gt(0) ? toCents(money(v.fee)) : '0.00';
    return inDealership(req, async (db, staff) => {
      requireRole(staff, MANAGERS);
      const k = kysely(db);
      const loan = await lockLoan(k, req.params.id);
      if (loan.status !== 'active') throw new HttpError(409, 'loan_not_active');
      const rule = await stateRule(k, staff.dealershipId);
      if (rule.deferral_fee_max_amount && money(fee).gt(money(rule.deferral_fee_max_amount))) {
        throw bad('fee', `can't be more than ${rule.deferral_fee_max_amount} in ${rule.state}`);
      }
      const unpaid = await k.selectFrom('bhph.payment_schedule').select(['installment_no', 'amount_paid'])
        .where('loan_account_id', '=', loan.id).where('status', 'in', ['scheduled', 'partial', 'late']).orderBy('installment_no').execute();
      if (!unpaid.length) throw new HttpError(409, 'nothing_to_defer');
      const before = await k.selectFrom('bhph.payment_deferral').select((e) => e.fn.coalesce(e.fn.sum<number>('installments_deferred'), sql<number>`0`).as('n'))
        .where('loan_account_id', '=', loan.id).executeTakeFirstOrThrow();
      const shift = Number(before.n) + v.installments;
      const todayDate = await today(k, staff.dealershipId);
      for (const s of unpaid) {
        const due = dueDate(loan.first_due_date, loan.payment_frequency as Frequency, s.installment_no - 1 + shift);
        const status = due < todayDate ? 'late' : money(s.amount_paid).gt(0) ? 'partial' : 'scheduled';
        await k.updateTable('bhph.payment_schedule').set({ due_date: due, status })
          .where('loan_account_id', '=', loan.id).where('installment_no', '=', s.installment_no).execute();
      }
      const last = await k.selectFrom('bhph.payment_schedule').select((e) => e.fn.max('due_date').as('d')).where('loan_account_id', '=', loan.id).executeTakeFirstOrThrow();
      const maturity = last.d as string;
      await k.updateTable('bhph.loan_account').set({ maturity_date: maturity, ...await nextDue(k, loan.id, todayDate), updated_at: sql`now()` })
        .where('id', '=', loan.id).execute();
      // the deferral on the ledger (the history shows it even with no fee), and its fee in the books
      const fees = toCents(money(loan.fees_due).plus(money(fee)));
      await k.insertInto('bhph.loan_ledger').values({
        loan_account_id: loan.id, txn_type: 'deferment', effective_date: todayDate, fees_delta: fee,
        principal_balance_after: loan.principal_balance, interest_due_after: loan.interest_due, fees_due_after: fees,
        memo: `${v.installments} payment${v.installments > 1 ? 's' : ''} deferred; last payment now ${maturity}${v.note ? `. ${v.note}` : ''}`, created_by: staff.appUserId,
      }).execute();
      if (money(fee).gt(0)) {
        await entry(k, { dealershipId: staff.dealershipId, journal: 'BHPH', date: todayDate, loanId: loan.id, description: `Deferral fee, loan ${loan.account_number}`,
          lines: [{ code: 'BHPH_FEES_RECV', control: loan.account_number, debit: fee }, { code: 'BHPH_FEE_INCOME', control: loan.account_number, credit: fee }] });
      }
      await k.insertInto('bhph.payment_deferral').values({
        loan_account_id: loan.id, installments_deferred: v.installments, fee, new_maturity_date: maturity, approved_by: staff.appUserId,
      }).execute();
      await outbox(k, staff.dealershipId, 'loan.deferred', 'loan_account', loan.id, { accountNumber: loan.account_number, installments: v.installments, fee, maturityDate: maturity });
      return { ok: true, maturityDate: maturity };
    });
  });

  app.post<{ Params: { id: string } }>('/api/loans/:id/repo', async (req, reply) => {
    const parsed = RepoInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, MANAGERS);
      const k = kysely(db);
      const loan = await lockLoan(k, req.params.id);
      const todayDate = await today(k, staff.dealershipId);
      const rule = await stateRule(k, staff.dealershipId);
      const repo = await openRepo(k, loan.id);
      const acct = loan.account_number;
      const event = (type: string, payload: object = {}) => outbox(k, staff.dealershipId, `loan.repo_${type}`, 'loan_account', loan.id, { accountNumber: acct, ...payload });

      if (v.step === 'order') {
        if (loan.status !== 'active') throw new HttpError(409, 'loan_not_active');
        if (repo) throw new HttpError(409, 'repo_open');
        // the borrower must have had the state's notice of default / right to cure first, unless they hand the car over
        if (!v.voluntary && rule.right_to_cure_days) {
          if (!v.rightToCureSentAt) throw bad('rightToCureSentAt', `${rule.state} requires a right-to-cure notice ${rule.right_to_cure_days} days before`);
          if (v.rightToCureSentAt > todayDate) throw bad('rightToCureSentAt', "can't be in the future");
          const waited = daysBetween(v.rightToCureSentAt, todayDate);
          if (waited < rule.right_to_cure_days) {
            return reply.code(409).send({ error: 'cure_period', days: rule.right_to_cure_days, waited });
          }
        }
        if (v.vendorId && !(await k.selectFrom('master.vendor').select('id').where('id', '=', v.vendorId).executeTakeFirst())) throw bad('vendorId', 'not a vendor here');
        await k.insertInto('bhph.repossession').values({
          loan_account_id: loan.id, ordered_at: todayDate, voluntary_surrender: v.voluntary, assigned_to_vendor_id: v.vendorId ?? null,
          right_to_cure_sent_at: v.rightToCureSentAt ?? null, note: v.note || null, created_by: staff.appUserId,
        }).execute();
        await event('ordered', { voluntary: v.voluntary });
        return { ok: true };
      }
      if (!repo) throw new HttpError(409, 'no_repo');

      if (v.step === 'cancel') {
        if (repo.status !== 'ordered') throw new HttpError(409, 'repo_recovered');
        await k.updateTable('bhph.repossession').set({ status: 'cancelled', note: v.note || repo.note }).where('id', '=', repo.id).execute();
        await event('cancelled');
        return { ok: true };
      }
      if (v.step === 'recovered') {
        if (repo.status !== 'ordered') throw new HttpError(409, 'repo_recovered');
        if (v.recoveredAt > todayDate || v.recoveredAt < repo.ordered_at) throw bad('recoveredAt', 'between the order and today');
        await k.updateTable('bhph.repossession').set({
          status: 'recovered', recovered_at: v.recoveredAt, recovery_location: v.location || null, personal_property_inventory: v.personalProperty || null,
        }).where('id', '=', repo.id).execute();
        // no more late fees or past-due notices (the daily run looks at active loans only); paying in full redeems it
        await k.updateTable('bhph.loan_account').set({ status: 'repossessed', updated_at: sql`now()` }).where('id', '=', loan.id).execute();
        await event('recovered', { recoveredAt: v.recoveredAt });
        return { ok: true };
      }
      if (repo.status !== 'recovered') throw new HttpError(409, 'repo_not_recovered');

      if (v.step === 'notice') {
        if (v.sentAt > todayDate || v.sentAt < repo.recovered_at!) throw bad('sentAt', 'between the recovery and today');
        await k.updateTable('bhph.repossession').set({ redemption_notice_sent_at: v.sentAt }).where('id', '=', repo.id).execute();
        return { ok: true };
      }
      if (v.step === 'reinstate') {
        await k.updateTable('bhph.repossession').set({ status: 'reinstated', reinstated_at: todayDate, note: v.note || repo.note }).where('id', '=', repo.id).execute();
        await k.updateTable('bhph.loan_account').set({ status: 'active', ...await nextDue(k, loan.id, todayDate), updated_at: sql`now()` }).where('id', '=', loan.id).execute();
        await event('reinstated');
        return { ok: true };
      }

      // back in stock: after the notice of sale and the state's waiting period
      if (rule.post_repo_notice_days) {
        if (!repo.redemption_notice_sent_at) return reply.code(409).send({ error: 'notice_needed', days: rule.post_repo_notice_days });
        const waited = daysBetween(repo.redemption_notice_sent_at, todayDate);
        if (waited < rule.post_repo_notice_days) return reply.code(409).send({ error: 'notice_period', days: rule.post_repo_notice_days, waited });
      }
      if (!money(v.value).gt(0)) throw bad('value', 'must be more than 0');
      const payoff = await accrueInterest(k, loan, todayDate, staff.appUserId);
      let split;
      try {
        split = splitPayment(v.value, { fees: payoff.fees, interest: payoff.interest, principal: payoff.principal });
      } catch {
        // shortcut: a car worth more than what's owed leaves a surplus the customer is due; not handled here
        throw bad('value', `more than they owe (${payoff.total}); the surplus would be theirs`);
      }
      const value = toCents(money(v.value));
      const after = {
        principal: toCents(money(payoff.principal).minus(money(split.principal))),
        interest: toCents(money(payoff.interest).minus(money(split.interest))),
        fees: toCents(money(payoff.fees).minus(money(split.fees))),
      };
      // the car comes back into stock at its value: a new acquisition and stock unit
      const { rows: [n] } = await sql<{ n: string }>`SELECT platform.next_document_number('stock')::text AS n`.execute(k);
      const acq = await k.insertInto('sales.vehicle_acquisition').values({
        dealership_id: staff.dealershipId, vehicle_id: loan.vehicle_id, source: 'repossession', seller_customer_id: loan.borrower_id,
        purchase_date: todayDate, purchase_price: value, paid_status: 'paid',
      }).returning('id').executeTakeFirstOrThrow();
      let unit: { id: string; stock_number: string };
      try {
        unit = await k.insertInto('sales.inventory_unit').values({
          dealership_id: staff.dealershipId, vehicle_id: loan.vehicle_id, acquisition_id: acq.id, stock_number: n!.n, status: 'in_recon',
          received_date: repo.recovered_at, base_cost: value, list_price: v.listPrice ?? null,
        }).returning(['id', 'stock_number']).executeTakeFirstOrThrow();
      } catch (err) {
        if ((err as { constraint?: string }).constraint === 'uq_inventory_active_vin') throw new HttpError(409, 'vin_in_stock');
        throw err;
      }
      await k.insertInto('bhph.loan_ledger').values({
        loan_account_id: loan.id, txn_type: 'repo_sale_proceeds', effective_date: todayDate,
        principal_delta: toCents(money(split.principal).neg()), interest_delta: toCents(money(split.interest).neg()), fees_delta: toCents(money(split.fees).neg()),
        principal_balance_after: after.principal, interest_due_after: after.interest, fees_due_after: after.fees,
        memo: `Car back in stock #${unit.stock_number} at its value`, created_by: staff.appUserId,
      }).execute();
      await entry(k, { dealershipId: staff.dealershipId, journal: 'BHPH', date: todayDate, loanId: loan.id,
        description: `Repossessed car into stock #${unit.stock_number}, loan ${acct}`,
        lines: [
          { code: 'VEHICLE_INVENTORY', control: unit.stock_number, debit: value },
          { code: 'BHPH_FEES_RECV', control: acct, credit: split.fees },
          { code: 'BHPH_INTEREST_RECV', control: acct, credit: split.interest },
          { code: 'BHPH_NOTES_RECV', control: acct, credit: split.principal },
        ] });
      await k.updateTable('bhph.repossession').set({ status: 'closed', resale_inventory_unit_id: unit.id }).where('id', '=', repo.id).execute();
      const settled = money(after.principal).isZero() && money(after.interest).isZero() && money(after.fees).isZero();
      // what's left (the deficiency) is still owed: they can pay it, or it can be charged off
      await k.updateTable('bhph.loan_account').set({
        interest_accrued_through: todayDate, updated_at: sql`now()`, ...(settled ? { status: 'closed', closed_at: todayDate } : {}),
      }).where('id', '=', loan.id).execute();
      await event('stocked', { stockNumber: unit.stock_number, value, deficiency: toCents(money(after.principal).plus(money(after.interest)).plus(money(after.fees))) });
      return { ok: true, unitId: unit.id, stockNumber: unit.stock_number, balance: after };
    });
  });

  // write off what's left as a credit loss and close the loan (not while a repossessed car is still being held)
  app.post<{ Params: { id: string } }>('/api/loans/:id/charge-off', async (req, reply) => {
    const parsed = z.object({ reason: z.string().trim().min(1).max(200) }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, MANAGERS);
      const k = kysely(db);
      const loan = await lockLoan(k, req.params.id);
      if (!['active', 'repossessed'].includes(loan.status)) throw new HttpError(409, 'loan_not_active');
      if (await openRepo(k, loan.id)) throw new HttpError(409, 'repo_open');
      const todayDate = await today(k, staff.dealershipId);
      const payoff = await accrueInterest(k, loan, todayDate, staff.appUserId);
      const acct = loan.account_number;
      await k.insertInto('bhph.loan_ledger').values({
        loan_account_id: loan.id, txn_type: 'charge_off', effective_date: todayDate,
        principal_delta: toCents(money(payoff.principal).neg()), interest_delta: toCents(money(payoff.interest).neg()), fees_delta: toCents(money(payoff.fees).neg()),
        principal_balance_after: '0', interest_due_after: '0', fees_due_after: '0', memo: `Charged off: ${parsed.data.reason}`, created_by: staff.appUserId,
      }).execute();
      if (money(payoff.total).gt(0)) {
        await entry(k, { dealershipId: staff.dealershipId, journal: 'BHPH', date: todayDate, loanId: loan.id, description: `Charge-off, loan ${acct}`,
          lines: [
            { code: 'BHPH_BAD_DEBT', control: acct, debit: payoff.total },
            { code: 'BHPH_FEES_RECV', control: acct, credit: payoff.fees },
            { code: 'BHPH_INTEREST_RECV', control: acct, credit: payoff.interest },
            { code: 'BHPH_NOTES_RECV', control: acct, credit: payoff.principal },
          ] });
      }
      await k.updateTable('bhph.loan_account').set({
        status: 'charged_off', closed_at: todayDate, interest_accrued_through: todayDate, next_due_date: null, days_past_due: 0, updated_at: sql`now()`,
      }).where('id', '=', loan.id).execute();
      await outbox(k, staff.dealershipId, 'loan.charged_off', 'loan_account', loan.id, { accountNumber: acct, amount: payoff.total, reason: parsed.data.reason });
      return { ok: true, amount: payoff.total };
    });
  });
}
