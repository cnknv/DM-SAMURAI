// SPDX-License-Identifier: AGPL-3.0-or-later
// Customer form shape, shared by the customer page and "add the buyer" on a new deal.
import { formatPhone } from '@dmsamurai/shared/phone';
import { ApiError, type Issue } from '../../api';

export interface CustomerListRow {
  id: string; customer_number: string; customer_type: string; display_name: string; phone: string | null; email: string | null;
  city: string | null; cars_bought: string; do_not_contact: boolean; created_at: string;
  [key: string]: unknown;
}

export const PHONE_TYPES = { mobile: 'Mobile', home: 'Home', work: 'Work' };
export const LANGUAGES = { en: 'English', es: 'Spanish' };

export const emptyCustomer = () => ({
  customerType: 'individual', firstName: '', middleName: '', lastName: '', suffix: '', businessName: '',
  phone: '', phoneType: 'mobile', email: '', line1: '', line2: '', city: '', state: '', postalCode: '', county: '',
  preferredLanguage: 'en', doNotContact: false,
});
export type CustomerForm = ReturnType<typeof emptyCustomer>;

/** Form → API body. The address is sent only when any part of it is filled in. */
export function customerBody(f: CustomerForm) {
  const hasAddress = [f.line1, f.line2, f.city, f.state, f.postalCode].some((v) => v.trim());
  return {
    customerType: f.customerType, firstName: f.firstName, middleName: f.middleName, lastName: f.lastName, suffix: f.suffix,
    businessName: f.businessName, phone: f.phone, phoneType: f.phoneType, email: f.email,
    address: hasAddress ? { line1: f.line1, line2: f.line2, city: f.city, state: f.state, postalCode: f.postalCode, county: f.county } : null,
    preferredLanguage: f.preferredLanguage, doNotContact: f.doNotContact,
  };
}

/** API field errors → { fieldName: message }, with "address.city" → "city", "newBuyer.lastName" → "lastName". */
export function customerErrors(err: unknown): Record<string, string> {
  if (!(err instanceof ApiError) || err.code !== 'invalid_input') return {};
  return Object.fromEntries(err.issues.map((i: Issue) => [i.path.replace(/^(newBuyer\.)?(address\.)?/, ''), i.message]));
}

export const showPhone = (v: string | null) => (v ? formatPhone(v) : '');
