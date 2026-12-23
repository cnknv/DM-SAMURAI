// SPDX-License-Identifier: AGPL-3.0-or-later
// What the provider webhooks need that isn't database work: signature checks, opt-out keywords, and how a
// provider's delivery event changes a message's status. Pure functions, tested in webhooks.test.ts.
import { createHmac, createPublicKey, timingSafeEqual, verify } from 'node:crypto';

/** Twilio's X-Twilio-Signature: base64 HMAC-SHA1 of the exact public URL followed by each POST field (sorted by name) and its value. */
export function twilioSignature(authToken: string, url: string, params: Record<string, string>): string {
  const data = url + Object.keys(params).sort().map((k) => k + params[k]).join('');
  return createHmac('sha1', authToken).update(data, 'utf8').digest('base64');
}

export function validTwilio(authToken: string, url: string, params: Record<string, string>, header: string | undefined): boolean {
  if (!authToken || !header) return false;
  const want = Buffer.from(twilioSignature(authToken, url, params));
  const got = Buffer.from(header);
  return want.length === got.length && timingSafeEqual(want, got);
}

/** SendGrid's signed event webhook: an ECDSA (P-256, SHA-256) signature of the timestamp header followed by the raw body.
 *  The public key is the base64 one SendGrid shows under Mail Settings → Signed Event Webhook. */
export function validSendgrid(publicKey: string, body: Buffer, signature: string | undefined, timestamp: string | undefined): boolean {
  if (!publicKey || !signature || !timestamp) return false;
  try {
    const key = createPublicKey({ key: Buffer.from(publicKey, 'base64'), format: 'der', type: 'spki' });
    return verify('sha256', Buffer.concat([Buffer.from(timestamp, 'utf8'), body]), key, Buffer.from(signature, 'base64'));
  } catch {
    return false; // not a key, or not a signature
  }
}

export type Keyword = 'stop' | 'start' | 'help';
const KEYWORDS: Record<string, Keyword> = {
  STOP: 'stop', STOPALL: 'stop', UNSUBSCRIBE: 'stop', CANCEL: 'stop', END: 'stop', QUIT: 'stop',
  START: 'start', UNSTOP: 'start', YES: 'start',
  HELP: 'help', INFO: 'help',
};
/** The opt-out keyword a text is, if the whole text is one ("stop", " Stop. " — not "don't stop calling"). */
export function keyword(body: string): Keyword | null {
  return KEYWORDS[body.trim().replace(/[.!]+$/, '').toUpperCase()] ?? null;
}

// a status only moves forward: a late "sent" never undoes "delivered"; a failure or complaint wins over all of them
const RANK: Record<string, number> = {
  sent: 1, delivered: 2, opened: 3, clicked: 4, undelivered: 5, failed: 5, bounced: 5, dropped: 5, spam_report: 6,
};
export function laterStatus(current: string, incoming: string): boolean {
  return current in RANK && (RANK[incoming] ?? 0) > RANK[current]!;
}

/** Twilio MessageStatus → our comm.message.status (null: nothing to record, e.g. "queued" at Twilio). */
export function twilioStatus(s: string): string | null {
  return ({ sent: 'sent', delivered: 'delivered', read: 'opened', undelivered: 'undelivered', failed: 'failed' } as Record<string, string>)[s] ?? null;
}
/** Twilio's "this number replied STOP to you" error: the customer opted out through Twilio. */
export const TWILIO_OPTED_OUT = '21610';

export interface SendgridEvent {
  event: string; sg_event_id?: string; sg_message_id?: string; email?: string; timestamp?: number;
  type?: string; reason?: string; ds_message_id?: string;
}
/** SendGrid event → our status, and the do-not-contact reason it adds (if any). */
export function sendgridOutcome(e: SendgridEvent): { status: string | null; suppress: 'bounce' | 'spam_report' | 'unsubscribe_link' | null } {
  switch (e.event) {
    case 'delivered': return { status: 'delivered', suppress: null };
    case 'open': return { status: 'opened', suppress: null };
    case 'click': return { status: 'clicked', suppress: null };
    case 'dropped': return { status: 'dropped', suppress: null };
    // "blocked" is the receiving server saying no for now (reputation, content): not a dead address
    case 'bounce': return { status: 'bounced', suppress: e.type === 'blocked' ? null : 'bounce' };
    case 'spamreport': return { status: 'spam_report', suppress: 'spam_report' };
    case 'unsubscribe': case 'group_unsubscribe': return { status: null, suppress: 'unsubscribe_link' };
    default: return { status: null, suppress: null }; // processed, deferred, group_resubscribe
  }
}
