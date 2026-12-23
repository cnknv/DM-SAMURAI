// SPDX-License-Identifier: AGPL-3.0-or-later
// comm.send(): the one way any message leaves DM Samurai (used by the API and the worker). It renders the template, asks canSend(), and
// inserts comm.message (queued, scheduled or blocked, with the reason) plus an outbox event, in the
// caller's transaction. It never calls Twilio or SendGrid: the worker sends queued messages.
import { sql, type Kysely } from 'kysely';
import { canSend, renderTemplate, type Category, type Channel } from './comm.js';
import type { DB } from './db-types.js';
import { serverDefault } from './providers.js';

/** The rooftop's messaging settings; created on first use, with a channel on when the server has defaults for it. */
export async function settingsRow(k: Kysely<DB>, dealershipId: string) {
  await k.insertInto('comm.settings').values({
    dealership_id: dealershipId,
    email_enabled: !!(serverDefault('smtp') || serverDefault('sendgrid')),
    email_provider: !serverDefault('smtp') && serverDefault('sendgrid') ? 'sendgrid' : 'smtp',
    sms_enabled: !!serverDefault('twilio'),
  }).onConflict((oc) => oc.column('dealership_id').doNothing()).execute();
  return k.selectFrom('comm.settings').selectAll().where('dealership_id', '=', dealershipId).executeTakeFirstOrThrow();
}

/** messages that carry a one-time password link: the worker removes it from the stored body after sending */
const LINK_PURPOSES = ['staff_invite', 'password_reset'];

export interface SendRequest {
  channel: Channel;
  to: string;                       // E.164 number or email address
  purpose: string;                  // comm.message.purpose
  template?: string;                // template code; else subject + body as given (staff-written)
  vars?: Record<string, unknown>;   // dealership.* is filled in
  subject?: string;
  body?: string;
  category?: Category;              // for staff-written messages; templates carry their own
  customerId?: string | null;
  related?: { type: string; id: string };
  sentBy: string | null;            // app_user id; null = automated
}
export interface SendOutcome { id: string; status: 'queued' | 'scheduled' | 'blocked'; blockedReason: string | null; scheduledFor: Date | null }

export async function send(k: Kysely<DB>, dealershipId: string, r: SendRequest): Promise<SendOutcome> {
  const settings = await settingsRow(k, dealershipId);
  const dealership = await k.selectFrom('platform.dealership').select(['name', 'phone', 'timezone']).where('id', '=', dealershipId).executeTakeFirstOrThrow();
  const customer = r.customerId
    ? await k.selectFrom('master.customer').select(['id', 'preferred_language']).where('id', '=', r.customerId).executeTakeFirst()
    : undefined;
  const to = r.channel === 'email' ? r.to.trim().toLowerCase() : r.to;

  // 1. render: the dealer's own copy, else the built-in default; the customer's language, else English
  let { subject = null, body = '', category = 'transactional' } = r as { subject?: string | null; body?: string; category?: Category };
  let template: { id: string; version: number } | null = null;
  if (r.template) {
    const lang = customer?.preferred_language === 'es' ? 'es' : 'en';
    const t = await k.selectFrom('comm.message_template').selectAll()
      .where('code', '=', r.template).where('channel', '=', r.channel).where('locale', 'in', [lang, 'en']).where('is_active', '=', true)
      .orderBy(sql`locale = ${lang}`, 'desc').orderBy(sql`dealership_id IS NULL`).executeTakeFirst();
    if (!t) throw new Error(`no ${r.channel} template "${r.template}"`);
    const vars = { ...r.vars, dealership: { name: dealership.name, phone: dealership.phone ?? '', ...(r.vars?.dealership as object) } };
    subject = t.subject ? renderTemplate(t.subject, vars) : null;
    body = renderTemplate(t.body_text, vars);
    category = t.category as Category;
    template = { id: t.id, version: t.version };
  }
  if (category === 'marketing' && r.channel === 'sms') body = `${body}\n${settings.stop_footer_sms}`;

  // 2. who it comes from, and whether this rooftop can send on this channel at all
  let provider: 'twilio' | 'sendgrid' | 'smtp' = r.channel === 'sms' ? 'twilio' : settings.email_provider as 'sendgrid' | 'smtp';
  const own = await k.selectFrom('platform.integration_credential').select('status').where('provider', '=', provider).executeTakeFirst();
  const credentials = (own && own.status !== 'disabled') || !!serverDefault(provider);
  const senderId = r.channel === 'sms' ? settings.default_sms_sender_id : settings.default_email_sender_id;
  const sender = senderId
    ? await k.selectFrom('comm.sender_identity').selectAll().where('id', '=', senderId).where('is_active', '=', true).executeTakeFirst()
    : undefined;
  const from = r.channel === 'sms' ? sender?.phone_e164 : sender?.email_address ?? serverDefault(provider)?.from;
  const enabled = r.channel === 'sms' ? settings.sms_enabled : settings.email_enabled;

  // 3. the rules
  let decision: ReturnType<typeof canSend>;
  if (!enabled || !credentials || !from) decision = { ok: false, reason: 'not_configured' };
  else {
    const [suppressions, consents, recent, askedUs] = await Promise.all([
      k.selectFrom('comm.suppression').select('scope').where('channel', '=', r.channel).where('address', '=', to).where('lifted_at', 'is', null).execute(),
      customer
        ? k.selectFrom('master.customer_consent').distinctOn('consent_type').select(['consent_type', 'granted'])
          .where('customer_id', '=', customer.id).orderBy('consent_type').orderBy('captured_at', 'desc').execute()
        : [],
      category === 'collections'
        ? k.selectFrom('comm.message').select((eb) => eb.fn.countAll<string>().as('n')).where('direction', '=', 'outbound')
          .where('channel', '=', r.channel).where('to_address', '=', to).where('category', '=', 'collections')
          .where('status', 'not in', ['blocked', 'canceled', 'failed']).where('queued_at', '>', sql<Date>`now() - interval '7 days'`).executeTakeFirstOrThrow()
        : { n: '0' },
      // someone who texted us first may get a reply typed by staff, saved as a lead or not
      !customer && r.sentBy !== null && r.channel === 'sms'
        ? k.selectFrom('comm.message').select('id').where('direction', '=', 'inbound').where('channel', '=', 'sms')
          .where('from_address', '=', to).limit(1).executeTakeFirst()
        : undefined,
    ]);
    decision = canSend({
      channel: r.channel, category, automated: r.sentBy === null,
      suppressedScopes: suppressions.map((s) => s.scope),
      consent: Object.fromEntries(consents.map((c) => [c.consent_type, c.granted])),
      existingCustomer: !!customer || !!askedUs,
      campaignApproved: sender?.a2p_campaign_status === 'approved',
      collectionsSentThisWeek: Number(recent.n),
      settings: {
        quietStart: settings.quiet_hours_start, quietEnd: settings.quiet_hours_end,
        maxCollectionsPerWeek: settings.collections_max_texts_per_week, collectionsDays: settings.collections_allowed_days,
      },
      timeZone: dealership.timezone, // shortcut: no per-customer time zone yet, so the dealership's; add one when customers span zones
      now: new Date(),
    });
  }

  // 4. record it, sent or not: a blocked message says why
  const status = !decision.ok ? 'blocked' : decision.sendAt ? 'scheduled' : 'queued';
  const scheduledFor = decision.ok ? decision.sendAt : null;
  // a blocked invite or reset email must not keep its password link (the database keeps only its hash)
  if (!decision.ok && LINK_PURPOSES.includes(r.purpose)) body = body.replace(/#[A-Za-z0-9_-]{20,}/g, '#(link removed)');
  const { id } = await k.insertInto('comm.message').values({
    dealership_id: dealershipId, channel: r.channel, direction: 'outbound', provider,
    customer_id: customer?.id ?? null, sender_identity_id: sender?.id ?? null,
    from_address: from ?? '', to_address: to, category, purpose: r.purpose,
    template_id: template?.id ?? null, template_version: template?.version ?? null, subject, body,
    related_type: r.related?.type ?? null, related_id: r.related?.id ?? null,
    consent_basis: decision.ok ? decision.consentBasis : null, status,
    blocked_reason: decision.ok ? null : decision.reason, scheduled_for: scheduledFor, sent_by: r.sentBy,
  }).returning('id').executeTakeFirstOrThrow();
  if (decision.ok) {
    await k.insertInto('platform.outbox_event').values({
      dealership_id: dealershipId, event_type: 'comm.message_queued', aggregate_type: 'comm_message', aggregate_id: id,
      payload: JSON.stringify({ channel: r.channel, purpose: r.purpose, scheduledFor }),
    }).execute();
  }
  return { id, status, blockedReason: decision.ok ? null : decision.reason, scheduledFor };
}
