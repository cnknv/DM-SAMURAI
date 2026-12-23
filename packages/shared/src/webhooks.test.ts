// SPDX-License-Identifier: AGPL-3.0-or-later
import { generateKeyPairSync, sign } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import {
  emailAddress, htmlText, keyword, laterStatus, repliedMessageId, replyAddress, sendgridOutcome, stripQuoted, twilioSignature, validSendgrid, validTwilio,
} from './webhooks';

describe('Twilio signature', () => {
  const url = 'https://uat.example/webhooks/twilio/sms';
  const params = { To: '+15125550199', From: '+15125550100', Body: 'STOP', MessageSid: 'SM123' };
  // fixture made outside this code: printf '%s' "$url"BodySTOPFrom+1…MessageSidSM123To+1… | openssl dgst -sha1 -hmac token-123 -binary | base64
  const FIXTURE = 'yO0wLzg2dJG7lhcIrxnflePCbRE=';

  it('matches the recorded signature', () => {
    expect(twilioSignature('token-123', url, params)).toBe(FIXTURE);
    expect(validTwilio('token-123', url, params, FIXTURE)).toBe(true);
  });
  it('refuses a wrong token, URL, field, or no header', () => {
    expect(validTwilio('token-124', url, params, FIXTURE)).toBe(false);
    expect(validTwilio('token-123', url + '?x=1', params, FIXTURE)).toBe(false);
    expect(validTwilio('token-123', url, { ...params, Body: 'START' }, FIXTURE)).toBe(false);
    expect(validTwilio('token-123', url, params, undefined)).toBe(false);
    expect(validTwilio('', url, params, FIXTURE)).toBe(false);
  });
});

describe('SendGrid signature', () => {
  const { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const pub = publicKey.export({ format: 'der', type: 'spki' }).toString('base64');
  const body = Buffer.from('[{"event":"delivered","sg_event_id":"e1"}]\r\n');
  const ts = '1766400000';
  const sig = sign('sha256', Buffer.concat([Buffer.from(ts), body]), privateKey).toString('base64');

  it('accepts a signed body', () => expect(validSendgrid(pub, body, sig, ts)).toBe(true));
  it('refuses a changed body or timestamp, another key, garbage', () => {
    expect(validSendgrid(pub, Buffer.from('[]'), sig, ts)).toBe(false);
    expect(validSendgrid(pub, body, sig, '1766400001')).toBe(false);
    const other = generateKeyPairSync('ec', { namedCurve: 'prime256v1' }).publicKey.export({ format: 'der', type: 'spki' }).toString('base64');
    expect(validSendgrid(other, body, sig, ts)).toBe(false);
    expect(validSendgrid('not a key', body, sig, ts)).toBe(false);
    expect(validSendgrid(pub, body, undefined, ts)).toBe(false);
    expect(validSendgrid('', body, sig, ts)).toBe(false);
  });
});

describe('keyword', () => {
  it('reads whole-text keywords, any case', () => {
    for (const w of ['STOP', 'stop', ' Stop. ', 'StopAll', 'unsubscribe', 'CANCEL', 'end', 'quit']) expect(keyword(w)).toBe('stop');
    for (const w of ['START', 'unstop', 'Yes']) expect(keyword(w)).toBe('start');
    for (const w of ['HELP', 'info!']) expect(keyword(w)).toBe('help');
  });
  it('ignores keywords inside a sentence', () => {
    for (const w of ["don't stop", 'stop please', 'Can I end my loan early?', '']) expect(keyword(w)).toBeNull();
  });
});

describe('laterStatus', () => {
  it('only moves forward', () => {
    expect(laterStatus('sent', 'delivered')).toBe(true);
    expect(laterStatus('delivered', 'sent')).toBe(false);
    expect(laterStatus('delivered', 'bounced')).toBe(true);
    expect(laterStatus('opened', 'spam_report')).toBe(true);
    expect(laterStatus('failed', 'delivered')).toBe(false);
  });
  it('never touches a message that was not sent', () => {
    for (const s of ['blocked', 'canceled', 'queued', 'sending', 'received']) expect(laterStatus(s, 'delivered')).toBe(false);
  });
});

describe('sendgridOutcome', () => {
  it('maps events and the do-not-contact reasons', () => {
    expect(sendgridOutcome({ event: 'delivered' })).toEqual({ status: 'delivered', suppress: null });
    expect(sendgridOutcome({ event: 'bounce', type: 'bounce' })).toEqual({ status: 'bounced', suppress: 'bounce' });
    expect(sendgridOutcome({ event: 'bounce', type: 'blocked' })).toEqual({ status: 'bounced', suppress: null });
    expect(sendgridOutcome({ event: 'spamreport' })).toEqual({ status: 'spam_report', suppress: 'spam_report' });
    expect(sendgridOutcome({ event: 'group_unsubscribe' })).toEqual({ status: null, suppress: 'unsubscribe_link' });
    expect(sendgridOutcome({ event: 'processed' })).toEqual({ status: null, suppress: null });
  });
});

describe('email replies', () => {
  const id = '0b1c2d3e-4f50-4617-8293-a4b5c6d7e8f9';
  it('builds and finds the reply address', () => {
    expect(replyAddress(id, undefined)).toBeNull();
    expect(replyAddress(id, 'Reply.Example.com')).toBe(`m-${id}@reply.example.com`);
    expect(repliedMessageId(['someone@else.com', `"ZZ Motors" <m-${id.toUpperCase()}@reply.example.com>`], 'reply.example.com')).toBe(id);
    expect(repliedMessageId([`m-${id}@replyXexample.com`], 'reply.example.com')).toBeNull(); // the dot is literal
    expect(repliedMessageId([`m-${id}@reply.example.com`], undefined)).toBeNull();
  });
  it('reads addresses', () => {
    expect(emailAddress('Cass Customer <Cass@Example.com>')).toBe('cass@example.com');
    expect(emailAddress(' cass@example.com ')).toBe('cass@example.com');
  });
  it('keeps only the new part of a reply', () => {
    expect(stripQuoted('Sounds good, see you at 3.\n\nOn Mon, Dec 21, 2026 at 3:00 PM ZZ Motors <m-x@reply.example.com> wrote:\n> Your visit is at 3 PM.'))
      .toBe('Sounds good, see you at 3.');
    expect(stripQuoted('Yes\r\n\r\nOn Mon, Dec 21, 2026 at 3:00 PM ZZ Motors <\r\nm-x@reply.example.com> wrote:\r\n> hi')).toBe('Yes');
    expect(stripQuoted('Thanks!\n\nFrom: ZZ Motors <office@zz.com>\nSent: Monday, December 21, 2026 3:00 PM\nSubject: Visit')).toBe('Thanks!');
    expect(stripQuoted('Ok\n-----Original Message-----\nold')).toBe('Ok');
    expect(stripQuoted('Line one\n> a quote in the middle\nLine two')).toBe('Line one\n> a quote in the middle\nLine two');
    expect(stripQuoted('> only a quote')).toBe('> only a quote'); // nothing new: keep it all rather than an empty message
  });
  it('turns HTML into text', () => {
    expect(htmlText('<html><head><style>p{}</style></head><body><p>Hi &amp; thanks</p><div>See you<br>soon</div><blockquote class="gmail_quote">On Mon … wrote: old</blockquote></body></html>'))
      .toBe('Hi & thanks\nSee you\nsoon');
  });
});
