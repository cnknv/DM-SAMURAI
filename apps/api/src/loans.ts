// SPDX-License-Identifier: AGPL-3.0-or-later
// BHPH loans (build step 4): the list, one loan with its payoff, and taking a payment.
// A loan is made when its BHPH deal is finalized (deals.ts). Interest is simple daily interest, brought up to date when a
// payment comes in; a payment pays fees, then interest, then principal (packages/shared/loan.ts). Every change to what
// the customer owes is one append-only bhph.loan_ledger row (rule 5) plus a balanced accounting entry (rule 6), in the
// same transaction. Late fees and days past due come from the worker's daily run (bhph.assess_loans).
// Collections: call notes and promises to pay on a loan, and returning a payment that bounced (NSF). The work list
// (?status=follow_up), collectors, deferrals, repossessions and charge-offs: collections.ts.
// Notices to the borrower (receipt after a payment, "send now"), their consent to texts, and the messages sent: shared/notify.ts.
import { daysBetween } from '@dmsamurai/shared/dates';
import { interestFor, splitPayment } from '@dmsamurai/shared/loan';
import { Money, money, toCents } from '@dmsamurai/shared/money';
import { TemplateError } from '@dmsamurai/shared/comm';
import { autoChannels, LOAN_NOTICES, NOTICE_CHANNELS, notifyLoan, sentReport, type LoanNotice, type NoticeChannel } from '@dmsamurai/shared/notify';
import { settingsRow } from '@dmsamurai/shared/send';
import type { DB } from '@dmsamurai/shared/db-types';
import type { FastifyInstance } from 'fastify';
import { sql, type Kysely } from 'kysely';
import { z } from 'zod';
import { collectionsInfo } from './collections.js';
import { has, outbox, requireRole, today } from './deals.js';
import { recentMessages } from './comm.js';
import { kysely } from './kysely.js';
import { HttpError, inDealership } from './tenant.js';
import { amount, badInput, calendarDate } from './validate.js';

export const VIEWERS = ['owner', 'manager', 'office', 'f_and_i', 'collections'];
export const TAKERS = ['owner', 'manager', 'office', 'f_and_i', 'collections']; // take payments
/** still owes and can pay: active, or repossessed (redeeming the car, or paying what's left after it's sold) */
const PAYABLE = ['active', 'repossessed'];
const UUID = z.guid();
const loanMessages = (k: Kysely<DB>, loanId: string) =>
  recentMessages(k).where('related_type', '=', 'loan_account').where('related_id', '=', loanId).execute();
export const PAYMENT_METHODS = ['cash', 'check', 'money_order', 'debit_card', 'credit_card', 'ach', 'cash_app_or_p2p', 'payment_kiosk'] as const;

const ListQuery = z.object({
  status: z.enum(['active', 'past_due', 'follow_up', 'repossessed', 'charged_off', 'paid_off', 'closed', 'all']).default('active'),
  q: z.string().trim().max(100).optional(),
  mine: z.enum(['1']).optional(), // only the loans assigned to me
});
/** past due and not called in this long: on the work list */
const NO_CONTACT_DAYS = 3;

export const ACTIVITY_TYPES = ['call_out', 'call_in', 'sms', 'email', 'letter', 'visit', 'reference_call', 'note'] as const;
const ActivityInput = z.object({
  activityType: z.enum(ACTIVITY_TYPES),
  contacted: z.enum(['borrower', 'co_borrower', 'reference', 'employer', 'none']).nullable().optional(),
  outcome: z.enum(['promise', 'paid', 'refused', 'no_answer', 'left_message', 'wrong_number', 'dispute', 'bankruptcy_claimed', 'other']).nullable().optional(),
  note: z.string().trim().max(1000).optional(),
  promise: z.object({ amount: amount('9999999.99'), date: calendarDate }).optional(),
}).refine((v) => (v.outcome === 'promise') === !!v.promise, { path: ['promise'], message: 'a promise to pay needs its amount and date' });

const ReverseInput = z.object({
  reason: z.string().trim().min(1).max(200),
  nsfFee: amount('9999.99').optional(), // returned-payment fee, capped by the state's rule
});

const PaymentInput = z.object({
  amount: amount('9999999.99'),
  method: z.enum(PAYMENT_METHODS),
  effectiveDate: calendarDate.optional(), // the day it was received; interest is figured to it
  reference: z.string().trim().max(50).optional(), // check # etc.
});

/** what it takes to pay the loan off on `date`: interest since the last payment, plus what is already owed */
export function payoffOn(l: { principal_balance: string; interest_due: string; fees_due: string; apr: string; interest_accrued_through: string | null; contract_date: string }, date: string) {
  const accrued = interestFor(l.principal_balance, l.apr, daysBetween(l.interest_accrued_through ?? l.contract_date, date));
  const interest = toCents(money(l.interest_due).plus(money(accrued)));
  return {
    date, accrued, principal: l.principal_balance, interest, fees: l.fees_due,
    total: toCents(money(l.principal_balance).plus(money(interest)).plus(money(l.fees_due))),
  };
}

type LoanRow = { id: string; dealership_id: string; account_number: string; principal_balance: string; interest_due: string; fees_due: string;
  apr: string; interest_accrued_through: string | null; contract_date: string };
/** Bring interest up to `date`: a ledger row and its entry (accrued interest receivable / interest income). Returns
 *  the payoff on that day. The caller sets interest_accrued_through. */
export async function accrueInterest(k: Kysely<DB>, loan: LoanRow, date: string, userId: string | null) {
  const payoff = payoffOn(loan, date);
  if (money(payoff.accrued).gt(0)) {
    const since = loan.interest_accrued_through ?? loan.contract_date;
    await k.insertInto('bhph.loan_ledger').values({
      loan_account_id: loan.id, txn_type: 'interest_accrual', effective_date: date, interest_delta: payoff.accrued,
      principal_balance_after: loan.principal_balance, interest_due_after: payoff.interest, fees_due_after: loan.fees_due,
      memo: `Interest ${since} to ${date}`, created_by: userId,
    }).execute();
    const { id: entryId } = await k.insertInto('platform.accounting_entry').values({
      dealership_id: loan.dealership_id, journal_code: 'BHPH', accounting_date: date, source_type: 'loan_account', source_id: loan.id,
      description: `Interest, loan ${loan.account_number}, ${since} to ${date}`,
    }).returning('id').executeTakeFirstOrThrow();
    await k.insertInto('platform.accounting_line').values([
      { entry_id: entryId, posting_code: 'BHPH_INTEREST_RECV', control_number: loan.account_number, debit: payoff.accrued, credit: '0' },
      { entry_id: entryId, posting_code: 'BHPH_INTEREST_INCOME', control_number: loan.account_number, debit: '0', credit: payoff.accrued },
    ]).execute();
  }
  return payoff;
}

/** the oldest unpaid installment, and days past due from it */
export async function nextDue(k: Kysely<DB>, loanId: string, todayDate: string) {
  const next = await k.selectFrom('bhph.payment_schedule').select((e) => e.fn.min('due_date').as('due'))
    .where('loan_account_id', '=', loanId).where('status', 'in', ['scheduled', 'partial', 'late']).executeTakeFirst();
  const due = (next?.due as string | null | undefined) ?? null;
  return { next_due_date: due, days_past_due: due && due < todayDate ? daysBetween(due, todayDate) : 0 };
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
    const { status, q, mine } = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const todayDate = await today(k, staff.dealershipId);
      // why it's on the work list today: a promise due, a broken promise not followed up, or past due and not called lately
      const followUp = sql<string | null>`CASE
        WHEN l.status <> 'active' THEN NULL
        WHEN EXISTS (SELECT 1 FROM bhph.promise_to_pay p WHERE p.loan_account_id = l.id AND p.status IN ('open', 'partially_kept') AND p.promised_date <= ${todayDate}::date) THEN 'promise_due'
        WHEN EXISTS (SELECT 1 FROM bhph.promise_to_pay p WHERE p.loan_account_id = l.id AND p.status = 'broken'
               AND NOT EXISTS (SELECT 1 FROM bhph.collection_activity a WHERE a.loan_account_id = l.id AND a.occurred_at::date > p.promised_date)) THEN 'promise_broken'
        WHEN l.days_past_due > 0 AND NOT EXISTS (SELECT 1 FROM bhph.collection_activity a WHERE a.loan_account_id = l.id
               AND a.occurred_at > now() - make_interval(days => ${NO_CONTACT_DAYS})) THEN 'no_contact'
      END`;
      let query = k.selectFrom('bhph.loan_account as l')
        .innerJoin('master.v_customer_list as c', 'c.id', 'l.borrower_id')
        .innerJoin('master.vehicle as v', 'v.id', 'l.vehicle_id')
        .leftJoin('platform.app_user as cu', 'cu.id', 'l.collector_id')
        .select([followUp.as('follow_up'), 'l.collector_id', sql<string | null>`nullif(concat_ws(' ', cu.first_name, cu.last_name), '')`.as('collector'),
          'l.id', 'l.account_number', 'l.status', 'l.payment_amount', 'l.payment_frequency', 'l.next_due_date', 'l.days_past_due',
          'l.principal_balance', 'l.fees_due', 'l.last_payment_at', 'c.display_name as borrower_name', 'c.phone as borrower_phone', 'v.model_year', 'v.make', 'v.model',
          // what it takes to be current: unpaid late installments plus fees
          sql<string>`l.fees_due + (SELECT coalesce(sum(s.amount_due - s.amount_paid), 0) FROM bhph.payment_schedule s WHERE s.loan_account_id = l.id AND s.status = 'late')`.as('past_due_amount'),
          sql<string | null>`(SELECT max(a.occurred_at) FROM bhph.collection_activity a WHERE a.loan_account_id = l.id)`.as('last_contact_at'),
          sql<{ amount: string; date: string; status: string } | null>`(SELECT json_build_object('amount', p.promised_amount::text, 'date', p.promised_date, 'status', p.status)
            FROM bhph.promise_to_pay p WHERE p.loan_account_id = l.id ORDER BY p.promised_date DESC LIMIT 1)`.as('promise')]);
      if (status === 'past_due') query = query.where('l.status', '=', 'active').where('l.days_past_due', '>', 0);
      else if (status === 'follow_up') query = query.where(sql<boolean>`${followUp} IS NOT NULL`);
      else if (status !== 'all') query = query.where('l.status', '=', status);
      if (mine) query = query.where('l.collector_id', '=', staff.appUserId);
      if (q) {
        const like = `%${q.replace(/[\\%_]/g, '\\$&')}%`;
        query = query.where((w) => w.or([w('c.display_name', 'ilike', like), w('l.account_number', 'ilike', like), w('v.vin', 'ilike', like)]));
      }
      return query.orderBy('l.days_past_due', 'desc').orderBy('l.next_due_date').orderBy('l.account_number').limit(500).execute();
    });
  });

  // just the loan's texts and emails: the loan page re-checks them while some are still going out
  app.get<{ Params: { id: string } }>('/api/loans/:id/messages', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      return { messages: await loanMessages(kysely(db), req.params.id) };
    });
  });

  app.get<{ Params: { id: string } }>('/api/loans/:id', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireRole(staff, VIEWERS);
      const k = kysely(db);
      const loan = await loadLoan(k, req.params.id);
      const [schedule, payments, ledger, date, activities, messages, consent, contacts, borrower, settings, rooftop] = await Promise.all([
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
        k.selectFrom('bhph.collection_activity as a').leftJoin('platform.app_user as u', 'u.id', 'a.collector_id')
          .leftJoin('bhph.promise_to_pay as p', 'p.collection_activity_id', 'a.id')
          .select(['a.id', 'a.activity_type', 'a.contacted', 'a.outcome', 'a.note', 'a.occurred_at', 'p.promised_amount', 'p.promised_date', 'p.status as promise_status',
            sql<string | null>`u.first_name || ' ' || u.last_name`.as('collector')])
          .where('a.loan_account_id', '=', loan.id).orderBy('a.occurred_at', 'desc').execute(),
        loanMessages(k, loan.id),
        k.selectFrom('master.customer_consent').select(['granted', 'captured_at']).where('customer_id', '=', loan.borrower_id)
          .where('consent_type', '=', 'sms_transactional').orderBy('captured_at', 'desc').executeTakeFirst(),
        k.selectFrom('master.customer_contact_point').select('channel').where('customer_id', '=', loan.borrower_id)
          .where('channel', 'in', ['mobile', 'email']).execute(),
        k.selectFrom('master.customer').select('do_not_contact').where('id', '=', loan.borrower_id).executeTakeFirstOrThrow(),
        settingsRow(k, staff.dealershipId),
        k.selectFrom('platform.dealership').select('phone').where('id', '=', staff.dealershipId).executeTakeFirstOrThrow(),
      ]);
      const collections = await collectionsInfo(k, loan.id, staff);
      return {
        loan, schedule, payments, ledger, activities, messages,
        // texts about the account: yes / no / never asked (null). Reminders and past-due texts need a yes.
        textConsent: consent ? { granted: consent.granted, at: consent.captured_at } : null,
        reachable: { sms: contacts.some((c) => c.channel === 'mobile'), email: contacts.some((c) => c.channel === 'email') },
        doNotContact: borrower.do_not_contact,
        rooftopPhone: !!rooftop.phone, // every loan text and email gives it: without it none can be written
        channelsOn: { sms: settings.sms_enabled, email: settings.email_enabled }, // texting / email set up for the rooftop
        payoff: PAYABLE.includes(loan.status) ? payoffOn(loan, date) : null,
        canTakePayment: has(staff, TAKERS) && PAYABLE.includes(loan.status),
        canCollect: has(staff, TAKERS), // log calls, return a bounced payment
        ...collections, // collector, deferrals, repossession (collections.ts)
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
      if (!PAYABLE.includes(locked.status)) throw new HttpError(409, 'loan_not_active');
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
      await accrueInterest(k, locked, eff, staff.appUserId);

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
      await k.updateTable('bhph.loan_account').set({
        interest_accrued_through: eff, ...await nextDue(k, locked.id, todayDate),
        ...(paidOff ? { status: 'paid_off', closed_at: eff } : {}),
      }).where('id', '=', locked.id).execute();
      // paid in full while the car was held after a repossession: they redeemed it
      if (paidOff) {
        await k.updateTable('bhph.repossession').set({ status: 'redeemed', redeemed_at: eff })
          .where('loan_account_id', '=', locked.id).where('status', 'in', ['ordered', 'recovered']).execute();
      }

      await settlePromises(k, locked.id, todayDate);
      await outbox(k, staff.dealershipId, 'loan.payment_received', 'loan_account', locked.id,
        { accountNumber: acct, receiptNumber: receipt, amount: input.amount, effectiveDate: eff, ...split, paidOff });
      // the receipt (text and/or email): queued here, sent by the worker; it never stops the payment
      const receiptChannels = autoChannels((await settingsRow(k, staff.dealershipId)).auto_notices, 'payment_receipt');
      if (receiptChannels.length) {
        await sql`SAVEPOINT receipt`.execute(k);
        try {
          await notifyLoan(k, staff.dealershipId, locked.id, 'payment_receipt', { channels: receiptChannels, sentBy: null, payment: { amount: input.amount, date: eff, receiptNumber: receipt } });
          await sql`RELEASE SAVEPOINT receipt`.execute(k);
        } catch (err) {
          await sql`ROLLBACK TO SAVEPOINT receipt`.execute(k);
          req.log.warn({ err: (err as Error).message }, 'payment receipt not queued');
        }
      }
      return { id: payment.id, receiptNumber: receipt, split, balance: after, paidOff };
    });
  });

  // the borrower's yes or no to texts about their account (prior express consent, needed for reminders and past-due texts)
  app.post<{ Params: { id: string } }>('/api/loans/:id/text-consent', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = z.object({ granted: z.boolean() }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, TAKERS);
      const k = kysely(db);
      const loan = await k.selectFrom('bhph.loan_account').select('borrower_id').where('id', '=', req.params.id).executeTakeFirst();
      if (!loan) throw new HttpError(404, 'not_found');
      await k.insertInto('master.customer_consent').values({
        customer_id: loan.borrower_id, consent_type: 'sms_transactional', granted: parsed.data.granted, captured_via: `staff:${staff.appUserId}`,
      }).execute();
      return { ok: true };
    });
  });

  // "send now": a reminder, past-due notice or the last receipt, by a staff member, on the channels they tick (quiet
  // hours and consent still apply). Answers per channel: on its way, scheduled, or not sent and why.
  app.post<{ Params: { id: string } }>('/api/loans/:id/notify', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = z.object({
      notice: z.enum(LOAN_NOTICES as [LoanNotice, ...LoanNotice[]]),
      channels: z.array(z.enum(NOTICE_CHANNELS as [NoticeChannel, ...NoticeChannel[]])).min(1).default(NOTICE_CHANNELS),
    }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db, staff) => {
      requireRole(staff, TAKERS);
      const k = kysely(db);
      const loan = await k.selectFrom('bhph.loan_account as l').innerJoin('master.customer as c', 'c.id', 'l.borrower_id')
        .select(['l.id', 'c.do_not_contact']).where('l.id', '=', req.params.id).executeTakeFirst();
      if (!loan) throw new HttpError(404, 'not_found');
      if (loan.do_not_contact) throw new HttpError(409, 'do_not_contact');
      let payment;
      if (parsed.data.notice === 'payment_receipt') {
        const p = await k.selectFrom('bhph.loan_payment').select(['amount', 'effective_date', 'receipt_number']).where('loan_account_id', '=', loan.id)
          .where('reversed_at', 'is', null).orderBy('received_at', 'desc').executeTakeFirst();
        if (!p) throw new HttpError(409, 'no_payment');
        payment = { amount: p.amount, date: p.effective_date, receiptNumber: p.receipt_number };
      }
      try {
        const channels = [...new Set(parsed.data.channels)];
        const sent = await notifyLoan(k, staff.dealershipId, loan.id, parsed.data.notice, { channels, sentBy: staff.appUserId, payment });
        return { sent: sentReport(channels, sent) };
      } catch (err) {
        // e.g. "no value for {{dealership.phone}}": say which value is missing
        if (err instanceof TemplateError) return reply.code(409).send({ error: 'template_incomplete', missing: /\{\{([\w.]+)\}\}/.exec(err.message)?.[1] ?? null });
        throw err;
      }
    });
  });

  // a call, text, visit… on the loan, with the customer's promise to pay if they made one
  app.post<{ Params: { id: string } }>('/api/loans/:id/activities', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = ActivityInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, TAKERS);
      const k = kysely(db);
      const loan = await k.selectFrom('bhph.loan_account').select(['id', 'status']).where('id', '=', req.params.id).executeTakeFirst();
      if (!loan) throw new HttpError(404, 'not_found');
      if (v.promise) {
        if (loan.status !== 'active') throw new HttpError(409, 'loan_not_active');
        const issue = !money(v.promise.amount).gt(0) ? { path: 'promise.amount', message: 'must be more than 0' }
          : v.promise.date < await today(k, staff.dealershipId) ? { path: 'promise.date', message: "can't be in the past" } : null;
        if (issue) return reply.code(400).send({ error: 'invalid_input', issues: [issue] });
      }
      const activity = await k.insertInto('bhph.collection_activity').values({
        loan_account_id: loan.id, collector_id: staff.appUserId, activity_type: v.activityType, contacted: v.contacted ?? null,
        outcome: v.outcome ?? null, note: v.note || null,
      }).returning('id').executeTakeFirstOrThrow();
      if (v.promise) {
        await k.insertInto('bhph.promise_to_pay').values({
          loan_account_id: loan.id, collection_activity_id: activity.id, promised_amount: v.promise.amount, promised_date: v.promise.date,
        }).execute();
      }
      return { id: activity.id };
    });
  });

  // A payment came back (bounced check, NSF, chargeback): undo it with new ledger rows and a reversing entry, optionally
  // charge a returned-payment fee. The payment row is only marked reversed; nothing is edited.
  app.post<{ Params: { id: string; paymentId: string } }>('/api/loans/:id/payments/:paymentId/reverse', async (req, reply) => {
    if (!UUID.safeParse(req.params.id).success || !UUID.safeParse(req.params.paymentId).success) throw new HttpError(404, 'not_found');
    const parsed = ReverseInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { reason } = parsed.data;
    const fee = parsed.data.nsfFee && money(parsed.data.nsfFee).gt(0) ? toCents(money(parsed.data.nsfFee)) : null;
    return inDealership(req, async (db, staff) => {
      requireRole(staff, TAKERS);
      const k = kysely(db);
      const loan = await k.selectFrom('bhph.loan_account').selectAll().where('id', '=', req.params.id).forUpdate().executeTakeFirst();
      if (!loan) throw new HttpError(404, 'not_found');
      if (![...PAYABLE, 'paid_off'].includes(loan.status)) throw new HttpError(409, 'loan_not_active');
      const p = await k.selectFrom('bhph.loan_payment').selectAll().where('id', '=', req.params.paymentId).where('loan_account_id', '=', loan.id).executeTakeFirst();
      if (!p) throw new HttpError(404, 'not_found');
      if (p.reversed_at) throw new HttpError(409, 'already_reversed');
      // shortcut: only the newest payment can be returned, so no later interest was figured on the wrong balance;
      // returning an older one would need interest re-run from that day.
      const newer = await k.selectFrom('bhph.loan_payment').select('id').where('loan_account_id', '=', loan.id).where('reversed_at', 'is', null)
        .where('id', '<>', p.id).where('received_at', '>', p.received_at).executeTakeFirst();
      if (newer) throw new HttpError(409, 'not_latest_payment');
      if (fee) {
        const rule = await k.selectFrom('platform.dealership as d').leftJoin('bhph.state_rule as r', 'r.state', 'd.state')
          .select('r.nsf_fee_max_amount').where('d.id', '=', staff.dealershipId).executeTakeFirst();
        if (rule?.nsf_fee_max_amount && money(fee).gt(money(rule.nsf_fee_max_amount))) {
          return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'nsfFee', message: `can't be more than ${rule.nsf_fee_max_amount} in this state` }] });
        }
      }
      const todayDate = await today(k, staff.dealershipId);
      const acct = loan.account_number;

      // 1. put back what the payment paid
      const paid = await k.selectFrom('bhph.loan_ledger').select(['principal_delta', 'interest_delta', 'fees_delta'])
        .where('loan_payment_id', '=', p.id).where('txn_type', '=', 'payment').executeTakeFirstOrThrow();
      const after = {
        principal: toCents(money(loan.principal_balance).minus(money(paid.principal_delta))),
        interest: toCents(money(loan.interest_due).minus(money(paid.interest_delta))),
        fees: toCents(money(loan.fees_due).minus(money(paid.fees_delta))),
      };
      await k.insertInto('bhph.loan_ledger').values({
        loan_account_id: loan.id, txn_type: 'payment_reversal', effective_date: todayDate, loan_payment_id: p.id,
        principal_delta: toCents(money(paid.principal_delta).neg()), interest_delta: toCents(money(paid.interest_delta).neg()),
        fees_delta: toCents(money(paid.fees_delta).neg()),
        principal_balance_after: after.principal, interest_due_after: after.interest, fees_due_after: after.fees,
        memo: `Returned ${p.receipt_number}: ${reason}`, created_by: staff.appUserId,
      }).execute();
      const orig = await k.selectFrom('platform.accounting_entry').select('id').where('source_type', '=', 'loan_payment').where('source_id', '=', p.id)
        .where('reverses_entry_id', 'is', null).executeTakeFirstOrThrow();
      const lines = await k.selectFrom('platform.accounting_line').select(['posting_code', 'control_number', 'debit', 'credit'])
        .where('entry_id', '=', orig.id).execute();
      const { id: revId } = await k.insertInto('platform.accounting_entry').values({
        dealership_id: staff.dealershipId, journal_code: 'CASH', accounting_date: todayDate, source_type: 'loan_payment', source_id: p.id,
        reverses_entry_id: orig.id, description: `Returned payment ${p.receipt_number}, loan ${acct}`,
      }).returning('id').executeTakeFirstOrThrow();
      await k.insertInto('platform.accounting_line').values(lines.map((l) => ({
        entry_id: revId, posting_code: l.posting_code, control_number: l.control_number, debit: l.credit, credit: l.debit,
      }))).execute();
      await k.updateTable('bhph.loan_payment').set({ reversed_at: sql`now()`, reversal_reason: reason }).where('id', '=', p.id).execute();

      // 2. the returned-payment fee
      if (fee) {
        await k.insertInto('bhph.loan_ledger').values({
          loan_account_id: loan.id, txn_type: 'nsf_fee', effective_date: todayDate, fees_delta: fee,
          principal_balance_after: after.principal, interest_due_after: after.interest, fees_due_after: toCents(money(after.fees).plus(money(fee))),
          memo: `Returned payment fee, ${p.receipt_number}`, created_by: staff.appUserId,
        }).execute();
        const { id: feeId } = await k.insertInto('platform.accounting_entry').values({
          dealership_id: staff.dealershipId, journal_code: 'BHPH', accounting_date: todayDate, source_type: 'loan_account', source_id: loan.id,
          description: `Returned payment fee, loan ${acct}, ${p.receipt_number}`,
        }).returning('id').executeTakeFirstOrThrow();
        await k.insertInto('platform.accounting_line').values([
          { entry_id: feeId, posting_code: 'BHPH_FEES_RECV', control_number: acct, debit: fee, credit: '0' },
          { entry_id: feeId, posting_code: 'BHPH_FEE_INCOME', control_number: acct, debit: '0', credit: fee },
        ]).execute();
      }

      // 3. the schedule: take back what went to interest and principal, newest installments first (it paid oldest first)
      let back = money(paid.interest_delta).plus(money(paid.principal_delta)).neg();
      const installments = await k.selectFrom('bhph.payment_schedule').select(['installment_no', 'due_date', 'amount_due', 'amount_paid', 'status', 'paid_at'])
        .where('loan_account_id', '=', loan.id).where('status', 'in', ['scheduled', 'partial', 'late', 'paid']).orderBy('installment_no', 'desc').execute();
      for (const s of installments) {
        const take = Money.min(back, money(s.amount_paid));
        back = back.minus(take);
        const left = money(s.amount_paid).minus(take);
        const full = left.gte(money(s.amount_due));
        // untouched, unless a payoff marked it paid without paying all of it
        if (take.isZero() && (s.status !== 'paid' || full)) continue;
        await k.updateTable('bhph.payment_schedule').set({
          amount_paid: toCents(left), paid_at: full ? s.paid_at : null,
          status: full ? 'paid' : s.due_date < todayDate ? 'late' : left.gt(0) ? 'partial' : 'scheduled',
        }).where('loan_account_id', '=', loan.id).where('installment_no', '=', s.installment_no).execute();
      }
      // back to owing: repossessed if the car was taken back (a redemption that bounced puts the car back on hold)
      const redeemed = await k.updateTable('bhph.repossession').set({ status: 'recovered', redeemed_at: null })
        .where('loan_account_id', '=', loan.id).where('status', '=', 'redeemed').returning('id').execute();
      const repo = redeemed.length || await k.selectFrom('bhph.repossession').select('id').where('loan_account_id', '=', loan.id)
        .where('status', 'in', ['recovered', 'closed']).executeTakeFirst();
      await k.updateTable('bhph.loan_account').set({
        status: loan.status === 'repossessed' || repo ? 'repossessed' : 'active', closed_at: null, ...await nextDue(k, loan.id, todayDate),
      }).where('id', '=', loan.id).execute();

      await settlePromises(k, loan.id, todayDate, p.id);
      await outbox(k, staff.dealershipId, 'loan.payment_reversed', 'loan_account', loan.id,
        { accountNumber: acct, receiptNumber: p.receipt_number, amount: p.amount, reason, nsfFee: fee });
      return { ok: true, balance: { ...after, fees: fee ? toCents(money(after.fees).plus(money(fee))) : after.fees } };
    });
  });
}

/** A promise is kept once the payments since it was made add up to it. Re-checks open and part-kept promises, and the
 *  ones a returned payment had kept. Broken = nothing paid by the promised day (also set by the worker's run). */
async function settlePromises(k: Kysely<DB>, loanId: string, todayDate: string, returnedPaymentId?: string) {
  const promises = await k.selectFrom('bhph.promise_to_pay as p').innerJoin('bhph.collection_activity as a', 'a.id', 'p.collection_activity_id')
    .select(['p.id', 'p.promised_amount', 'p.promised_date',
      sql<string>`(SELECT coalesce(sum(x.amount), 0) FROM bhph.loan_payment x WHERE x.loan_account_id = p.loan_account_id AND x.reversed_at IS NULL AND x.received_at >= a.occurred_at)`.as('paid'),
      sql<string | null>`(SELECT x.id FROM bhph.loan_payment x WHERE x.loan_account_id = p.loan_account_id AND x.reversed_at IS NULL AND x.received_at >= a.occurred_at ORDER BY x.received_at DESC LIMIT 1)`.as('last_payment_id')])
    .where('p.loan_account_id', '=', loanId)
    .where((w) => w.or([w('p.status', 'in', ['open', 'partially_kept']), ...(returnedPaymentId ? [w('p.loan_payment_id', '=', returnedPaymentId)] : [])]))
    .execute();
  for (const p of promises) {
    const paid = money(p.paid);
    const status = paid.gte(money(p.promised_amount)) ? 'kept' : paid.gt(0) ? 'partially_kept' : p.promised_date < todayDate ? 'broken' : 'open';
    await k.updateTable('bhph.promise_to_pay').set({ status, loan_payment_id: paid.gt(0) ? p.last_payment_id : null }).where('id', '=', p.id).execute();
  }
}
