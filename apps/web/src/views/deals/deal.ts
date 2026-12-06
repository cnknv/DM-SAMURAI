// SPDX-License-Identifier: AGPL-3.0-or-later
// Labels shared by the deal screens.
import { toneBadge, type Tone } from '../inventory/inventory';

export const DEAL_TYPES: Record<string, string> = { cash: 'Cash', outside_finance: 'Outside finance', bhph: 'Buy here pay here', wholesale: 'Wholesale' };
export const DEAL_STATUS: Record<string, string> = {
  quote: 'Quote', pending: 'Pending', contracted: 'Contracted', funded: 'Funded', finalized: 'Sold', unwound: 'Unwound', cancelled: 'Cancelled',
};
export const PAYMENT_METHODS = { cash: 'Cash', check: 'Check', card: 'Card', ach: 'Bank transfer (ACH)', money_order: 'Money order', wire: 'Wire' };
export const LENDER_TYPES = { bank: 'Bank', credit_union: 'Credit union', subprime: 'Subprime lender', other: 'Other' };

const TONES: Record<string, Tone> = { quote: 'info', finalized: 'success', cancelled: 'neutral', unwound: 'danger' };
export const dealTone = (status: string) => toneBadge(TONES[status] ?? 'warning');
