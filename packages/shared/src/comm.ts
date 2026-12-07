// SPDX-License-Identifier: AGPL-3.0-or-later
// The rules behind comm.send(): template rendering and canSend(). Pure functions: the API loads the facts
// from the database, these decide. Tested exhaustively in comm.test.ts (every block reason).
export type Channel = 'sms' | 'email';
export type Category = 'transactional' | 'service' | 'collections' | 'marketing' | 'account';
export type BlockReason = 'not_configured' | 'suppressed' | 'no_consent' | 'no_relationship' | 'a2p_not_approved' | 'frequency_cap';
export type ConsentBasis = 'express_written' | 'express' | 'transactional_relationship' | 'not_required';

export class TemplateError extends Error {}

const escapeHtml = (s: string) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

/** Fills {{a.b}} variables. An unknown or empty variable throws: never send "Hi {{customer.first_name}}". */
export function renderTemplate(text: string, vars: Record<string, unknown>, opts: { html?: boolean } = {}): string {
  return text.replace(/\{\{\s*([\w.]+)\s*\}\}/g, (_, path: string) => {
    const value = path.split('.').reduce<unknown>((v, k) => (v && typeof v === 'object' ? (v as Record<string, unknown>)[k] : undefined), vars);
    if (value === undefined || value === null || value === '') throw new TemplateError(`no value for {{${path}}}`);
    return opts.html ? escapeHtml(String(value)) : String(value);
  });
}

export interface SendFacts {
  channel: Channel;
  category: Category;
  automated: boolean;                 // no staff member pressed "send"
  suppressedScopes: string[];         // active comm.suppression scopes for this address
  consent: Partial<Record<'sms_marketing' | 'email_marketing' | 'sms_transactional', boolean>>; // latest answer per type
  existingCustomer: boolean;          // a customer we do business with (transactional relationship)
  campaignApproved: boolean;          // SMS: the sending number's A2P 10DLC campaign is approved
  collectionsSentThisWeek: number;    // SMS collections texts to this number in the last 7 days
  settings: { quietStart: string; quietEnd: string; maxCollectionsPerWeek: number; collectionsDays: number[] }; // 'HH:MM[:SS]', ISO weekdays
  timeZone: string;                   // the recipient's, else the dealership's
  now: Date;
}
export type SendDecision =
  | { ok: true; consentBasis: ConsentBasis; sendAt: Date | null }   // sendAt: pushed past quiet hours
  | { ok: false; reason: BlockReason };

export function canSend(f: SendFacts): SendDecision {
  // 1. do-not-contact list: everything, or this kind of message
  if (f.suppressedScopes.some((s) => s === 'all' || s === f.category)) return { ok: false, reason: 'suppressed' };

  // 2. consent
  let consentBasis: ConsentBasis;
  if (f.category === 'account') consentBasis = 'not_required';
  else if (f.category === 'marketing') {
    if (f.consent[f.channel === 'sms' ? 'sms_marketing' : 'email_marketing'] !== true) return { ok: false, reason: 'no_consent' };
    consentBasis = 'express_written';
  } else if (f.category === 'collections' && f.channel === 'sms') {
    // prior express consent, captured at contract signing
    if (f.consent.sms_transactional !== true) return { ok: false, reason: 'no_consent' };
    consentBasis = 'express';
  } else {
    if (!f.existingCustomer) return { ok: false, reason: 'no_relationship' };
    if (f.channel === 'sms' && f.consent.sms_transactional === false) return { ok: false, reason: 'no_consent' };
    consentBasis = 'transactional_relationship';
  }

  // 3. US carriers filter automated and bulk texts from numbers without an approved A2P 10DLC campaign
  if (f.channel === 'sms' && !f.campaignApproved && (f.automated || f.category === 'marketing')) {
    return { ok: false, reason: 'a2p_not_approved' };
  }

  // 4. collections texts: weekly cap
  if (f.category === 'collections' && f.channel === 'sms' && f.collectionsSentThisWeek >= f.settings.maxCollectionsPerWeek) {
    return { ok: false, reason: 'frequency_cap' };
  }

  // 5. quiet hours (and allowed days for collections): reschedule, don't drop
  if (f.category === 'marketing' || f.category === 'collections') {
    const days = f.category === 'collections' ? f.settings.collectionsDays : null;
    const at = nextAllowed(f.now, f.timeZone, f.settings.quietStart, f.settings.quietEnd, days);
    return { ok: true, consentBasis, sendAt: at.getTime() === f.now.getTime() ? null : at };
  }
  return { ok: true, consentBasis, sendAt: null };
}

const minutes = (hhmm: string) => Number(hhmm.slice(0, 2)) * 60 + Number(hhmm.slice(3, 5));
const WEEKDAY: Record<string, number> = { Mon: 1, Tue: 2, Wed: 3, Thu: 4, Fri: 5, Sat: 6, Sun: 7 };

/** The first minute, from `now`, outside quiet hours (and on an allowed weekday), in the given time zone. */
export function nextAllowed(now: Date, timeZone: string, quietStart: string, quietEnd: string, days: number[] | null): Date {
  const fmt = new Intl.DateTimeFormat('en-US', { timeZone, hourCycle: 'h23', hour: '2-digit', minute: '2-digit', weekday: 'short' });
  const start = minutes(quietStart), end = minutes(quietEnd);
  const allowed = (d: Date) => {
    const p = Object.fromEntries(fmt.formatToParts(d).map((x) => [x.type, x.value]));
    const m = Number(p.hour) * 60 + Number(p.minute);
    const quiet = start === end ? false : start < end ? m >= start && m < end : m >= start || m < end;
    return !quiet && (!days || days.includes(WEEKDAY[p.weekday!]!));
  };
  if (allowed(now)) return now;
  // walk forward minute by minute (correct across DST changes); a week covers every allowed-days setting
  const t = new Date(Math.ceil(now.getTime() / 60_000) * 60_000);
  for (let i = 0; i < 8 * 24 * 60; i++, t.setTime(t.getTime() + 60_000)) if (allowed(t)) return new Date(t);
  throw new Error('no allowed sending time in the next 8 days'); // e.g. collections allowed on no day
}

