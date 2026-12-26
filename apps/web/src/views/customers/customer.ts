// SPDX-License-Identifier: AGPL-3.0-or-later
// Customer form shape, shared by the customer page and "add the buyer" on a new deal.
import { formatPhone } from '@dmsamurai/shared/phone';
import { ApiError, type Issue } from '../../api';

export interface CustomerListRow {
  id: string; customer_number: string; customer_type: string; display_name: string; phone: string | null; email: string | null;
  city: string | null; cars_bought: string; do_not_contact: boolean; created_at: string;
  is_customer: boolean; customer_kind: string | null; lead_status: string | null; lead_source: string | null; appointment_at: string | null; interested_in: string | null; salesperson?: string | null;
  [key: string]: unknown;
}

// leads: people interested in a car who haven't signed or come in yet (see db/migrations/20261210000000_leads.sql)
export const LEAD_SOURCES: Record<string, string> = {
  walk_in: 'Walk-in', phone: 'Phone call', website: 'Website', facebook: 'Facebook', cars_com: 'Cars.com', cargurus: 'CarGurus',
  autotrader: 'Autotrader', referral: 'Referral', other: 'Other',
};
export const LEAD_STATUS: Record<string, string> = {
  new: 'New', contacted: 'Contacted', appointment: 'Visit scheduled', shown: 'Visited', sold: 'Sold', lost: 'Lost',
};

// what a customer comes to us for (master.v_customer_list.customer_kind)
export const CUSTOMER_KINDS: Record<string, string> = { sales: 'Sales', service: 'Service', both: 'Sales & service' };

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
  return Object.fromEntries(err.issues.map((i: Issue) => [i.path.replace(/^(newBuyer\.|newCustomer\.|customer\.)?(address\.)?/, ''), i.message]));
}

export const showPhone = (v: string | null) => (v ? formatPhone(v) : '');
