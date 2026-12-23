// SPDX-License-Identifier: AGPL-3.0-or-later
// Provider webhooks (public, no session). Every request is checked: Twilio's X-Twilio-Signature (the rooftop's
// auth token, the exact public URL) and SendGrid's signed event webhook (the rooftop's verification key).
// Each event is stored in comm.message_event (append-only, once per provider event id); one that fails the
// check is stored with signature_valid = false and does nothing else.
//   /webhooks/twilio/status   delivery updates for the texts we send (the worker asks Twilio for them per message)
//   /webhooks/twilio/sms      incoming texts: STOP / START / HELP, and replies kept for the inbox
//   /webhooks/sendgrid/events delivered, bounced, opened, spam report, unsubscribe
//   /webhooks/sendgrid/inbound customers' email replies (Inbound Parse, checked with the server's SENDGRID_INBOUND_PUBLIC_KEY, or
//                              /webhooks/sendgrid/inbound/<SENDGRID_INBOUND_SECRET> where the SendGrid plan can't sign them)
// shortcut: the work is done inside the request (a few row updates, no outside calls: a HELP answer is only
// queued); move it to a worker job if providers start timing out on us.
import { createLocalCipher } from '@dmsamurai/shared/crypto';
import { serverDefault } from '@dmsamurai/shared/providers';
import {
  emailAddress, htmlText, keyword, laterStatus, repliedMessageId, sendgridOutcome, stripQuoted, TWILIO_OPTED_OUT, twilioStatus,
  validSendgrid, validTwilio, type SendgridEvent,
} from '@dmsamurai/shared/webhooks';
import { createHash, randomUUID, timingSafeEqual } from 'node:crypto';
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import type pg from 'pg';
import { send } from './comm.js';
import { pool } from './db.js';
import { kysely } from './kysely.js';

const cipher = createLocalCipher();
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const EMPTY_TWIML = '<?xml version="1.0" encoding="UTF-8"?><Response></Response>';

/** The URL the provider signed: the address it was told to call (PUBLIC_URL), not what the proxy passed on. */
const publicUrl = (req: FastifyRequest) => `${(process.env.PUBLIC_URL ?? '').replace(/\/$/, '')}${req.url}`;

function dealershipFor(provider: 'twilio' | 'sendgrid' | 'smtp', ids: { messageId?: string; providerMessageId?: string; toPhone?: string }) {
  return pool.query<{ id: string | null }>('SELECT comm.webhook_dealership($1, $2, $3, $4) AS id',
    [provider, ids.messageId && UUID.test(ids.messageId) ? ids.messageId : null, ids.providerMessageId || null, ids.toPhone || null])
    .then((r) => r.rows[0]!.id);
}

/** One transaction, as the rooftop (or as nobody, for an event we can't place: it can then only be stored). */
async function tx<T>(dealershipId: string | null, fn: (db: pg.PoolClient) => Promise<T>): Promise<T> {
  const db = await pool.connect();
  try {
    await db.query('BEGIN');
    if (dealershipId) await db.query("SELECT set_config('app.dealership_id', $1, true)", [dealershipId]);
    const out = await fn(db);
    await db.query('COMMIT');
    return out;
  } catch (err) {
    await db.query('ROLLBACK').catch(() => {});
    throw err;
  } finally {
    db.release();
  }
}

/** The rooftop's own secret for a provider, else the server's default. */
async function secretFor(db: pg.PoolClient | null, provider: 'twilio'): Promise<string> {
  if (db) {
    const { rows: [own] } = await db.query<{ secret_encrypted: Buffer; status: string }>(
      'SELECT secret_encrypted, status FROM platform.integration_credential WHERE provider = $1', [provider]);
    if (own && own.status !== 'disabled') return (JSON.parse(cipher.decrypt(own.secret_encrypted)) as { secret: string }).secret;
  }
  return serverDefault(provider)?.secret ?? '';
}

/** Stores the event; false when this event was already stored (providers retry), so it's done once.
 *  One that fails the signature check gets an id of its own, so a forgery can't take the real event's place. */
async function storeEvent(db: pg.PoolClient, e: {
  provider: 'twilio' | 'sendgrid'; eventId: string; providerMessageId: string | null; messageId: string | null;
  type: string; payload: unknown; valid: boolean; occurredAt?: Date | null;
}) {
  // no ON CONFLICT: row-level security then wants the row readable, and one not yet linked to a message isn't
  await db.query('SAVEPOINT event');
  try {
    await db.query(
      `INSERT INTO comm.message_event (provider, provider_event_id, provider_message_id, message_id, event_type, payload, signature_valid, occurred_at)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`,
      [e.provider, e.valid ? e.eventId : `invalid:${randomUUID()}:${e.eventId}`, e.providerMessageId, e.messageId, e.type, JSON.stringify(e.payload), e.valid, e.occurredAt ?? null]);
    await db.query('RELEASE SAVEPOINT event');
    return true;
  } catch (err) {
    await db.query('ROLLBACK TO SAVEPOINT event');
    if ((err as { code?: string }).code === '23505') return false; // (provider, provider_event_id) already stored
    throw err;
  }
}

/** Puts an address on the rooftop's do-not-contact list (once). */
function suppress(db: pg.PoolClient, channel: 'sms' | 'email', address: string, reason: string, sourceMessageId: string | null, customerId: string | null) {
  return db.query(
    `INSERT INTO comm.suppression (dealership_id, channel, address, scope, reason, source_message_id, customer_id)
     VALUES (platform.current_dealership_id(), $1, $2, 'all', $3, $4, $5)
     ON CONFLICT (dealership_id, channel, address, scope) WHERE lifted_at IS NULL DO NOTHING`,
    [channel, address, reason, sourceMessageId, customerId]);
}

interface Sent { id: string; status: string; customer_id: string | null; to_address: string }

/** Moves an outbound message's status forward (never back), with the time it was delivered. */
async function advance(db: pg.PoolClient, m: Sent, status: string, error?: { code: string; message: string }) {
  if (!laterStatus(m.status, status)) return;
  await db.query(
    `UPDATE comm.message SET status = $2, delivered_at = CASE WHEN $2 = 'delivered' THEN now() ELSE delivered_at END,
            error_code = coalesce($3, error_code), error_message = coalesce($4, error_message) WHERE id = $1`,
    [m.id, status, error?.code ?? null, error?.message ?? null]);
}

type Form = Record<string, string>;
const form = (req: FastifyRequest): Form => (req.body && typeof req.body === 'object' && !Buffer.isBuffer(req.body) ? req.body as Form : {});

async function twilioStatusUpdate(req: FastifyRequest, reply: FastifyReply) {
  const p = form(req);
  const sid = p.MessageSid ?? p.SmsSid ?? '';
  const d = sid ? await dealershipFor('twilio', { providerMessageId: sid }) : null;
  const valid = await tx(d, async (db) => {
    const valid = validTwilio(await secretFor(d ? db : null, 'twilio'), publicUrl(req), p, req.headers['x-twilio-signature'] as string | undefined);
    const { rows: [m] } = d
      ? await db.query<Sent>(`SELECT id, status, customer_id, to_address FROM comm.message WHERE provider = 'twilio' AND provider_message_id = $1`, [sid])
      : { rows: [] as Sent[] };
    const fresh = await storeEvent(db, {
      provider: 'twilio', eventId: `${sid}:${p.MessageStatus ?? ''}`, providerMessageId: sid || null, messageId: valid ? m?.id ?? null : null,
      type: p.MessageStatus ?? 'unknown', payload: p, valid,
    });
    if (!valid || !fresh || !m) return valid;
    const status = twilioStatus(p.MessageStatus ?? '');
    const code = p.ErrorCode || '';
    if (status) {
      await advance(db, m, status, code ? {
        code, message: code === TWILIO_OPTED_OUT ? 'The customer replied STOP to this number, so Twilio no longer texts them.'
          : `Twilio couldn't deliver it (error ${code}).`,
      } : undefined);
    }
    if (code === TWILIO_OPTED_OUT) await suppress(db, 'sms', m.to_address, 'stop_keyword', m.id, m.customer_id);
    return valid;
  });
  return reply.code(valid ? 200 : 403).type('text/xml').send(EMPTY_TWIML);
}

async function twilioIncoming(req: FastifyRequest, reply: FastifyReply) {
  const p = form(req);
  const sid = p.MessageSid ?? p.SmsSid ?? '';
  const d = p.To ? await dealershipFor('twilio', { toPhone: p.To }) : null;
  const help = await tx(d, async (db) => {
    const valid = validTwilio(await secretFor(d ? db : null, 'twilio'), publicUrl(req), p, req.headers['x-twilio-signature'] as string | undefined);
    if (!valid || !d || !sid || !p.From) {
      await storeEvent(db, { provider: 'twilio', eventId: sid, providerMessageId: sid || null, messageId: null, type: 'inbound', payload: p, valid: false });
      return { valid: false } as const;
    }
    const from = p.From, body = p.Body ?? '';
    const { rows: [sender] } = await db.query<{ id: string }>(
      `SELECT id FROM comm.sender_identity WHERE channel = 'sms' AND phone_e164 = $1 AND is_active`, [p.To]);
    // the customer with this number (the newest, if two share it)
    const { rows: [who] } = await db.query<{ id: string }>(
      `SELECT c.id FROM master.customer_contact_point cp JOIN master.customer c ON c.id = cp.customer_id
        WHERE cp.channel <> 'email' AND cp.value = $1 ORDER BY c.created_at DESC LIMIT 1`, [from]);
    const customerId = who?.id ?? null;
    const media = Array.from({ length: Number(p.NumMedia) || 0 }, (_, i) => p[`MediaUrl${i}`]).filter((u): u is string => !!u);
    // the message itself is the guard against Twilio retrying: it's stored once per MessageSid
    const { rows: [msg] } = await db.query<{ id: string }>(
      `INSERT INTO comm.message (dealership_id, channel, direction, provider, customer_id, sender_identity_id, from_address, to_address,
                                 category, purpose, body, media_urls, status, provider_message_id, sent_at)
       VALUES (platform.current_dealership_id(), 'sms', 'inbound', 'twilio', $1, $2, $3, $4, 'transactional', 'inbound', $5, $6, 'received', $7, now())
       ON CONFLICT (provider, provider_message_id) WHERE provider_message_id IS NOT NULL DO NOTHING RETURNING id`,
      [customerId, sender!.id, from, p.To, body, media.length ? media : null, sid]);
    if (!msg) return { valid: true } as const; // already handled
    await storeEvent(db, { provider: 'twilio', eventId: sid, providerMessageId: sid, messageId: msg.id, type: 'inbound', payload: p, valid: true });
    const { rows: [conv] } = await db.query<{ id: string }>(
      `INSERT INTO comm.conversation (dealership_id, channel, customer_id, customer_address, sender_identity_id, unread_count, last_message_at)
       VALUES (platform.current_dealership_id(), 'sms', $1, $2, $3, 1, now())
       ON CONFLICT (sender_identity_id, customer_address) DO UPDATE
         SET unread_count = conversation.unread_count + 1, last_message_at = now(), status = 'open',
             customer_id = coalesce(conversation.customer_id, EXCLUDED.customer_id)
       RETURNING id`, [customerId, from, sender!.id]);
    await db.query('UPDATE comm.message SET conversation_id = $2 WHERE id = $1', [msg.id, conv!.id]);

    const kw = keyword(body);
    if (kw === 'stop') {
      await suppress(db, 'sms', from, 'stop_keyword', msg.id, customerId);
      if (customerId) {
        await db.query(
          `INSERT INTO master.customer_consent (customer_id, consent_type, granted, captured_via)
           VALUES ($1, 'sms_transactional', false, 'sms_keyword'), ($1, 'sms_marketing', false, 'sms_keyword')`, [customerId]);
        // ticks "Do not contact" on their page; START doesn't untick it (staff do, so a box they ticked themselves stays)
        await db.query('UPDATE master.customer SET do_not_contact = true, updated_at = now() WHERE id = $1', [customerId]);
      }
    } else if (kw === 'start') {
      await db.query(
        `UPDATE comm.suppression SET lifted_at = now(), lifted_reason = 'The customer texted ' || $2
          WHERE channel = 'sms' AND address = $1 AND reason = 'stop_keyword' AND lifted_at IS NULL`, [from, body.trim().toUpperCase()]);
      // undo the STOP for account texts only: marketing texts need written consent again
      if (customerId) {
        await db.query(
          `INSERT INTO master.customer_consent (customer_id, consent_type, granted, captured_via)
           SELECT $1, 'sms_transactional', true, 'sms_keyword'
            WHERE (SELECT granted FROM master.customer_consent WHERE customer_id = $1 AND consent_type = 'sms_transactional'
                    ORDER BY captured_at DESC LIMIT 1) = false`, [customerId]);
      }
    } else if (kw === 'help') {
      const { rows: [r] } = await db.query<{ name: string; phone: string | null }>(
        'SELECT name, phone FROM platform.dealership WHERE id = platform.current_dealership_id()');
      // queued like any text (the worker sends it); "account" because it answers their own request
      await send(kysely(db), d, {
        channel: 'sms', to: from, purpose: 'manual', category: 'account', customerId, sentBy: null,
        body: `${r!.name}: ${r!.phone ? `for help call ${r!.phone}.` : 'reply here and we will get back to you.'} Reply STOP to stop texts.`,
      });
    }
    return { valid: true } as const;
  });
  return reply.code(help.valid ? 200 : 403).type('text/xml').send(EMPTY_TWIML);
}

async function sendgridEvents(req: FastifyRequest, reply: FastifyReply) {
  const raw = Buffer.isBuffer(req.body) ? req.body : Buffer.from('');
  let events: SendgridEvent[];
  try {
    events = JSON.parse(raw.toString('utf8'));
    if (!Array.isArray(events)) throw new Error('not a list');
  } catch {
    return reply.code(400).send({ error: 'invalid_input' });
  }
  const sig = req.headers['x-twilio-email-event-webhook-signature'] as string | undefined;
  const ts = req.headers['x-twilio-email-event-webhook-timestamp'] as string | undefined;
  const serverKey = process.env.SENDGRID_WEBHOOK_PUBLIC_KEY ?? '';

  // one batch may hold several rooftops' events (a server-wide SendGrid account): each is checked with its rooftop's key
  const byDealership = new Map<string | null, SendgridEvent[]>();
  for (const e of events) {
    const xId = e.sg_message_id?.split('.')[0];
    const d = await dealershipFor('sendgrid', { messageId: e.ds_message_id, providerMessageId: xId });
    byDealership.set(d, [...(byDealership.get(d) ?? []), e]);
  }
  let anyValid = false;
  for (const [d, list] of byDealership) {
    await tx(d, async (db) => {
      const { rows: [s] } = d
        ? await db.query<{ key: string | null }>('SELECT sendgrid_webhook_public_key AS key FROM comm.settings WHERE dealership_id = $1', [d])
        : { rows: [] as { key: string | null }[] };
      const valid = validSendgrid(s?.key ?? '', raw, sig, ts) || validSendgrid(serverKey, raw, sig, ts);
      anyValid ||= valid;
      for (const e of list) {
        const xId = e.sg_message_id?.split('.')[0] ?? null;
        const { rows: [m] } = d
          ? await db.query<Sent>(
            `SELECT id, status, customer_id, to_address FROM comm.message
              WHERE provider = 'sendgrid' AND (id = $1 OR provider_message_id = $2) LIMIT 1`,
            [e.ds_message_id && UUID.test(e.ds_message_id) ? e.ds_message_id : null, xId])
          : { rows: [] as Sent[] };
        const fresh = await storeEvent(db, {
          provider: 'sendgrid', eventId: e.sg_event_id ?? `${e.sg_message_id ?? ''}:${e.event}:${e.timestamp ?? ''}`,
          providerMessageId: xId, messageId: valid ? m?.id ?? null : null, type: String(e.event ?? 'unknown'), payload: e, valid,
          occurredAt: typeof e.timestamp === 'number' ? new Date(e.timestamp * 1000) : null,
        });
        if (!valid || !fresh || !m) continue;
        const out = sendgridOutcome(e);
        if (out.status) {
          await advance(db, m, out.status, out.status === 'bounced' || out.status === 'dropped'
            ? { code: String(e.type ?? e.event), message: e.reason ?? `SendGrid: ${e.event}` } : undefined);
        }
        if (out.suppress) await suppress(db, 'email', (e.email ?? m.to_address).trim().toLowerCase(), out.suppress, m.id, m.customer_id);
      }
    });
  }
  return reply.code(anyValid || !events.length ? 200 : 403).send({ ok: anyValid });
}

/** The URL's secret is the server's SENDGRID_INBOUND_SECRET (32+ characters): weaker than a signature (anyone who sees the URL
 *  can post), so it's for SendGrid accounts that can't sign Inbound Parse. */
function secretMatches(given: string | undefined) {
  const secret = Buffer.from(process.env.SENDGRID_INBOUND_SECRET ?? '');
  const g = Buffer.from(given ?? '');
  return secret.length >= 32 && g.length === secret.length && timingSafeEqual(g, secret);
}

// A customer's email reply. The reply domain's MX points at SendGrid, which posts each email here as a form (multipart),
// signed like the event webhook. The To address (m-<message id>@INBOUND_EMAIL_DOMAIN) says which email it answers.
async function sendgridInbound(req: FastifyRequest, reply: FastifyReply) {
  const raw = Buffer.isBuffer(req.body) ? req.body : Buffer.from('');
  let form: FormData;
  try {
    form = await new Response(new Uint8Array(raw), { headers: { 'content-type': String(req.headers['content-type'] ?? '') } }).formData();
  } catch {
    return reply.code(400).send({ error: 'invalid_input' });
  }
  const field = (k: string) => { const v = form.get(k); return typeof v === 'string' ? v : ''; };
  const json = <T>(k: string, fallback: T): T => { try { return JSON.parse(field(k)) as T; } catch { return fallback; } };
  const valid = validSendgrid(process.env.SENDGRID_INBOUND_PUBLIC_KEY ?? '', raw,
    req.headers['x-twilio-email-event-webhook-signature'] as string | undefined, req.headers['x-twilio-email-event-webhook-timestamp'] as string | undefined)
    || secretMatches((req.params as { secret?: string }).secret);
  const envelope = json<{ to?: string[]; from?: string }>('envelope', {});
  const answers = repliedMessageId([...(envelope.to ?? []), field('to')], process.env.INBOUND_EMAIL_DOMAIN || undefined);
  // the email it answers was sent through SendGrid or plain SMTP: either way the reply comes here
  const d = answers ? (await dealershipFor('sendgrid', { messageId: answers })) ?? (await dealershipFor('smtp', { messageId: answers })) : null;
  const headerId = /^message-id:\s*(\S+)/im.exec(field('headers'))?.[1];
  const from = emailAddress(envelope.from || field('from'));
  const files = Object.values(json<Record<string, { filename?: string }>>('attachment-info', {})).map((f) => f.filename ?? 'file');

  const ok = await tx(d, async (db) => {
    const fresh = await storeEvent(db, {
      provider: 'sendgrid', eventId: `inbound:${headerId ?? createHash('sha256').update(raw).digest('hex')}`, providerMessageId: null,
      messageId: valid && d ? answers : null, type: 'inbound', valid,
      payload: { from, to: field('to'), subject: field('subject'), envelope, spam_score: field('spam_score'), spf: field('SPF'), dkim: field('dkim'), files },
    });
    if (!valid || !fresh || !d) return valid;
    const { rows: [orig] } = await db.query<{ customer_id: string | null; sender_identity_id: string | null; to_address: string }>(
      `SELECT customer_id, sender_identity_id, to_address FROM comm.message WHERE id = $1 AND channel = 'email'`, [answers]);
    if (!orig) return valid;
    const customerId = orig.customer_id ?? (await db.query<{ id: string }>(
      `SELECT cp.customer_id AS id FROM master.customer_contact_point cp JOIN master.customer c ON c.id = cp.customer_id
        WHERE cp.channel = 'email' AND lower(cp.value) = $1 ORDER BY c.created_at DESC LIMIT 1`, [from])).rows[0]?.id ?? null;
    let body = stripQuoted(field('text') || htmlText(field('html'))) || '(no text)';
    if (files.length) body += `\n\n(${files.length === 1 ? 'An attachment' : `${files.length} attachments`} not shown here: ${files.join(', ')})`;
    const { rows: [msg] } = await db.query<{ id: string }>(
      `INSERT INTO comm.message (dealership_id, channel, direction, provider, customer_id, sender_identity_id, from_address, to_address,
                                 category, purpose, subject, body, status, sent_at, related_type, related_id)
       VALUES (platform.current_dealership_id(), 'email', 'inbound', 'sendgrid', $1, $2, $3, $4, 'transactional', 'inbound', $5, $6, 'received', now(),
               'comm_message', $7) RETURNING id`,
      [customerId, orig.sender_identity_id, from || orig.to_address, field('to').slice(0, 500), field('subject').slice(0, 500) || null, body.slice(0, 20_000), answers]);
    // its conversation (by the sending address the customer wrote back to), one more unread
    const { rows: [conv] } = await db.query<{ id: string }>(
      `INSERT INTO comm.conversation (dealership_id, channel, customer_id, customer_address, sender_identity_id, unread_count, last_message_at)
       SELECT platform.current_dealership_id(), 'email', $1, $2, s, 1, now()
         FROM coalesce($3::uuid, (SELECT default_email_sender_id FROM comm.settings WHERE dealership_id = platform.current_dealership_id())) s
        WHERE s IS NOT NULL
       ON CONFLICT (sender_identity_id, customer_address) DO UPDATE
         SET unread_count = conversation.unread_count + 1, last_message_at = now(), status = 'open',
             customer_id = coalesce(conversation.customer_id, EXCLUDED.customer_id)
       RETURNING id`, [customerId, from || orig.to_address, orig.sender_identity_id]);
    if (conv) await db.query('UPDATE comm.message SET conversation_id = $2 WHERE id = $1', [msg!.id, conv.id]);
    return valid;
  });
  return reply.code(ok ? 200 : 403).send({ ok });
}

export function registerWebhookRoutes(app: FastifyInstance) {
  // its own scope: Twilio posts forms, and SendGrid's signature covers the raw JSON bytes, so neither is parsed the usual way
  void app.register(async (w) => {
    w.addContentTypeParser('application/x-www-form-urlencoded', { parseAs: 'string' },
      (_req, body, done) => done(null, Object.fromEntries(new URLSearchParams(body as string))));
    w.addContentTypeParser('application/json', { parseAs: 'buffer' }, (_req, body, done) => done(null, body));
    w.post('/webhooks/twilio/status', twilioStatusUpdate);
    w.post('/webhooks/twilio/sms', twilioIncoming);
    w.post('/webhooks/sendgrid/events', sendgridEvents);
    // the email itself, kept as bytes: the signature covers them (up to SendGrid's 30 MB)
    if (w.hasContentTypeParser('multipart/form-data')) w.removeContentTypeParser('multipart/form-data');
    w.addContentTypeParser('multipart/form-data', { parseAs: 'buffer', bodyLimit: 30 * 1024 * 1024 }, (_req, body, done) => done(null, body));
    w.post('/webhooks/sendgrid/inbound', { bodyLimit: 30 * 1024 * 1024 }, sendgridInbound);
    // logLevel warn: the request log line would write the secret in the URL to the logs
    w.post('/webhooks/sendgrid/inbound/:secret', { bodyLimit: 30 * 1024 * 1024, logLevel: 'warn' }, sendgridInbound);
  });
}
