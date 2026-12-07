// SPDX-License-Identifier: AGPL-3.0-or-later
import { describe, expect, it } from 'vitest';
import { checkSendgrid, checkTwilio, findTwilioNumber, sendSendgridEmail, sendTwilioSms, type Fetch } from './providers';

const SID = 'AC' + 'a'.repeat(32);
const MG = 'MG' + 'b'.repeat(32);

/** a fake provider: url → [status, body]; records what was asked */
function fake(routes: Record<string, [number, unknown]>) {
  const asked: { url: string; auth: string }[] = [];
  const f: Fetch = async (input, init) => {
    const url = String(input);
    asked.push({ url, auth: new Headers(init?.headers).get('authorization') ?? '' });
    const hit = Object.entries(routes).find(([prefix]) => url.startsWith(prefix));
    if (!hit) throw new TypeError('fetch failed');
    return new Response(JSON.stringify(hit[1][1]), { status: hit[1][0] });
  };
  return { f, asked };
}

describe('checkSendgrid', () => {
  it('ok, and the From domain is authenticated', async () => {
    const { f, asked } = fake({
      'https://api.sendgrid.com/v3/scopes': [200, { scopes: ['mail.send', 'whitelabel.read'] }],
      'https://api.sendgrid.com/v3/whitelabel/domains': [200, [{ domain: 'lot.example', valid: true }]],
    });
    expect(await checkSendgrid('SG.key', 'sales@Lot.example', f)).toEqual({ ok: true, domainVerified: true });
    expect(asked[0]!.auth).toBe('Bearer SG.key');
    expect(asked[1]!.url).toContain('domain=lot.example');
  });
  it("domain status unknown when the key can't read it", async () => {
    const { f } = fake({ 'https://api.sendgrid.com/v3/scopes': [200, { scopes: ['mail.send'] }], 'https://api.sendgrid.com/v3/whitelabel': [403, {}] });
    expect(await checkSendgrid('SG.key', 'a@lot.example', f)).toEqual({ ok: true, domainVerified: null });
  });
  it('domain not authenticated', async () => {
    const { f } = fake({ 'https://api.sendgrid.com/v3/scopes': [200, { scopes: ['mail.send'] }], 'https://api.sendgrid.com/v3/whitelabel': [200, [{ domain: 'lot.example', valid: false }]] });
    expect((await checkSendgrid('SG.key', 'a@lot.example', f)).domainVerified).toBe(false);
  });
  it('rejected key', async () => {
    const { f } = fake({ 'https://api.sendgrid.com/v3/scopes': [401, {}] });
    expect(await checkSendgrid('SG.bad', 'a@lot.example', f)).toEqual({ ok: false, error: 'SendGrid rejected the API key.' });
  });
  it('key without Mail Send', async () => {
    const { f } = fake({ 'https://api.sendgrid.com/v3/scopes': [200, { scopes: ['stats.read'] }] });
    expect((await checkSendgrid('SG.k', 'a@lot.example', f)).error).toMatch(/Mail Send/);
  });
  it('network down', async () => {
    const { f } = fake({});
    expect((await checkSendgrid('SG.k', 'a@lot.example', f)).error).toMatch(/Couldn't reach SendGrid/);
  });
});

describe('checkTwilio', () => {
  it('ok, with a Messaging Service', async () => {
    const { f, asked } = fake({
      [`https://api.twilio.com/2010-04-01/Accounts/${SID}.json`]: [200, { status: 'active', friendly_name: 'Lot' }],
      [`https://messaging.twilio.com/v1/Services/${MG}`]: [200, { sid: MG }],
    });
    expect(await checkTwilio(SID, 'tok', MG, f)).toEqual({ ok: true, accountName: 'Lot' });
    expect(asked[0]!.auth).toBe(`Basic ${Buffer.from(`${SID}:tok`).toString('base64')}`);
  });
  it('bad token', async () => {
    const { f } = fake({ 'https://api.twilio.com/': [401, {}] });
    expect((await checkTwilio(SID, 'bad', null, f)).error).toBe('Twilio rejected the Account SID or Auth Token.');
  });
  it('suspended account', async () => {
    const { f } = fake({ 'https://api.twilio.com/': [200, { status: 'suspended' }] });
    expect((await checkTwilio(SID, 'tok', null, f)).error).toBe('This Twilio account is suspended.');
  });
  it('Messaging Service not on the account', async () => {
    const { f } = fake({ 'https://api.twilio.com/': [200, { status: 'active' }], 'https://messaging.twilio.com/': [404, {}] });
    expect((await checkTwilio(SID, 'tok', MG, f)).error).toMatch(/no Messaging Service/);
  });
});

describe('findTwilioNumber', () => {
  it('finds the number on the account', async () => {
    const { f, asked } = fake({ 'https://api.twilio.com/': [200, { incoming_phone_numbers: [{ sid: 'PN1' }] }] });
    expect(await findTwilioNumber(SID, 'tok', '+15125550199', f)).toBe('PN1');
    expect(asked[0]!.url).toContain('PhoneNumber=%2B15125550199');
  });
  it('null when the number is not on the account', async () => {
    const { f } = fake({ 'https://api.twilio.com/': [200, { incoming_phone_numbers: [] }] });
    expect(await findTwilioNumber(SID, 'tok', '+15125550199', f)).toBeNull();
  });
});

/** a fake that records one POST and answers it */
function post(status: number, body: unknown, headers: Record<string, string> = {}) {
  const sent: { url: string; init: RequestInit }[] = [];
  const f: Fetch = async (input, init) => {
    sent.push({ url: String(input), init: init! });
    return new Response(JSON.stringify(body), { status, headers });
  };
  return { f, sent };
}

describe('sendTwilioSms', () => {
  const msg = { to: '+15125550100', from: '+15125550199', messagingServiceSid: null, body: 'Hi Ana' };
  it('sends from the number, returns the sid and segments', async () => {
    const { f, sent } = post(201, { sid: 'SM1', num_segments: '1', status: 'queued' });
    expect(await sendTwilioSms(SID, 'tok', msg, f)).toEqual({ ok: true, providerMessageId: 'SM1', segments: 1, retry: false });
    expect(sent[0]!.url).toBe(`https://api.twilio.com/2010-04-01/Accounts/${SID}/Messages.json`);
    expect(Object.fromEntries(new URLSearchParams(String(sent[0]!.init.body)))).toEqual({ To: '+15125550100', Body: 'Hi Ana', From: '+15125550199' });
    expect(new Headers(sent[0]!.init.headers).get('authorization')).toBe(`Basic ${Buffer.from(`${SID}:tok`).toString('base64')}`);
  });
  it('a Messaging Service picks the number', async () => {
    const { f, sent } = post(201, { sid: 'SM2', num_segments: '2' });
    await sendTwilioSms(SID, 'tok', { ...msg, messagingServiceSid: MG }, f);
    const form = new URLSearchParams(String(sent[0]!.init.body));
    expect([form.get('MessagingServiceSid'), form.get('From')]).toEqual([MG, null]);
  });
  it('a refused number is final, a rate limit or outage is retried', async () => {
    expect(await sendTwilioSms(SID, 'tok', msg, post(400, { code: 21211, message: "The 'To' number is not valid." }).f))
      .toEqual({ ok: false, error: "The 'To' number is not valid.", errorCode: '21211', retry: false });
    expect((await sendTwilioSms(SID, 'tok', msg, post(429, { code: 20429, message: 'Too Many Requests' }).f)).retry).toBe(true);
    expect((await sendTwilioSms(SID, 'tok', msg, post(503, {}).f)).retry).toBe(true);
    expect((await sendTwilioSms(SID, 'tok', msg, async () => { throw new TypeError('fetch failed'); })).retry).toBe(true);
  });
});

describe('sendSendgridEmail', () => {
  const msg = { to: 'ana@x.example', from: { email: 'sales@lot.example', name: 'Lot' }, replyTo: 'desk@lot.example', subject: 'Hi', text: 'Hello', messageId: 'm-1' };
  it('sends, returns the SendGrid message id', async () => {
    const { f, sent } = post(202, {}, { 'x-message-id': 'sg-1' });
    expect(await sendSendgridEmail('SG.key', msg, f)).toEqual({ ok: true, providerMessageId: 'sg-1', retry: false });
    expect(JSON.parse(String(sent[0]!.init.body))).toEqual({
      personalizations: [{ to: [{ email: 'ana@x.example' }] }], from: { email: 'sales@lot.example', name: 'Lot' },
      reply_to: { email: 'desk@lot.example' }, subject: 'Hi', content: [{ type: 'text/plain', value: 'Hello' }], custom_args: { ds_message_id: 'm-1' },
    });
  });
  it('a bad request is final with SendGrid\'s words; an outage is retried', async () => {
    expect(await sendSendgridEmail('SG.key', msg, post(403, { errors: [{ message: 'The from address does not match a verified Sender Identity.' }] }).f))
      .toEqual({ ok: false, error: 'The from address does not match a verified Sender Identity.', errorCode: '403', retry: false });
    expect((await sendSendgridEmail('SG.key', msg, post(500, {}).f)).retry).toBe(true);
  });
});
