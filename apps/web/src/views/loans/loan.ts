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
