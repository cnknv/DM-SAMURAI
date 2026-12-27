// SPDX-License-Identifier: AGPL-3.0-or-later
// Admin → Integrations (owners): email by SMTP or SendGrid, texting by Twilio, per rooftop.
// Secrets (SMTP password, SendGrid API key, Twilio auth token) are encrypted with DS_MASTER_KEY before they
// are stored, and never sent back to the browser (only their last 4 characters) or logged.
// The .env values (SMTP_*, SENDGRID_*, TWILIO_*) are the server's defaults: a rooftop uses them until it
// saves its own. "Test connection" checks the credentials with the provider, outside any transaction
// (CLAUDE.md rule 7), and never sends a message: sending goes through comm.send() and the worker.
import { createLocalCipher } from '@dmsamurai/shared/crypto';
import { toE164 } from '@dmsamurai/shared/phone';
import { LOAN_NOTICES, NOTICE_CHANNELS, SERVICE_NOTICES, VISIT_NOTICES } from '@dmsamurai/shared/notify';
import {
  checkSendgrid, checkTwilio, findTwilioNumber, SENDGRID_KEY, serverDefault, TWILIO_ACCOUNT_SID, TWILIO_SERVICE_SID, type CheckResult,
} from '@dmsamurai/shared/providers';
import type { FastifyInstance } from 'fastify';
import { createPublicKey } from 'node:crypto';
import { sql, type Kysely } from 'kysely';
import type { DB } from '@dmsamurai/shared/db-types';
import nodemailer from 'nodemailer';
import { z } from 'zod';
import { send, settingsRow } from './comm.js';
import { kysely } from './kysely.js';
import { HttpError, inDealership, type Staff } from './tenant.js';
import { badInput } from './validate.js';

type Provider = 'smtp' | 'sendgrid' | 'twilio';
const PROVIDERS = ['smtp', 'sendgrid', 'twilio'] as const;
const cipher = createLocalCipher();
const isPublicKey = (v: string) => {
  try { createPublicKey({ key: Buffer.from(v, 'base64'), format: 'der', type: 'spki' }); return true; } catch { return false; }
};

function requireOwner(staff: Staff) {
  if (!staff.roles.includes('owner')) throw new HttpError(403, 'owners_only');
}
const hint = (secret: string) => (secret.length > 8 ? `…${secret.slice(-4)}` : '…');

// ---- what each provider stores: plain settings in `config`, the secret encrypted ----
interface SmtpConfig { host: string; port: number; security: 'starttls' | 'tls' | 'none'; user: string }
interface TwilioConfig { accountSid: string; messagingServiceSid: string | null }
interface Saved<C> { config: C; secret: string; status: string; lastVerifiedAt: Date | null; lastError: string | null }

async function loadSaved<C>(k: Kysely<DB>, p: Provider): Promise<Saved<C> | null> {
  const row = await k.selectFrom('platform.integration_credential')
    .select(['config', 'secret_encrypted', 'status', 'last_verified_at', 'last_error']).where('provider', '=', p).executeTakeFirst();
  if (!row) return null;
  const secret = row.secret_encrypted ? (JSON.parse(cipher.decrypt(row.secret_encrypted)) as { secret: string }).secret : '';
  return { config: row.config as C, secret, status: row.status, lastVerifiedAt: row.last_verified_at, lastError: row.last_error };
}

async function saveCredential(k: Kysely<DB>, staff: Staff, p: Provider, config: object, secret: string | undefined) {
  const before = await k.selectFrom('platform.integration_credential').select(['id', 'config']).where('provider', '=', p).executeTakeFirst();
  if (!before && !secret && p !== 'smtp') throw new HttpError(400, 'secret_required');
  const enc = secret !== undefined ? { secret_encrypted: cipher.encrypt(JSON.stringify({ secret })), secret_key_id: process.env.DS_MASTER_KEY_ID || 'k1' } : {};
  // a changed setting or secret needs a new test
  const changed = secret !== undefined || JSON.stringify(before?.config) !== JSON.stringify(config);
  if (before) {
    await k.updateTable('platform.integration_credential')
      .set({ config: JSON.stringify(config), ...enc, ...(changed ? { status: 'unverified', last_error: null } : {}) })
      .where('id', '=', before.id).execute();
  } else {
    await k.insertInto('platform.integration_credential').values({
      dealership_id: staff.dealershipId, provider: p, config: JSON.stringify(config), created_by: staff.appUserId,
      ...(secret !== undefined ? enc : { secret_encrypted: cipher.encrypt(JSON.stringify({ secret: '' })), secret_key_id: process.env.DS_MASTER_KEY_ID || 'k1' }),
    }).execute();
  }
  // the audit log names what changed, never the secret
  await audit(k, staff, before ? 'update' : 'insert', { provider: p, config, secretChanged: secret !== undefined });
}

async function audit(k: Kysely<DB>, staff: Staff, action: string, fields: object) {
  await k.insertInto('platform.audit_log').values({
    dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'integration_credential',
    record_id: staff.dealershipId, action, changed_fields: JSON.stringify(fields),
  }).execute();
}


const status = (s: Saved<unknown> | null) => (s ? { status: s.status, lastVerifiedAt: s.lastVerifiedAt, lastError: s.lastError } : null);

// ---- input ----
const optional = (max: number) => z.string().trim().max(max).optional().transform((v) => v || undefined);
const EmailInput = z.object({
  enabled: z.boolean(),
  provider: z.enum(['smtp', 'sendgrid']),
  fromName: z.string().trim().min(1).max(100),
  fromEmail: z.email().trim().toLowerCase(),
  replyTo: z.union([z.email().trim().toLowerCase(), z.literal('')]).optional(),
  smtp: z.object({
    host: z.string().trim().min(1).max(200).regex(/^[a-z0-9.-]+$/i, 'a host name like smtp.example.com'),
    port: z.number().int().min(1).max(65535),
    security: z.enum(['starttls', 'tls', 'none']),
    user: z.string().trim().max(200),
    password: optional(500),            // blank = keep the saved one
  }).optional(),
  sendgrid: z.object({
    apiKey: optional(200).refine((v) => !v || SENDGRID_KEY.test(v), 'a SendGrid API key starts with "SG."'),
    // Signed Event Webhook's verification key; '' removes it, absent keeps it
    webhookPublicKey: z.string().trim().max(500).refine((v) => !v || isPublicKey(v), 'paste the verification key SendGrid shows (a long base64 text)').optional(),
  }).optional(),
}).refine((v) => v.provider !== 'smtp' || v.smtp, { path: ['smtp'], message: 'enter the SMTP server' });

const SmsInput = z.object({
  enabled: z.boolean(),
  twilio: z.object({
    accountSid: z.string().trim().regex(TWILIO_ACCOUNT_SID, 'starts with AC, then 32 letters and digits'),
    authToken: optional(100).refine((v) => !v || /^[0-9a-f]{32}$/.test(v), 'a Twilio auth token is 32 letters and digits'),
    messagingServiceSid: z.string().trim().refine((v) => !v || TWILIO_SERVICE_SID.test(v), 'starts with MG, then 32 letters and digits')
      .transform((v) => v || null),
  }).nullable(),
});

const A2P = z.enum(['not_started', 'pending', 'approved', 'failed']);
const SenderInput = z.object({
  label: z.string().trim().min(1).max(50),
  phone: z.string().trim().max(30).transform((v, ctx) => {
    const e164 = toE164(v);
    if (!e164) ctx.addIssue({ code: 'custom', message: 'not a phone number' });
    return e164 ?? '';
  }),
  a2pBrandStatus: A2P,
  a2pCampaignStatus: A2P,
  a2pUseCase: optional(50),
  isActive: z.boolean().default(true),
});

/** Who-can-send status for comm.send()'s future caller and this screen: own settings first, then the server's. */
async function emailSenderRow(k: Kysely<DB>) {
  return k.selectFrom('comm.sender_identity').selectAll().where('channel', '=', 'email').orderBy('created_at').executeTakeFirst();
}

// the days past due a notice may go out on (the migration's CHECK allows these)
const PAST_DUE_DAYS = [1, 2, 3, 4, 5, 6, 7, 10, 14, 15, 20, 21, 30, 45, 60, 90];
// automatic notices (loans, showroom visits, service) × channels, as stored in comm.settings.auto_notices
const AUTO_NOTICES = [...LOAN_NOTICES, ...VISIT_NOTICES, ...SERVICE_NOTICES].flatMap((n) => NOTICE_CHANNELS.map((c) => `${n}.${c}`)) as [string, ...string[]];

export function registerIntegrationRoutes(app: FastifyInstance) {
  app.get('/api/admin/integrations', (req) =>
    inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const k = kysely(db);
      const settings = await settingsRow(k, staff.dealershipId);
      const [smtp, sendgrid, twilio, from, senders, rooftop] = await Promise.all([
        loadSaved<SmtpConfig>(k, 'smtp'), loadSaved<object>(k, 'sendgrid'), loadSaved<TwilioConfig>(k, 'twilio'), emailSenderRow(k),
        k.selectFrom('comm.sender_identity')
          .select(['id', 'label', 'phone_e164', 'twilio_phone_sid', 'a2p_brand_status', 'a2p_campaign_status', 'a2p_use_case', 'is_active'])
          .where('channel', '=', 'sms').orderBy('created_at').execute(),
        k.selectFrom('platform.dealership').select('phone').where('id', '=', staff.dealershipId).executeTakeFirstOrThrow(),
      ]);
      return {
        email: {
          enabled: settings.email_enabled, provider: settings.email_provider,
          from: from ? { name: from.display_name, email: from.email_address, replyTo: from.reply_to, domainVerified: from.domain_verified } : null,
          smtp: smtp ? { ...smtp.config, passwordHint: smtp.secret ? hint(smtp.secret) : null, ...status(smtp) } : null,
          sendgrid: sendgrid ? { keyHint: hint(sendgrid.secret), ...status(sendgrid) } : null,
          webhookPublicKey: settings.sendgrid_webhook_public_key,
          serverDefaults: { smtp: !!serverDefault('smtp'), sendgrid: !!serverDefault('sendgrid') },
        },
        sms: {
          enabled: settings.sms_enabled,
          twilio: twilio ? { ...twilio.config, tokenHint: hint(twilio.secret), ...status(twilio) } : null,
          serverDefault: !!serverDefault('twilio'),
          senders, defaultSenderId: settings.default_sms_sender_id,
        },
        notifications: {
          auto: settings.auto_notices, reminderDays: settings.payment_reminder_days, pastDueDays: settings.past_due_notice_days,
          visitReminderHours: settings.visit_reminder_hours, maintenanceMonths: settings.maintenance_reminder_months,
          channelsOn: { sms: settings.sms_enabled, email: settings.email_enabled },
          quietStart: settings.quiet_hours_start.slice(0, 5), quietEnd: settings.quiet_hours_end.slice(0, 5),
          rooftopPhone: !!rooftop.phone, // the loan messages give it: without it they can't be written
        },
      };
    }));

  app.post('/api/admin/integrations/email', async (req, reply) => {
    const parsed = EmailInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const k = kysely(db);
      if (v.provider === 'smtp' && v.smtp) {
        const { password, ...config } = v.smtp;
        await saveCredential(k, staff, 'smtp', config, password);
      }
      if (v.provider === 'sendgrid') {
        const has = await k.selectFrom('platform.integration_credential').select('id').where('provider', '=', 'sendgrid').executeTakeFirst();
        if (v.sendgrid?.apiKey || !has) {
          if (!v.sendgrid?.apiKey && !serverDefault('sendgrid')) {
            return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'sendgrid.apiKey', message: 'enter the API key' }] });
          }
          if (v.sendgrid?.apiKey) await saveCredential(k, staff, 'sendgrid', {}, v.sendgrid.apiKey);
        }
      }
      // the From identity: one email sender per rooftop for now
      const from = await emailSenderRow(k);
      const values = { display_name: v.fromName, email_address: v.fromEmail, reply_to: v.replyTo || null };
      let fromId = from?.id;
      if (from) {
        const sameDomain = from.email_address?.split('@')[1] === v.fromEmail.split('@')[1];
        await k.updateTable('comm.sender_identity').set({ ...values, ...(sameDomain ? {} : { domain_verified: false }) }).where('id', '=', from.id).execute();
      } else {
        fromId = (await k.insertInto('comm.sender_identity').values({ dealership_id: staff.dealershipId, channel: 'email', label: 'Main', ...values })
          .returning('id').executeTakeFirstOrThrow()).id;
      }
      await settingsRow(k, staff.dealershipId);
      await k.updateTable('comm.settings').set({
        email_enabled: v.enabled, email_provider: v.provider, default_email_sender_id: fromId, updated_at: sql`now()`,
        ...(v.sendgrid?.webhookPublicKey !== undefined ? { sendgrid_webhook_public_key: v.sendgrid.webhookPublicKey || null } : {}),
      }).where('dealership_id', '=', staff.dealershipId).execute();
      return { ok: true };
    });
  });

  app.post('/api/admin/integrations/sms', async (req, reply) => {
    const parsed = SmsInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const k = kysely(db);
      if (v.twilio) {
        const { authToken, ...config } = v.twilio;
        const saved = await k.selectFrom('platform.integration_credential').select('id').where('provider', '=', 'twilio').executeTakeFirst();
        if (!saved && !authToken) return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'twilio.authToken', message: 'enter the auth token' }] });
        await saveCredential(k, staff, 'twilio', config, authToken);
      }
      await settingsRow(k, staff.dealershipId);
      await k.updateTable('comm.settings').set({ sms_enabled: v.enabled, updated_at: sql`now()` })
        .where('dealership_id', '=', staff.dealershipId).execute();
      return { ok: true };
    });
  });

  // which loan notices go out on their own (receipts, reminders before the due date, past-due notices)
  app.post('/api/admin/integrations/notifications', async (req, reply) => {
    const parsed = z.object({
      auto: z.array(z.enum(AUTO_NOTICES)),
      reminderDays: z.number().int().min(1).max(14),
      visitReminderHours: z.union([z.literal(1), z.literal(2), z.literal(3), z.literal(4), z.literal(24), z.literal(48)]),
      maintenanceMonths: z.number().int().min(1).max(24).default(6),
      pastDueDays: z.array(z.number().int()).min(1, 'pick at least one day').max(6)
        .refine((d) => d.every((n) => PAST_DUE_DAYS.includes(n)), `pick from ${PAST_DUE_DAYS.join(', ')}`),
    }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const k = kysely(db);
      await settingsRow(k, staff.dealershipId);
      await k.updateTable('comm.settings').set({
        auto_notices: AUTO_NOTICES.filter((n) => v.auto.includes(n)), payment_reminder_days: v.reminderDays, visit_reminder_hours: v.visitReminderHours,
        maintenance_reminder_months: v.maintenanceMonths,
        past_due_notice_days: [...new Set(v.pastDueDays)].sort((a, b) => a - b), updated_at: sql`now()`,
      }).where('dealership_id', '=', staff.dealershipId).execute();
      return { ok: true };
    });
  });

  // sending numbers and their A2P 10DLC registration (US texting needs an approved brand + campaign)
  app.post('/api/admin/integrations/sms/senders', async (req, reply) => {
    const parsed = SenderInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const k = kysely(db);
      const { id } = await k.insertInto('comm.sender_identity').values({
        dealership_id: staff.dealershipId, channel: 'sms', label: v.label, phone_e164: v.phone, a2p_brand_status: v.a2pBrandStatus,
        a2p_campaign_status: v.a2pCampaignStatus, a2p_use_case: v.a2pUseCase ?? null, is_active: v.isActive,
      }).returning('id').executeTakeFirstOrThrow();
      await settingsRow(k, staff.dealershipId);
      await k.updateTable('comm.settings').set({ default_sms_sender_id: id })
        .where('dealership_id', '=', staff.dealershipId).where('default_sms_sender_id', 'is', null).execute();
      return { id };
    });
  });

  app.post<{ Params: { id: string } }>('/api/admin/integrations/sms/senders/:id', async (req, reply) => {
    if (!z.guid().safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    const parsed = SenderInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const v = parsed.data;
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const k = kysely(db);
      const before = await k.selectFrom('comm.sender_identity').select(['phone_e164']).where('id', '=', req.params.id)
        .where('channel', '=', 'sms').executeTakeFirst();
      if (!before) throw new HttpError(404, 'not_found');
      await k.updateTable('comm.sender_identity').set({
        label: v.label, phone_e164: v.phone, a2p_brand_status: v.a2pBrandStatus, a2p_campaign_status: v.a2pCampaignStatus,
        a2p_use_case: v.a2pUseCase ?? null, is_active: v.isActive,
        ...(before.phone_e164 !== v.phone ? { twilio_phone_sid: null } : {}),
      }).where('id', '=', req.params.id).execute();
      // the default number must be an active one
      const s = await settingsRow(k, staff.dealershipId);
      if (!v.isActive && s.default_sms_sender_id === req.params.id) {
        const next = await k.selectFrom('comm.sender_identity').select('id').where('channel', '=', 'sms').where('is_active', '=', true)
          .orderBy('created_at').executeTakeFirst();
        await k.updateTable('comm.settings').set({ default_sms_sender_id: next?.id ?? null }).where('dealership_id', '=', staff.dealershipId).execute();
      }
      return { ok: true };
    });
  });

  // check the credentials with the provider: read in one transaction, call outside, record in another
  app.post<{ Params: { provider: string } }>('/api/admin/integrations/:provider/test', async (req) => {
    const p = req.params.provider as Provider;
    if (!PROVIDERS.includes(p)) throw new HttpError(404, 'not_found');
    const got = await inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const k = kysely(db);
      const saved = await loadSaved<unknown>(k, p);
      const def = serverDefault(p);
      if (!saved && !def) throw new HttpError(409, 'not_configured');
      const from = await emailSenderRow(k);
      const numbers = p === 'twilio'
        ? await k.selectFrom('comm.sender_identity').select(['id', 'phone_e164']).where('channel', '=', 'sms').where('is_active', '=', true).execute()
        : [];
      return { own: !!saved, config: saved?.config ?? def!.config, secret: saved?.secret ?? def!.secret,
        fromEmail: from?.email_address ?? def?.from ?? '', fromId: from?.id ?? null, numbers };
    });

    let result: CheckResult;
    const numberSids: { id: string; sid: string | null }[] = [];
    if (p === 'sendgrid') {
      result = await checkSendgrid(got.secret, got.fromEmail);
    } else if (p === 'twilio') {
      const c = got.config as TwilioConfig;
      result = await checkTwilio(c.accountSid, got.secret, c.messagingServiceSid, fetch);
      if (result.ok) {
        for (const n of got.numbers) numberSids.push({ id: n.id, sid: await findTwilioNumber(c.accountSid, got.secret, n.phone_e164!).catch(() => null) });
      }
    } else {
      const c = got.config as SmtpConfig;
      const transport = nodemailer.createTransport({
        host: c.host, port: c.port, secure: c.security === 'tls', requireTLS: c.security === 'starttls', ignoreTLS: c.security === 'none',
        auth: c.user ? { user: c.user, pass: got.secret } : undefined, connectionTimeout: 10_000, greetingTimeout: 10_000, socketTimeout: 10_000,
      });
      try {
        await transport.verify();
        result = { ok: true };
      } catch (err) {
        const e = err as { code?: string; responseCode?: number };
        result = {
          ok: false,
          error: e.code === 'EAUTH' || e.responseCode === 535 ? 'The SMTP server rejected the user name or password.'
            : e.code === 'ETIMEDOUT' || e.code === 'ECONNECTION' || e.code === 'ESOCKET' || e.code === 'EDNS'
              ? `Couldn't connect to ${c.host}:${c.port}. Check the host, port and security setting.`
              : "The SMTP server didn't accept the connection. Check the settings.",
        };
      } finally {
        transport.close();
      }
    }

    const missing = numberSids.filter((n) => !n.sid).length;
    const warnings = [
      ...(missing ? [`${missing} of your sending number${missing === 1 ? " isn't" : "s aren't"} on this Twilio account.`] : []),
      ...(result.domainVerified === false ? ["Your From address's domain isn't authenticated in SendGrid yet, so mail may land in spam."] : []),
    ];
    await inDealership(req, async (db) => {
      const k = kysely(db);
      if (got.own) {
        await k.updateTable('platform.integration_credential').set({
          status: result.ok ? 'active' : 'failed', last_verified_at: result.ok ? sql`now()` : undefined, last_error: result.ok ? null : result.error ?? null,
        }).where('provider', '=', p).execute();
      }
      if (p === 'sendgrid' && result.ok && result.domainVerified != null && got.fromId) {
        await k.updateTable('comm.sender_identity').set({ domain_verified: result.domainVerified }).where('id', '=', got.fromId).execute();
      }
      for (const n of numberSids) await k.updateTable('comm.sender_identity').set({ twilio_phone_sid: n.sid }).where('id', '=', n.id).execute();
    });
    return { ok: result.ok, error: result.error ?? null, warnings, usingServerDefault: !got.own, accountName: result.accountName ?? null };
  });

  // a real message, through comm.send() and the worker like every other one: proves the whole path works
  app.post<{ Params: { channel: string } }>('/api/admin/integrations/:channel/send-test', async (req, reply) => {
    const channel = req.params.channel;
    if (channel !== 'sms' && channel !== 'email') throw new HttpError(404, 'not_found');
    const raw = String((req.body as { to?: unknown } | null)?.to ?? '').trim();
    const to = channel === 'sms' ? toE164(raw) : z.email().safeParse(raw).success ? raw : null;
    if (!to) return reply.code(400).send({ error: 'invalid_input', issues: [{ path: 'to', message: channel === 'sms' ? 'not a phone number' : 'not an email address' }] });
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const k = kysely(db);
      const { name } = await k.selectFrom('platform.dealership').select('name').where('id', '=', staff.dealershipId).executeTakeFirstOrThrow();
      return send(k, staff.dealershipId, {
        channel, to, purpose: 'manual', category: 'account', sentBy: staff.appUserId,
        subject: 'DM Samurai test email',
        body: `Test ${channel === 'sms' ? 'text' : 'email'} from DM Samurai for ${name}. If you got this, ${channel === 'sms' ? 'texting' : 'email'} works.`,
      });
    });
  });

  app.get<{ Params: { id: string } }>('/api/admin/integrations/messages/:id', (req) => {
    if (!z.guid().safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const m = await kysely(db).selectFrom('comm.message')
        .select(['status', 'blocked_reason as blockedReason', 'error_message as error', 'sent_at as sentAt', 'scheduled_for as scheduledFor'])
        .where('id', '=', req.params.id).executeTakeFirst();
      if (!m) throw new HttpError(404, 'not_found');
      return m;
    });
  });

  app.post<{ Params: { provider: string } }>('/api/admin/integrations/:provider/remove', (req) => {
    const p = req.params.provider as Provider;
    if (!PROVIDERS.includes(p)) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireOwner(staff);
      const k = kysely(db);
      const gone = await k.deleteFrom('platform.integration_credential').where('provider', '=', p).executeTakeFirst();
      if (!gone.numDeletedRows) return { ok: true };
      // nothing left to send with: turn the channel off (server defaults keep it possible)
      const s = await settingsRow(k, staff.dealershipId);
      if (p === 'twilio' && !serverDefault('twilio')) {
        await k.updateTable('comm.settings').set({ sms_enabled: false }).where('dealership_id', '=', staff.dealershipId).execute();
      }
      if (p !== 'twilio' && s.email_provider === p && !serverDefault(p)) {
        await k.updateTable('comm.settings').set({ email_enabled: false }).where('dealership_id', '=', staff.dealershipId).execute();
      }
      await audit(k, staff, 'delete', { provider: p });
      return { ok: true };
    });
  });
}
