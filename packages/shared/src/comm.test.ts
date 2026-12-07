// SPDX-License-Identifier: AGPL-3.0-or-later
import { describe, expect, it } from 'vitest';
import { canSend, nextAllowed, renderTemplate, TemplateError, type SendFacts } from './comm';

describe('renderTemplate', () => {
  const vars = { customer: { first_name: 'Ana' }, dealership: { name: 'R&R <Motors>' }, loan: { payment_amount: '$250.00' } };
  it('fills nested variables, spaces allowed', () => {
    expect(renderTemplate('Hi {{customer.first_name}}, {{ dealership.name }}: {{loan.payment_amount}}', vars))
      .toBe('Hi Ana, R&R <Motors>: $250.00');
  });
  it('escapes for HTML email', () => {
    expect(renderTemplate('<p>{{dealership.name}}</p>', vars, { html: true })).toBe('<p>R&#38;R &#60;Motors&#62;</p>');
  });
  it('refuses unknown, missing or empty variables', () => {
    expect(() => renderTemplate('Hi {{customer.last_name}}', vars)).toThrow(TemplateError);
    expect(() => renderTemplate('{{nope.x}}', vars)).toThrow('no value for {{nope.x}}');
    expect(() => renderTemplate('{{customer.first_name}}', { customer: { first_name: '' } })).toThrow(TemplateError);
  });
});

// Tuesday 2026-12-08 15:00 in Chicago (UTC-6)
const TUE_3PM = new Date('2026-12-08T21:00:00Z');
const base = (over: Partial<SendFacts> = {}): SendFacts => ({
  channel: 'sms', category: 'transactional', automated: false, suppressedScopes: [], consent: {}, existingCustomer: true,
  campaignApproved: true, collectionsSentThisWeek: 0,
  settings: { quietStart: '21:00:00', quietEnd: '08:00:00', maxCollectionsPerWeek: 3, collectionsDays: [1, 2, 3, 4, 5, 6] },
  timeZone: 'America/Chicago', now: TUE_3PM, ...over,
});

describe('canSend: every block reason', () => {
  it('suppressed: scope all blocks everything, scoped ones only their category', () => {
    expect(canSend(base({ suppressedScopes: ['all'] }))).toEqual({ ok: false, reason: 'suppressed' });
    expect(canSend(base({ suppressedScopes: ['all'], category: 'account' }))).toEqual({ ok: false, reason: 'suppressed' });
    expect(canSend(base({ suppressedScopes: ['marketing'], category: 'marketing', consent: { sms_marketing: true } })).ok).toBe(false);
    expect(canSend(base({ suppressedScopes: ['marketing'] })).ok).toBe(true);
    expect(canSend(base({ suppressedScopes: ['collections'], category: 'collections', consent: { sms_transactional: true } })))
      .toEqual({ ok: false, reason: 'suppressed' });
  });
  it('no_consent: marketing needs marketing consent for the channel', () => {
    expect(canSend(base({ category: 'marketing' }))).toEqual({ ok: false, reason: 'no_consent' });
    expect(canSend(base({ category: 'marketing', consent: { sms_marketing: false } }))).toEqual({ ok: false, reason: 'no_consent' });
    expect(canSend(base({ category: 'marketing', consent: { email_marketing: true } }))).toEqual({ ok: false, reason: 'no_consent' });
    expect(canSend(base({ category: 'marketing', channel: 'email', consent: { email_marketing: true } })))
      .toEqual({ ok: true, consentBasis: 'express_written', sendAt: null });
  });
  it('no_consent: collections texts need express consent; transactional texts stop after a "no"', () => {
    expect(canSend(base({ category: 'collections' }))).toEqual({ ok: false, reason: 'no_consent' });
    expect(canSend(base({ category: 'collections', consent: { sms_transactional: true } })))
      .toEqual({ ok: true, consentBasis: 'express', sendAt: null });
    expect(canSend(base({ consent: { sms_transactional: false } }))).toEqual({ ok: false, reason: 'no_consent' });
    expect(canSend(base({ channel: 'email', consent: { sms_transactional: false } })).ok).toBe(true);
  });
  it('no_relationship: transactional and service messages need a customer we do business with', () => {
    expect(canSend(base({ existingCustomer: false }))).toEqual({ ok: false, reason: 'no_relationship' });
    expect(canSend(base({ existingCustomer: false, category: 'service', channel: 'email' }))).toEqual({ ok: false, reason: 'no_relationship' });
    expect(canSend(base({ existingCustomer: false, category: 'account', channel: 'email' })))
      .toEqual({ ok: true, consentBasis: 'not_required', sendAt: null });
  });
  it('a2p_not_approved: automated or marketing texts need an approved campaign; one-to-one staff texts may go', () => {
    expect(canSend(base({ campaignApproved: false, automated: true }))).toEqual({ ok: false, reason: 'a2p_not_approved' });
    expect(canSend(base({ campaignApproved: false, category: 'marketing', consent: { sms_marketing: true } })))
      .toEqual({ ok: false, reason: 'a2p_not_approved' });
    expect(canSend(base({ campaignApproved: false })).ok).toBe(true);
    expect(canSend(base({ campaignApproved: false, automated: true, channel: 'email' })).ok).toBe(true);
  });
  it('frequency_cap: collections texts per week', () => {
    const c = { category: 'collections' as const, consent: { sms_transactional: true } };
    expect(canSend(base({ ...c, collectionsSentThisWeek: 2 })).ok).toBe(true);
    expect(canSend(base({ ...c, collectionsSentThisWeek: 3 }))).toEqual({ ok: false, reason: 'frequency_cap' });
    expect(canSend(base({ ...c, channel: 'email', collectionsSentThisWeek: 9 })).ok).toBe(true);
  });
  it('quiet hours: marketing and collections are rescheduled, transactional is not', () => {
    const late = new Date('2026-12-09T04:30:00Z'); // Tue 22:30 Chicago
    expect(canSend(base({ now: late, category: 'marketing', consent: { sms_marketing: true } })))
      .toEqual({ ok: true, consentBasis: 'express_written', sendAt: new Date('2026-12-09T14:00:00Z') }); // Wed 08:00
    expect(canSend(base({ now: late }))).toEqual({ ok: true, consentBasis: 'transactional_relationship', sendAt: null });
    // recipient's time zone, not the server's: 22:30 in Chicago is 20:30 in Los Angeles
    expect(canSend(base({ now: late, timeZone: 'America/Los_Angeles', category: 'marketing', consent: { sms_marketing: true } })))
      .toEqual({ ok: true, consentBasis: 'express_written', sendAt: null });
  });
});

describe('nextAllowed', () => {
  const sat11pm = new Date('2026-12-13T05:00:00Z'); // Sat 23:00 Chicago
  it('collections skip days not allowed: Saturday night → Monday 08:00', () => {
    expect(nextAllowed(sat11pm, 'America/Chicago', '21:00', '08:00', [1, 2, 3, 4, 5, 6])).toEqual(new Date('2026-12-14T14:00:00Z'));
  });
  it('quiet hours that do not wrap midnight, and none at all', () => {
    expect(nextAllowed(TUE_3PM, 'America/Chicago', '12:00', '16:30', null)).toEqual(new Date('2026-12-08T22:30:00Z'));
    expect(nextAllowed(TUE_3PM, 'America/Chicago', '00:00', '00:00', null)).toBe(TUE_3PM);
  });
  it('across the spring-forward change: 08:00 CDT is 13:00 UTC', () => {
    expect(nextAllowed(new Date('2027-03-14T05:00:00Z'), 'America/Chicago', '21:00', '08:00', null)).toEqual(new Date('2027-03-14T13:00:00Z'));
  });
  it('gives up when no day is allowed', () => {
    expect(() => nextAllowed(TUE_3PM, 'America/Chicago', '21:00', '08:00', [])).toThrow();
  });
});

