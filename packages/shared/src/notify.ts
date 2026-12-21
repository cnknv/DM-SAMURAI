// SPDX-License-Identifier: AGPL-3.0-or-later
// Notices to customers. Loans: payment receipts, reminders before the due date, past-due notices. Showroom visits (leads):
// a confirmation when one is scheduled or moved, a reminder before it. Each goes as a text to their mobile number and/or
// an email, on the channels ticked in Integrations (or by staff), through send() (consent, quiet hours, A2P, STOP apply).
// The API sends receipts, confirmations and "send now"; the worker's hourly run sends reminders and past-due notices.
import { sql, type Kysely } from 'kysely';
import type { DB } from './db-types.js';
import { money, toCents } from './money.js';
import { send, settingsRow, type SendOutcome } from './send.js';

export type LoanNotice = 'payment_receipt' | 'payment_reminder' | 'past_due_notice';
export const LOAN_NOTICES: LoanNotice[] = ['payment_receipt', 'payment_reminder', 'past_due_notice'];
export type VisitNotice = 'appointment_confirmation' | 'appointment_reminder';
export const VISIT_NOTICES: VisitNotice[] = ['appointment_confirmation', 'appointment_reminder'];
const VISIT_TEMPLATES: Record<VisitNotice, string> = { appointment_confirmation: 'visit_confirmation', appointment_reminder: 'visit_reminder' };
export type NoticeChannel = 'sms' | 'email';
export const NOTICE_CHANNELS: NoticeChannel[] = ['sms', 'email'];
/** the channels a notice goes out on by itself, from comm.settings.auto_notices ('payment_receipt.sms', …) */
export const autoChannels = (autoNotices: string[], notice: LoanNotice | VisitNotice) =>
  NOTICE_CHANNELS.filter((c) => autoNotices.includes(`${notice}.${c}`));

/** "1234.5" → "$1,234.50" (money stays a string) */
export const dollars = (v: string) => {
  const [whole, cents] = toCents(money(v)).split('.');
  return `$${whole!.replace(/\B(?=(\d{3})+(?!\d))/g, ',')}.${cents}`;
};
/** 2026-12-20 → "December 20" / "20 de diciembre" */
const longDate = (d: string, lang: string) =>
  new Intl.DateTimeFormat(lang === 'es' ? 'es-US' : 'en-US', { month: 'long', day: 'numeric', timeZone: 'UTC' }).format(new Date(`${d}T00:00:00Z`));

export interface Sent { channel: NoticeChannel; to: string; outcome: SendOutcome }

/** "send now" answer, one line per ticked channel: a channel with no address on file is "blocked: no_address" */
export const sentReport = (channels: NoticeChannel[], sent: Sent[]) => channels.map((channel) => {
  const x = sent.find((s) => s.channel === channel);
  return x ? { channel, status: x.outcome.status, blockedReason: x.outcome.blockedReason, scheduledFor: x.outcome.scheduledFor }
    : { channel, status: 'blocked' as const, blockedReason: 'no_address', scheduledFor: null };
});

/**
 * One notice about a loan, to its borrower, on the given channels, in the caller's transaction. A channel with no
 * mobile number / email on file is left out of the list. A customer marked do-not-contact gets nothing. Throws TemplateError if a template needs a value the
 * rooftop doesn't have (e.g. no phone number on the rooftop): nothing is recorded then.
 */
export async function notifyLoan(k: Kysely<DB>, dealershipId: string, loanId: string, notice: LoanNotice,
  opts: { channels: NoticeChannel[]; sentBy: string | null; payment?: { amount: string; date: string; receiptNumber: string } }): Promise<Sent[]> {
  if (!opts.channels.length) return [];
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
  return sendToCustomer(k, dealershipId, l.customer_id, { purpose: notice, template: notice, vars, channels: opts.channels,
    related: { type: 'loan_account', id: loanId }, sentBy: opts.sentBy });
}

/** One message to a customer on each given channel they have an address for (a channel without one is left out). */
async function sendToCustomer(k: Kysely<DB>, dealershipId: string, customerId: string, m: { purpose: string; template: string;
  vars: Record<string, unknown>; channels: NoticeChannel[]; related: { type: string; id: string }; sentBy: string | null }): Promise<Sent[]> {
  // a text goes to a mobile number only (landlines can't take it); the primary one first
  const contacts = await k.selectFrom('master.customer_contact_point').select(['channel', 'value'])
    .where('customer_id', '=', customerId).where('channel', 'in', ['mobile', 'email'])
    .orderBy('is_primary', 'desc').execute();
  const out: Sent[] = [];
  for (const channel of m.channels) {
    const to = contacts.find((c) => c.channel === (channel === 'sms' ? 'mobile' : 'email'))?.value;
    if (!to) continue;
    const outcome = await send(k, dealershipId, {
      channel, to, purpose: m.purpose, template: m.template, vars: m.vars, customerId, related: m.related, sentBy: m.sentBy,
    });
    out.push({ channel, to, outcome });
  }
  return out;
}

/**
 * A showroom visit confirmation or reminder for a lead, on the given channels, in the caller's transaction. Nothing if
 * the lead has no visit scheduled or the person is marked do-not-contact. Throws TemplateError like notifyLoan.
 */
export async function notifyVisit(k: Kysely<DB>, dealershipId: string, leadId: string, notice: VisitNotice,
  opts: { channels: NoticeChannel[]; sentBy: string | null }): Promise<Sent[]> {
  const l = await k.selectFrom('sales.lead as l').innerJoin('master.customer as c', 'c.id', 'l.customer_id')
    .innerJoin('platform.dealership as d', 'd.id', 'l.dealership_id')
    .select(['l.appointment_at', 'l.status', 'c.id as customer_id', 'c.do_not_contact', 'c.preferred_language', 'd.timezone',
      sql<string>`coalesce(c.first_name, c.business_name, '')`.as('first_name')])
    .where('l.id', '=', leadId).executeTakeFirstOrThrow();
  if (!opts.channels.length || l.do_not_contact || l.status !== 'appointment' || !l.appointment_at) return [];
  const locale = l.preferred_language === 'es' ? 'es-US' : 'en-US';
  const at = new Date(l.appointment_at);
  const vars = {
    customer: { first_name: l.first_name },
    appointment: {
      date: new Intl.DateTimeFormat(locale, { weekday: 'long', month: 'long', day: 'numeric', timeZone: l.timezone }).format(at),
      time: new Intl.DateTimeFormat(locale, { hour: 'numeric', minute: '2-digit', timeZone: l.timezone }).format(at),
    },
  };
  return sendToCustomer(k, dealershipId, l.customer_id, { purpose: notice, template: VISIT_TEMPLATES[notice], vars,
    channels: opts.channels, related: { type: 'lead', id: leadId }, sentBy: opts.sentBy });
}

/**
 * The hourly run's visit reminders for one rooftop: each visit within the next N hours (Integrations) gets one, unless
 * it already had a reminder, or was confirmed inside that window (scheduled at short notice). Like queueLoanNotices.
 */
export async function queueVisitReminders(k: Kysely<DB>, dealershipId: string): Promise<{ queued: number; errors: string[] }> {
  const s = await settingsRow(k, dealershipId);
  const channels = autoChannels(s.auto_notices, 'appointment_reminder');
  if (!channels.length) return { queued: 0, errors: [] };
  const hours = sql`make_interval(hours => ${s.visit_reminder_hours}::int)`;
  const { rows: due } = await sql<{ id: string }>`
    SELECT l.id FROM sales.lead l
     WHERE l.status = 'appointment' AND l.appointment_at > now() AND l.appointment_at <= now() + ${hours}
       AND NOT EXISTS (SELECT 1 FROM comm.message m WHERE m.related_type = 'lead' AND m.related_id = l.id
         AND ((m.purpose = 'appointment_reminder' AND m.queued_at > l.appointment_at - ${hours} - interval '1 hour')
           OR (m.purpose = 'appointment_confirmation' AND m.queued_at > l.appointment_at - ${hours})))`.execute(k);
  let queued = 0;
  const errors: string[] = [];
  for (const d of due) {
    await sql`SAVEPOINT notice`.execute(k);
    try {
      queued += (await notifyVisit(k, dealershipId, d.id, 'appointment_reminder', { channels, sentBy: null }))
        .filter((x) => x.outcome.status !== 'blocked').length;
      await sql`RELEASE SAVEPOINT notice`.execute(k);
    } catch (err) {
      await sql`ROLLBACK TO SAVEPOINT notice`.execute(k);
      errors.push(`appointment_reminder: ${(err as Error).message}`); // no addresses or bodies in logs
    }
  }
  return { queued, errors };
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
      LATERAL (SELECT 'payment_reminder' AS notice WHERE l.days_past_due = 0
                 AND l.next_due_date = today.d + ${s.payment_reminder_days}::int
               UNION ALL
               SELECT 'past_due_notice' WHERE l.days_past_due = ANY(${s.past_due_notice_days}::int[])) n
     WHERE l.status = 'active'
       AND NOT EXISTS (SELECT 1 FROM comm.message m WHERE m.related_type = 'loan_account' AND m.related_id = l.id
                         AND m.purpose = n.notice AND m.queued_at > now() - interval '20 hours')`.execute(k);
  let queued = 0;
  const errors: string[] = [];
  for (const d of due) {
    const channels = autoChannels(s.auto_notices, d.notice);
    if (!channels.length) continue;
    await sql`SAVEPOINT notice`.execute(k);
    try {
      queued += (await notifyLoan(k, dealershipId, d.id, d.notice, { channels, sentBy: null })).filter((x) => x.outcome.status !== 'blocked').length;
      await sql`RELEASE SAVEPOINT notice`.execute(k);
    } catch (err) {
      await sql`ROLLBACK TO SAVEPOINT notice`.execute(k);
      errors.push(`${d.notice}: ${(err as Error).message}`); // no addresses or bodies in logs
    }
  }
  return { queued, errors };
}
