// SPDX-License-Identifier: AGPL-3.0-or-later
// Labels shared by the loan screens.
import { toneBadge, type Tone } from '../inventory/inventory';

export const LOAN_STATUS: Record<string, string> = {
  active: 'Active', paid_off: 'Paid off', charged_off: 'Charged off', repossessed: 'Repossessed', bankruptcy: 'Bankruptcy', settled: 'Settled', closed: 'Closed',
};
export const FREQUENCY: Record<string, string> = { weekly: 'weekly', biweekly: 'every 2 weeks', semimonthly: 'twice a month', monthly: 'monthly' };
export const LOAN_PAYMENT_METHODS = {
  cash: 'Cash', check: 'Check', money_order: 'Money order', debit_card: 'Debit card', credit_card: 'Credit card', ach: 'Bank transfer (ACH)',
  cash_app_or_p2p: 'Cash App / Zelle / P2P', payment_kiosk: 'Payment kiosk',
};
export const SCHEDULE_STATUS: Record<string, string> = { scheduled: 'Upcoming', partial: 'Part paid', paid: 'Paid', late: 'Late', deferred: 'Deferred', waived: 'Waived' };
export const LEDGER_TYPES: Record<string, string> = {
  origination: 'Loan opened', interest_accrual: 'Interest', payment: 'Payment', late_fee: 'Late fee', nsf_fee: 'NSF fee', repo_fee: 'Repo fee',
  payment_reversal: 'Payment reversed', deferment: 'Deferment', adjustment: 'Adjustment', waiver: 'Waiver', repo_sale_proceeds: 'Repo sale',
  charge_off: 'Charge-off', recovery: 'Recovery', payoff: 'Payoff',
};

/** a past-due loan is red from 30 days, amber before */
export function dpdTone(dpd: number, status: string) {
  const tone: Tone = status !== 'active' ? 'neutral' : dpd >= 30 ? 'danger' : dpd > 0 ? 'warning' : 'success';
  return toneBadge(tone);
}

const SCHEDULE_TONES: Record<string, Tone> = { paid: 'success', partial: 'warning', late: 'danger' };
export const scheduleTone = (status: string) => toneBadge(SCHEDULE_TONES[status] ?? 'neutral');

// collections
export const ACTIVITY_TYPES: Record<string, string> = {
  call_out: 'Called them', call_in: 'They called', sms: 'Text', email: 'Email', letter: 'Letter', visit: 'Visit', reference_call: 'Called a reference', note: 'Note',
};
export const CONTACTED: Record<string, string> = { borrower: 'Borrower', co_borrower: 'Co-borrower', reference: 'Reference', employer: 'Employer', none: 'No one' };
export const OUTCOMES: Record<string, string> = {
  promise: 'Promised to pay', paid: 'Paid', refused: 'Refused to pay', no_answer: 'No answer', left_message: 'Left a message', wrong_number: 'Wrong number',
  dispute: 'Disputes the debt', bankruptcy_claimed: 'Says bankruptcy', other: 'Other',
};
export const FOLLOW_UP: Record<string, string> = { promise_due: 'Promise due', promise_broken: 'Broken promise', no_contact: 'Not called in 3 days' };
const FOLLOW_UP_TONES: Record<string, Tone> = { promise_due: 'info', promise_broken: 'danger', no_contact: 'warning' };
export const followUpTone = (reason: string) => toneBadge(FOLLOW_UP_TONES[reason] ?? 'neutral');
export const REPO_STATUS: Record<string, string> = {
  ordered: 'Ordered', recovered: 'Car recovered', redeemed: 'Redeemed', reinstated: 'Reinstated', closed: 'Back in stock', sold: 'Sold', cancelled: 'Cancelled',
};
export const PROMISE_STATUS: Record<string, string> = { open: 'Promised', kept: 'Kept', partially_kept: 'Part kept', broken: 'Broken' };
const PROMISE_TONES: Record<string, Tone> = { open: 'info', kept: 'success', partially_kept: 'warning', broken: 'danger' };
export const promiseTone = (status: string) => toneBadge(PROMISE_TONES[status] ?? 'neutral');

// texts and emails to the borrower (shared/notify.ts)
export const NOTICES: Record<string, string> = { payment_reminder: 'Payment reminder', past_due_notice: 'Past-due notice', payment_receipt: 'Receipt' };
export const MESSAGE_STATUS: Record<string, string> = {
  queued: 'Waiting to send', scheduled: 'Scheduled', sending: 'Sending', sent: 'Sent', delivered: 'Delivered', undelivered: 'Not delivered',
  failed: 'Failed', bounced: 'Bounced', dropped: 'Dropped', opened: 'Opened', clicked: 'Clicked', spam_report: 'Marked spam', blocked: 'Not sent', canceled: 'Canceled',
};
const MESSAGE_TONES: Record<string, Tone> = {
  sent: 'success', delivered: 'success', opened: 'success', clicked: 'success', queued: 'info', scheduled: 'info', sending: 'info',
  blocked: 'warning', failed: 'danger', undelivered: 'danger', bounced: 'danger', dropped: 'danger', spam_report: 'danger',
};
export const messageTone = (status: string) => toneBadge(MESSAGE_TONES[status] ?? 'neutral');
/** why a text or email wasn't sent, in words, with where to fix it */
export function whyNotSent(channel: string, reason: string | null): string {
  const text = channel === 'sms';
  switch (reason) {
    case 'not_configured': return text ? "Texting isn't set up for this rooftop. Set it up under Rooftop → Integrations → Texting."
      : "Email isn't set up for this rooftop. Set it up under Rooftop → Integrations → Email.";
    case 'no_address': return text ? 'No mobile number on file. Add one on the customer page.' : 'No email address on file. Add one on the customer page.';
    case 'suppressed': return text ? 'They opted out of texts (replied STOP).' : 'They unsubscribed, or earlier emails bounced.';
    case 'no_consent': return 'They haven\'t agreed to texts about their account. If they have, click "They agreed" above.';
    case 'no_relationship': return 'Not a customer of this rooftop.';
    case 'a2p_not_approved': return "The sending number's A2P 10DLC campaign isn't approved yet (Rooftop → Integrations → Texting).";
    case 'frequency_cap': return 'The weekly limit of texts to this number is reached.';
    default: return reason ?? 'Not sent.';
  }
}
/** a template value the message needs but doesn't have (409 template_incomplete), in words */
export const MISSING_VALUE: Record<string, string> = {
  'dealership.phone': 'The rooftop has no phone number. Every text and email tells customers to call it, so nothing can be sent until you add it under Rooftop.',
  'dealership.name': 'The rooftop has no name. Add it under Rooftop.',
  'customer.first_name': "The customer has no first name. Add it on the customer page.",
  'loan.next_due_date': 'The loan has no next due date.',
};
