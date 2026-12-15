// SPDX-License-Identifier: AGPL-3.0-or-later
// BHPH loans (build step 4): the list, one loan with its payoff, and taking a payment.
// A loan is made when its BHPH deal is finalized (deals.ts). Interest is simple daily interest, brought up to date when a
// payment comes in; a payment pays fees, then interest, then principal (packages/shared/loan.ts). Every change to what
// the customer owes is one append-only bhph.loan_ledger row (rule 5) plus a balanced accounting entry (rule 6), in the
// same transaction. Late fees and days past due come from the worker's daily run (bhph.assess_loans).
import { daysBetween } from '@dmsamurai/shared/dates';
import { interestFor, splitPayment } from '@dmsamurai/shared/loan';
import { Money, money, toCents } from '@dmsamurai/shared/money';
import type { DB } from '@dmsamurai/shared/db-types';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import { z } from 'zod';
import { has, outbox, requireRole, today } from './deals.js';
import { kysely } from './kysely.js';
import { HttpError, inDealership } from './tenant.js';
import { amount, badInput, calendarDate } from './validate.js';

const VIEWERS = ['owner', 'manager', 'office', 'f_and_i', 'collections'];
const TAKERS = ['owner', 'manager', 'office', 'f_and_i', 'collections']; // take payments
const UUID = z.guid();
export const PAYMENT_METHODS = ['cash', 'check', 'money_order', 'debit_card', 'credit_card', 'ach', 'cash_app_or_p2p', 'payment_kiosk'] as const;

const ListQuery = z.object({
  status: z.enum(['active', 'past_due', 'paid_off', 'closed', 'all']).default('active'),
  q: z.string().trim().max(100).optional(),
});

const PaymentInput = z.object({
  amount: amount('9999999.99'),
  method: z.enum(PAYMENT_METHODS),
  effectiveDate: calendarDate.optional(), // the day it was received; interest is figured to it
  reference: z.string().trim().max(50).optional(), // check # etc.
});

/** what it takes to pay the loan off on `date`: interest since the last payment, plus what is already owed */
function payoffOn(l: { principal_balance: string; interest_due: string; fees_due: string; apr: string; interest_accrued_through: string | null; contract_date: string }, date: string) {
  const accrued = interestFor(l.principal_balance, l.apr, daysBetween(l.interest_accrued_through ?? l.contract_date, date));
  const interest = toCents(money(l.interest_due).plus(money(accrued)));
  return {
    date, accrued, principal: l.principal_balance, interest, fees: l.fees_due,
    total: toCents(money(l.principal_balance).plus(money(interest)).plus(money(l.fees_due))),
  };
}

async function loadLoan(k: Kysely<DB>, id: string) {
  const loan = await k.selectFrom('bhph.loan_account as l')
    .innerJoin('master.v_customer_list as c', 'c.id', 'l.borrower_id')
    .innerJoin('master.vehicle as v', 'v.id', 'l.vehicle_id')
    .innerJoin('sales.deal as d', 'd.id', 'l.deal_id')
    .leftJoin('sales.inventory_unit as iu', 'iu.id', 'd.inventory_unit_id')
    .selectAll('l')
    .select(['c.display_name as borrower_name', 'c.customer_number', 'c.phone as borrower_phone', 'v.vin', 'v.model_year', 'v.make', 'v.model',
      'd.deal_number', 'iu.stock_number'])
    .where('l.id', '=', id).executeTakeFirst();
  if (!loan) throw new HttpError(404, 'not_found');
  return loan;
}

export function registerLoanRoutes(app: FastifyInstance) {
  app.get('/api/loans', async (req, reply) => {
    const parsed = ListQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { status, q } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      let query = kysely(db).selectFrom('bhph.loan_account as l')
        .innerJoin('master.v_customer_list as c', 'c.id', 'l.borrower_id')
        .innerJoin('master.vehicle as v', 'v.id', 'l.vehicle_id')
        .select(['l.id', 'l.account_number', 'l.status', 'l.payment_amount', 'l.payment_frequency', 'l.next_due_date', 'l.days_past_due',
          'l.principal_balance', 'l.fees_due', 'l.last_payment_at', 'c.display_name as borrower_name', 'v.model_year', 'v.make', 'v.model']);
      if (status === 'past_due') query = query.where('l.status', '=', 'active').where('l.days_past_due', '>', 0);
      else if (status !== 'all') query = query.where('l.status', '=', status);
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, '\\$&')}%`;
        query = query.where((w) => w.or([w('c.display_name', 'ilike', like), w('l.account_number', 'ilike', like), w('v.vin', 'ilike', like)]));
      }
      return query.orderBy('l.days_past_due', 'desc').orderBy('l.next_due_date').orderBy('l.account_number').limit(500).execute();
    });
  });

  app.get<{ Params: { id: string } }>('/api/loans/:id', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const loan = await loadLoan(k, req.params.id);
      const [schedule, payments, ledger, date] = await Promise.all([
        k.selectFrom('bhph.payment_schedule').select(['installment_no', 'due_date', 'amount_due', 'amount_paid', 'status', 'paid_at', 'late_fee_charged'])
          .where('loan_account_id', '=', loan.id).orderBy('installment_no').execute(),
        k.selectFrom('bhph.loan_payment as p').leftJoin('platform.app_user as u', 'u.id', 'p.received_by')
          .select(['p.id', 'p.receipt_number', 'p.received_at', 'p.effective_date', 'p.amount', 'p.method', 'p.processor_ref', 'p.reversed_at',
            sql<string | null>`u.first_name || ' ' || u.last_name`.as('received_by')])
          .where('p.loan_account_id', '=', loan.id).orderBy('p.received_at', 'desc').execute(),
        k.selectFrom('bhph.loan_ledger').select(['id', 'txn_type', 'effective_date', 'principal_delta', 'interest_delta', 'fees_delta',
          'principal_balance_after', 'interest_due_after', 'fees_due_after', 'memo', 'created_at'])
          .where('loan_account_id', '=', loan.id).orderBy('id', 'desc').execute(),
        today(k, staff.dealershipId),
      ]);
      return {
        loan, schedule, payments, ledger,
        payoff: loan.status === 'active' ? payoffOn(loan, date) : null,
        canTakePayment: has(staff, TAKERS) && loan.status === 'active',
      };
    });
  });

  app.post<{ Params: { id: string } }>('/api/loans/:id/payments', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = PaymentInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const input = parsed.data;
    if (!money(input.amount).gt(0)) return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'amount', message: 'must be more than 0' }] });
    return inDealership(req, async (db, staff) => {
      requireRole(staff, TAKERS);
      const k = kysely(db);
      const locked = await k.selectFrom('bhph.loan_account').selectAll().where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!locked) throw new HttpError(404, 'not_found');
      if (locked.status !== 'active') throw new HttpError(409, 'loan_not_active');
      const todayDate = await today(k, staff.dealershipId);
      const eff = input.effectiveDate ?? todayDate;
      const since = locked.interest_accrued_through ?? locked.contract_date;
      if (eff > todayDate) return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'effectiveDate', message: "can't be in the future" }] });
      if (eff < since) {
        return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'effectiveDate', message: `can't be before the last payment (${since})` }] });
      }

      const payoff = payoffOn(locked, eff);
      let split;
      try {
        split = splitPayment(input.amount, { fees: payoff.fees, interest: payoff.interest, principal: payoff.principal });
      } catch {
        return reply.code(409).send({ error: 'more_than_payoff', payoff: payoff.total });
      }
      const acct = locked.account_number;

      // 1. interest since the last payment
      if (money(payoff.accrued).gt(0)) {
        await k.insertInto('bhph.loan_ledger').values({
          loan_account_id: locked.id, txn_type: 'interest_accrual', effective_date: eff, interest_delta: payoff.accrued,
          principal_balance_after: locked.principal_balance, interest_due_after: payoff.interest, fees_due_after: locked.fees_due,
          memo: `Interest ${since} to ${eff}`, created_by: staff.appUserId,
        }).execute();
        const { id: entryId } = await k.insertInto('platform.accounting_entry').values({
          dealership_id: staff.dealershipId, journal_code: 'BHPH', accounting_date: eff, source_type: 'loan_account', source_id: locked.id,
          description: `Interest, loan ${acct}, ${since} to ${eff}`,
        }).returning('id').executeTakeFirstOrThrow();
        await k.insertInto('platform.accounting_line').values([
          { entry_id: entryId, posting_code: 'BHPH_INTEREST_RECV', control_number: acct, debit: payoff.accrued, credit: '0' },
          { entry_id: entryId, posting_code: 'BHPH_INTEREST_INCOME', control_number: acct, debit: '0', credit: payoff.accrued },
        ]).execute();
      }

      // 2. the payment
      const { rows: [n] } = await sql<{ n: string }>`SELECT platform.next_document_number('receipt')::text AS n`.execute(k);
      const receipt = `R${n!.n}`;
      const payment = await k.insertInto('bhph.loan_payment').values({
        loan_account_id: locked.id, receipt_number: receipt, effective_date: eff, amount: input.amount, method: input.method,
        channel: 'in_store', processor_ref: input.reference || null, received_by: staff.appUserId,
      }).returning(['id', 'received_at']).executeTakeFirstOrThrow();
      const after = {
        principal: toCents(money(payoff.principal).minus(money(split.principal))),
        interest: toCents(money(payoff.interest).minus(money(split.interest))),
        fees: toCents(money(payoff.fees).minus(money(split.fees))),
      };
      await k.insertInto('bhph.loan_ledger').values({
        loan_account_id: locked.id, txn_type: 'payment', effective_date: eff, loan_payment_id: payment.id,
        principal_delta: toCents(money(split.principal).neg()), interest_delta: toCents(money(split.interest).neg()), fees_delta: toCents(money(split.fees).neg()),
        principal_balance_after: after.principal, interest_due_after: after.interest, fees_due_after: after.fees,
        memo: `Receipt ${receipt}`, created_by: staff.appUserId,
      }).execute();
      const { id: entryId } = await k.insertInto('platform.accounting_entry').values({
        dealership_id: staff.dealershipId, journal_code: 'CASH', accounting_date: eff, source_type: 'loan_payment', source_id: payment.id,
        description: `Payment ${receipt}, loan ${acct}`,
      }).returning('id').executeTakeFirstOrThrow();
      await k.insertInto('platform.accounting_line').values([
        { entry_id: entryId, posting_code: 'CASH', control_number: acct, debit: input.amount, credit: '0' },
        { entry_id: entryId, posting_code: 'BHPH_FEES_RECV', control_number: acct, debit: '0', credit: split.fees },
        { entry_id: entryId, posting_code: 'BHPH_INTEREST_RECV', control_number: acct, debit: '0', credit: split.interest },
        { entry_id: entryId, posting_code: 'BHPH_NOTES_RECV', control_number: acct, debit: '0', credit: split.principal },
      ].filter((l) => !money(l.debit).isZero() || !money(l.credit).isZero())).execute();

      // 3. the schedule: what went to interest and principal pays installments, oldest first
      let left = money(split.interest).plus(money(split.principal));
      const open = await k.selectFrom('bhph.payment_schedule').select(['installment_no', 'due_date', 'amount_due', 'amount_paid'])
        .where('loan_account_id', '=', locked.id).where('status', 'in', ['scheduled', 'partial', 'late']).orderBy('installment_no').execute();
      const paidOff = money(after.principal).isZero() && money(after.interest).isZero() && money(after.fees).isZero();
      for (const s of open) {
        const owed = money(s.amount_due).minus(money(s.amount_paid));
        const take = Money.min(left, owed);
        if (take.isZero() && !paidOff) break;
        left = left.minus(take);
        // paid off early: simple interest means less is owed than the schedule planned, so the rest is done too
        const full = paidOff || take.eq(owed);
        await k.updateTable('bhph.payment_schedule').set({
          amount_paid: toCents(money(s.amount_paid).plus(take)), status: full ? 'paid' : s.due_date < todayDate ? 'late' : 'partial', paid_at: full ? eff : null,
        }).where('loan_account_id', '=', locked.id).where('installment_no', '=', s.installment_no).execute();
      }
      const next = await k.selectFrom('bhph.payment_schedule').select((e) => e.fn.min('due_date').as('due'))
        .where('loan_account_id', '=', locked.id).where('status', 'in', ['scheduled', 'partial', 'late']).executeTakeFirst();
      const nextDue = (next?.due as string | null | undefined) ?? null;
      await k.updateTable('bhph.loan_account').set({
        interest_accrued_through: eff, next_due_date: nextDue,
        days_past_due: nextDue && nextDue < todayDate ? daysBetween(nextDue, todayDate) : 0,
        ...(paidOff ? { status: 'paid_off', closed_at: eff } : {}),
      }).where('id', '=', locked.id).execute();

      await outbox(k, staff.dealershipId, 'loan.payment_received', 'loan_account', locked.id,
        { accountNumber: acct, receiptNumber: receipt, amount: input.amount, effectiveDate: eff, ...split, paidOff });
      return { id: payment.id, receiptNumber: receipt, split, balance: after, paidOff };
    });
  });
}
