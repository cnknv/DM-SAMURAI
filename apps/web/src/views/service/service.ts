// SPDX-License-Identifier: AGPL-3.0-or-later
// Repair orders: the API's shapes and the words the screens use for them.
import type { JobStatus, PayType, RoTotals } from '@dmsamurai/shared/ro';
import type { Tone } from '../inventory/inventory';

export const RO_STATUS: Record<string, string> = {
  estimate: 'Estimate', open: 'In the shop', completed: 'Work done', invoiced: 'Invoiced, unpaid', closed: 'Closed', voided: 'Voided',
};
export const RO_TONE: Record<string, Tone> = { estimate: 'info', open: 'warning', completed: 'success', invoiced: 'danger', closed: 'neutral', voided: 'neutral' };
export const JOB_STATUS: Record<JobStatus, string> = { recommended: 'Waiting for approval', approved: 'Approved', declined: 'Declined', completed: 'Done' };
export const PAY_TYPE: Record<PayType, string> = { customer: 'Customer pay', goodwill: 'Goodwill (no charge)', dealer_warranty: 'Our warranty (no charge)', internal: 'Internal' };
export const APPROVAL: Record<string, string> = { in_person: 'In person', phone_recorded: 'By phone', text: 'By text', email: 'By email', signature: 'Signed estimate' };
export const PAYMENT_METHOD: Record<string, string> = { cash: 'Cash', check: 'Check', debit_card: 'Debit card', credit_card: 'Credit card', ach: 'Bank transfer (ACH)' };

export interface RoPartForm {
  partId?: string | null; stocked?: boolean; onHand?: string | null; warrantyMonths?: number | null; // linked to the parts catalog
  taxable: boolean;
  partNumber: string; description: string; quantity: string; unitCost: string; unitPrice: string }
export interface RoJobForm {
  id?: string; lineCode?: string; payType: PayType; status: JobStatus; complaint: string; cause: string; correction: string;
  hours: string; rate: string; technicianId: string | null; technician?: string | null; declinedReason: string; parts: RoPartForm[];
}
export interface RoFeeForm { code: string; description: string; amount: string; taxable: boolean }
export interface RoDetail {
  ro: {
    id: string; roNumber: string; roType: 'customer' | 'internal'; status: string; mileageIn: number | null; mileageOut: number | null;
    promisedAt: string | null; openedAt: string; completedAt: string | null; invoicedAt: string | null; closedAt: string | null;
    authorizedAmount: string | null; authorizationMethod: string | null; authorizedAt: string | null; advisor: string | null; taxRate: string;
  };
  vehicle: { vin: string; modelYear: number; make: string; model: string; trim: string | null; stockNumber: string | null; inventoryUnitId: string | null };
  customer: { id: string; name: string | null; customerNumber: string; phone: string | null; email: string | null } | null;
  jobs: RoJobForm[]; fees: RoFeeForm[];
  payments: { id: string; method: string; amount: string; processor_ref: string | null; received_at: string; received_by: string | null }[];
  totals: RoTotals; paid: string; balance: string; canWrite: boolean;
}
export interface ServiceOptions {
  technicians: { id: string; name: string }[]; rates: { customer: string | null; internal: string | null };
  feeCodes: Record<string, string>; taxRate: string; canSetRates: boolean;
}
