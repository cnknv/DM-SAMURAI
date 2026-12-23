// SPDX-License-Identifier: AGPL-3.0-or-later
// The optional messaging providers: read-only credential checks (Settings → Integrations), and the two
// send calls the worker makes for messages comm.send() queued. `fetch` is a parameter
// so tests can answer for the provider (tests must never call the real APIs).
export type Fetch = typeof fetch;
export interface CheckResult {
  ok: boolean;
  error?: string;          // plain words for the owner; never contains the secret
  domainVerified?: boolean | null; // SendGrid: the From domain is authenticated (null = couldn't tell)
  accountName?: string;    // Twilio: the account's friendly name
}

export const TWILIO_ACCOUNT_SID = /^AC[0-9a-f]{32}$/;
export const TWILIO_SERVICE_SID = /^MG[0-9a-f]{32}$/;
export const SENDGRID_KEY = /^SG\.[\w-]{10,}\.[\w-]{10,}$/;

const TIMEOUT = 10_000;

async function call(f: Fetch, name: string, url: string, headers: Record<string, string>, init: RequestInit = {}) {
  try {
    return await f(url, { ...init, headers, signal: AbortSignal.timeout(TIMEOUT) });
  } catch (err) {
    throw new Error(`Couldn't reach ${name}${err instanceof Error && err.name === 'TimeoutError' ? ' (no answer in 10 seconds)' : ''}. Check the server's internet connection.`);
  }
}
const fail = (error: string): CheckResult => ({ ok: false, error });

/** The API key works and may send mail; and, if SendGrid lets us see it, whether the From domain is authenticated. */
export async function checkSendgrid(apiKey: string, fromEmail: string, f: Fetch = fetch): Promise<CheckResult> {
  const headers = { authorization: `Bearer ${apiKey}` };
  try {
    const res = await call(f, 'SendGrid', 'https://api.sendgrid.com/v3/scopes', headers);
    if (res.status === 401 || res.status === 403) return fail('SendGrid rejected the API key.');
    if (!res.ok) return fail(`SendGrid answered with an error (${res.status}). Try again later.`);
    const { scopes } = (await res.json()) as { scopes?: string[] };
    if (!scopes?.includes('mail.send')) return fail('This API key can\'t send mail: give it the "Mail Send" permission in SendGrid.');

    // domain authentication needs another permission; without it the answer is "don't know"
    const domain = fromEmail.split('@')[1]?.toLowerCase() ?? '';
    let domainVerified: boolean | null = null;
    const d = await call(f, 'SendGrid', `https://api.sendgrid.com/v3/whitelabel/domains?domain=${encodeURIComponent(domain)}`, headers);
    if (d.ok) {
      const list = (await d.json()) as { domain?: string; valid?: boolean }[];
      domainVerified = Array.isArray(list) && list.some((x) => x.valid === true && x.domain?.toLowerCase() === domain);
    }
    return { ok: true, domainVerified };
  } catch (err) {
    return fail((err as Error).message);
  }
}

/** The account SID and auth token work, the account is active, and the Messaging Service (if given) is on it. */
export async function checkTwilio(accountSid: string, authToken: string, messagingServiceSid: string | null,
  f: Fetch = fetch): Promise<CheckResult> {
  const headers = { authorization: `Basic ${Buffer.from(`${accountSid}:${authToken}`).toString('base64')}` };
  try {
    const res = await call(f, 'Twilio', `https://api.twilio.com/2010-04-01/Accounts/${accountSid}.json`, headers);
    if (res.status === 401 || res.status === 403 || res.status === 404) return fail('Twilio rejected the Account SID or Auth Token.');
    if (!res.ok) return fail(`Twilio answered with an error (${res.status}). Try again later.`);
    const account = (await res.json()) as { status?: string; friendly_name?: string };
    if (account.status !== 'active') return fail(`This Twilio account is ${account.status ?? 'not active'}.`);
    if (messagingServiceSid) {
      const s = await call(f, 'Twilio', `https://messaging.twilio.com/v1/Services/${messagingServiceSid}`, headers);
      if (s.status === 404) return fail('This Twilio account has no Messaging Service with that SID.');
      if (!s.ok) return fail(`Twilio answered with an error (${s.status}) for the Messaging Service.`);
    }
    return { ok: true, accountName: account.friendly_name };
  } catch (err) {
    return fail((err as Error).message);
  }
}

/** The number's SID (PN…) when the number belongs to the Twilio account, else null. */
export async function findTwilioNumber(accountSid: string, authToken: string, e164: string, f: Fetch = fetch): Promise<string | null> {
  const headers = { authorization: `Basic ${Buffer.from(`${accountSid}:${authToken}`).toString('base64')}` };
  const res = await call(f, 'Twilio',
    `https://api.twilio.com/2010-04-01/Accounts/${accountSid}/IncomingPhoneNumbers.json?PhoneNumber=${encodeURIComponent(e164)}`, headers);
  if (!res.ok) return null;
  const { incoming_phone_numbers: list } = (await res.json()) as { incoming_phone_numbers?: { sid: string }[] };
  return list?.[0]?.sid ?? null;
}

// ---------------- sending (worker only) ----------------
export interface SendResult {
  ok: boolean;
  providerMessageId?: string;
  segments?: number;
  error?: string;          // the provider's words; never contains the secret
  errorCode?: string;
  retry: boolean;          // worth trying again later (network, rate limit, provider outage)
}
const retryable = (status: number) => status === 429 || status >= 500;
const unreachable = (err: unknown): SendResult => ({ ok: false, error: (err as Error).message, retry: true });

/** One text through Twilio's Messages API. With a Messaging Service the service picks the number. */
export async function sendTwilioSms(accountSid: string, authToken: string,
  msg: { to: string; from: string; messagingServiceSid: string | null; body: string; statusCallback?: string }, f: Fetch = fetch): Promise<SendResult> {
  const form = new URLSearchParams({ To: msg.to, Body: msg.body });
  if (msg.statusCallback) form.set('StatusCallback', msg.statusCallback); // delivery updates → /webhooks/twilio/status
  if (msg.messagingServiceSid) form.set('MessagingServiceSid', msg.messagingServiceSid);
  else form.set('From', msg.from);
  try {
    const res = await call(f, 'Twilio', `https://api.twilio.com/2010-04-01/Accounts/${accountSid}/Messages.json`, {
      authorization: `Basic ${Buffer.from(`${accountSid}:${authToken}`).toString('base64')}`,
      'content-type': 'application/x-www-form-urlencoded',
    }, { method: 'POST', body: form.toString() });
    const body = (await res.json().catch(() => ({}))) as { sid?: string; num_segments?: string; code?: number; message?: string };
    if (res.ok && body.sid) return { ok: true, providerMessageId: body.sid, segments: Number(body.num_segments) || undefined, retry: false };
    return { ok: false, error: body.message ?? `Twilio answered ${res.status}`, errorCode: body.code ? String(body.code) : String(res.status), retry: retryable(res.status) };
  } catch (err) {
    return unreachable(err);
  }
}

/** One email through SendGrid's v3 Mail Send. Our message id rides along (custom_args) for the event webhook. */
export async function sendSendgridEmail(apiKey: string, msg: {
  to: string; from: { email: string; name?: string | null }; replyTo?: string | null; subject: string; text: string; html?: string | null; messageId: string;
}, f: Fetch = fetch): Promise<SendResult> {
  const payload = {
    personalizations: [{ to: [{ email: msg.to }] }],
    from: { email: msg.from.email, ...(msg.from.name ? { name: msg.from.name } : {}) },
    ...(msg.replyTo ? { reply_to: { email: msg.replyTo } } : {}),
    subject: msg.subject,
    content: [{ type: 'text/plain', value: msg.text }, ...(msg.html ? [{ type: 'text/html', value: msg.html }] : [])],
    custom_args: { ds_message_id: msg.messageId },
  };
  try {
    const res = await call(f, 'SendGrid', 'https://api.sendgrid.com/v3/mail/send',
      { authorization: `Bearer ${apiKey}`, 'content-type': 'application/json' }, { method: 'POST', body: JSON.stringify(payload) });
    if (res.ok) return { ok: true, providerMessageId: res.headers.get('x-message-id') ?? undefined, retry: false };
    const body = (await res.json().catch(() => ({}))) as { errors?: { message?: string }[] };
    return { ok: false, error: body.errors?.map((e) => e.message).join('; ') || `SendGrid answered ${res.status}`, errorCode: String(res.status), retry: retryable(res.status) };
  } catch (err) {
    return unreachable(err);
  }
}

/** The server's .env defaults for a provider, when set (single-dealer self-hosts and the hosted version).
 *  A rooftop's own settings in Settings → Integrations take their place. */
export function serverDefault(p: 'smtp' | 'sendgrid' | 'twilio', e: NodeJS.ProcessEnv = process.env):
  { config: Record<string, unknown>; secret: string; from?: string } | null {
  if (p === 'smtp' && e.SMTP_HOST) {
    const port = Number(e.SMTP_PORT || 587);
    return { config: { host: e.SMTP_HOST, port, security: port === 465 ? 'tls' : 'starttls', user: e.SMTP_USER ?? '' }, secret: e.SMTP_PASSWORD ?? '', from: e.SMTP_FROM };
  }
  if (p === 'sendgrid' && e.SENDGRID_API_KEY) return { config: {}, secret: e.SENDGRID_API_KEY, from: e.SENDGRID_FROM };
  if (p === 'twilio' && e.TWILIO_ACCOUNT_SID && e.TWILIO_AUTH_TOKEN) {
    return { config: { accountSid: e.TWILIO_ACCOUNT_SID, messagingServiceSid: e.TWILIO_MESSAGING_SERVICE_SID || null }, secret: e.TWILIO_AUTH_TOKEN };
  }
  return null;
}
