// SPDX-License-Identifier: AGPL-3.0-or-later
// Repair orders: the API's shapes and the words the screens use for them.
import type { JobStatus, PayType, RoTotals } from '@dmsamurai/shared/ro';
import type { Tone } from '../inventory/inventory';

export const RO_STATUS: Record<string, string> = {
  estimate: 'Estimate', open: 'In the shop', completed: 'Work done', invoiced: 'Invoiced, unpaid', closed: 'Closed', voided: 'Voided',
};
export const RO_TONE: Record<string, Tone> = { estimate: 'info', open: 'warning', completed: 'success', invoiced: 'danger', closed: 'neutral', voided: 'neutral' };
export const JOB_STATUS: Record<JobStatus, string> = { recommended: 'Waiting for approval', approved: 'Approved', declined: 'Declined', completed: 'Done' };
export const PAY_TYPE: Record<PayType, string> = { customer: 'Customer pay', service_contract: 'Service contract', goodwill: 'Goodwill (no charge)',
  dealer_warranty: 'Our warranty (no charge)', internal: 'Internal' };
export const CLAIM_STATUS: Record<string, string> = { draft: 'Not sent yet', submitted: 'Billed, unpaid', paid: 'Paid', short_paid: 'Paid less than billed' };
export const APPROVAL: Record<string, string> = { in_person: 'In person', phone_recorded: 'By phone', text: 'By text', email: 'By email', signature: 'Signed estimate' };
export const PAYMENT_METHOD: Record<string, string> = { cash: 'Cash', credit_card: 'Credit card', financing: 'Financed (outside company)' };
// payments taken before service went cash / card / financed only
export const PAID_BY: Record<string, string> = { ...PAYMENT_METHOD, check: 'Check', debit_card: 'Debit card', ach: 'Bank transfer (ACH)' };

export interface RoPartForm {
  partId?: string | null; stocked?: boolean; onHand?: string | null; warrantyMonths?: number | null; // linked to the parts catalog
  taxable: boolean;
  partNumber: string; description: string; quantity: string; unitCost: string; unitPrice: string }
export interface RoJobForm {
  id?: string; lineCode?: string; payType: PayType; status: JobStatus; complaint: string; cause: string; correction: string;
  hours: string; rate: string; technicianId: string | null; technician?: string | null; declinedReason: string; parts: RoPartForm[];
  sublets: RoSubletForm[];
  photos?: { cause: string[]; correction: string[] }; // photo ids; saved on their own, not with the form
}
/** work sent to another shop; vendorId '' with a vendorName makes a new vendor */
export interface RoSubletForm { vendorId: string | null; vendorName: string; description: string; invoiceNo: string; cost: string; price: string }
export interface RoClaimForm {
  providerId: string | null; providerName: string; contractNumber: string; authorizationNumber: string; authorizedAmount: string | null; deductible: string;
}
export interface RoClaim extends RoClaimForm {
  id: string; providerNumber: string; status: string; submittedAt: string | null; paidAmount: string | null; paidAt: string | null; note: string | null;
}
export interface RoFeeForm { code: string; description: string; amount: string; taxable: boolean }
export interface RoDetail {
  ro: {
    id: string; roNumber: string; roType: 'customer' | 'internal'; status: string; mileageIn: number | null; mileageOut: number | null;
    promisedAt: string | null; openedAt: string; completedAt: string | null; invoicedAt: string | null; closedAt: string | null;
    authorizedAmount: string | null; authorizationMethod: string | null; authorizedAt: string | null; authorizedBy: string | null; advisor: string | null; taxRate: string;
  };
  vehicle: { vin: string; modelYear: number; make: string; model: string; trim: string | null; stockNumber: string | null; inventoryUnitId: string | null };
  customer: { id: string; name: string | null; customerNumber: string; phone: string | null; email: string | null } | null;
  jobs: RoJobForm[]; fees: RoFeeForm[];
  payments: { id: string; method: string; amount: string; processor_ref: string | null; received_at: string; received_by: string | null }[];
  totals: RoTotals; paid: string; balance: string; canWrite: boolean; claim: RoClaim | null;
}
export interface ServiceOptions {
  technicians: { id: string; name: string }[]; rates: { customer: string | null; internal: string | null };
  feeCodes: Record<string, string>; taxRate: string; canSetRates: boolean;
}
