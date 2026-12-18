// SPDX-License-Identifier: AGPL-3.0-or-later
// Loan notices to the borrower: payment receipts, reminders before the due date, past-due notices. Each goes as a text
// to their mobile number and an email, whichever they have, through send() (consent, quiet hours, A2P, STOP all apply).
// The API sends receipts (a payment) and "send now" from the loan page; the worker's hourly loan run sends the rest.
import { sql, type Kysely } from 'kysely';
import type { DB } from './db-types.js';
import { money, toCents } from './money.js';
import { send, settingsRow, type SendOutcome } from './send.js';

export type LoanNotice = 'payment_receipt' | 'payment_reminder' | 'past_due_notice';
export const LOAN_NOTICES: LoanNotice[] = ['payment_receipt', 'payment_reminder', 'past_due_notice'];

/** "1234.5" → "$1,234.50" (money stays a string) */
export const dollars = (v: string) => {
  const [whole, cents] = toCents(money(v)).split('.');
  return `$${whole!.replace(/\B(?=(\d{3})+(?!\d))/g, ',')}.${cents}`;
};
/** 2026-12-20 → "December 20" / "20 de diciembre" */
const longDate = (d: string, lang: string) =>
  new Intl.DateTimeFormat(lang === 'es' ? 'es-US' : 'en-US', { month: 'long', day: 'numeric', timeZone: 'UTC' }).format(new Date(`${d}T00:00:00Z`));

export interface Sent { channel: 'sms' | 'email'; to: string; outcome: SendOutcome }

/**
 * One notice about a loan, to its borrower, in the caller's transaction. No mobile number and no email = nothing sent
 * (an empty list). A customer marked do-not-contact gets nothing. Throws TemplateError if a template needs a value the
 * rooftop doesn't have (e.g. no phone number on the rooftop): nothing is recorded then.
 */
export async function notifyLoan(k: Kysely<DB>, dealershipId: string, loanId: string, notice: LoanNotice,
  opts: { sentBy: string | null; payment?: { amount: string; date: string; receiptNumber: string } }): Promise<Sent[]> {
  const l = await k.selectFrom('bhph.loan_account as l').innerJoin('master.customer as c', 'c.id', 'l.borrower_id')
    .select(['l.account_number', 'l.payment_amount', 'l.next_due_date', 'l.days_past_due', 'c.id as customer_id', 'c.do_not_contact',
      'c.preferred_language', sql<string>`coalesce(c.first_name, c.business_name, '')`.as('first_name'),
      sql<string>`l.fees_due + (SELECT coalesce(sum(s.amount_due - s.amount_paid), 0) FROM bhph.payment_schedule s
                   WHERE s.loan_account_id = l.id AND s.status = 'late')`.as('past_due')])
    .where('l.id', '=', loanId).executeTakeFirstOrThrow();
  if (l.do_not_contact) return [];
  const lang = l.preferred_language === 'es' ? 'es' : 'en';
  const vars = {
    customer: { first_name: l.first_name },
    loan: {
      account_number: l.account_number, payment_amount: dollars(l.payment_amount), days_past_due: String(l.days_past_due),
      amount_past_due: dollars(l.past_due),
      next_due_date: l.next_due_date ? longDate(l.next_due_date, lang) : lang === 'es' ? 'ninguno, cuenta pagada' : 'none, paid in full',
    },
    ...(opts.payment && { payment: { amount: dollars(opts.payment.amount), date: longDate(opts.payment.date, lang), receipt_number: opts.payment.receiptNumber } }),
  };
  // a text goes to a mobile number only (landlines can't take it); the primary one first
  const contacts = await k.selectFrom('master.customer_contact_point').select(['channel', 'value'])
    .where('customer_id', '=', l.customer_id).where('channel', 'in', ['mobile', 'email'])
    .orderBy('is_primary', 'desc').execute();
  const out: Sent[] = [];
  for (const channel of ['sms', 'email'] as const) {
    const to = contacts.find((c) => c.channel === (channel === 'sms' ? 'mobile' : 'email'))?.value;
    if (!to) continue;
    const outcome = await send(k, dealershipId, {
      channel, to, purpose: notice, template: notice, vars, customerId: l.customer_id,
      related: { type: 'loan_account', id: loanId }, sentBy: opts.sentBy,
    });
    out.push({ channel, to, outcome });
  }
  return out;
}

/**
 * The hourly loan run's notices for one rooftop, after the run has updated days past due: a reminder N days before
 * the due date, a past-due notice on the chosen days past due. At most one of each kind per loan per day, so the
 * run can repeat. One loan's trouble (e.g. a template missing a value) never stops the others. Returns how many sent.
 */
export async function queueLoanNotices(k: Kysely<DB>, dealershipId: string): Promise<{ queued: number; errors: string[] }> {
  const s = await settingsRow(k, dealershipId);
  const { rows: due } = await sql<{ id: string; notice: LoanNotice }>`
    WITH today AS (SELECT (now() AT TIME ZONE timezone)::date AS d FROM platform.dealership WHERE id = ${dealershipId})
    SELECT l.id, n.notice FROM bhph.loan_account l, today,
      LATERAL (SELECT 'payment_reminder' AS notice WHERE ${s.payment_reminder_days}::int > 0 AND l.days_past_due = 0
                 AND l.next_due_date = today.d + ${s.payment_reminder_days}::int
               UNION ALL
               SELECT 'past_due_notice' WHERE l.days_past_due = ANY(${s.past_due_notice_days}::int[])) n
     WHERE l.status = 'active'
       AND NOT EXISTS (SELECT 1 FROM comm.message m WHERE m.related_type = 'loan_account' AND m.related_id = l.id
                         AND m.purpose = n.notice AND m.queued_at > now() - interval '20 hours')`.execute(k);
  let queued = 0;
  const errors: string[] = [];
  for (const d of due) {
    await sql`SAVEPOINT notice`.execute(k);
    try {
      queued += (await notifyLoan(k, dealershipId, d.id, d.notice, { sentBy: null })).filter((x) => x.outcome.status !== 'blocked').length;
      await sql`RELEASE SAVEPOINT notice`.execute(k);
    } catch (err) {
      await sql`ROLLBACK TO SAVEPOINT notice`.execute(k);
      errors.push(`${d.notice}: ${(err as Error).message}`); // no addresses or bodies in logs
    }
  }
  return { queued, errors };
}
