// SPDX-License-Identifier: AGPL-3.0-or-later
// Paperwork: the rooftop's logo and its own wording (terms of sale, return policy, privacy notice), and the PDFs
// printed from them: the bill of sale, the FTC Buyers Guide and the privacy notice; and the rooftop's own documents,
// with {{fields}} filled in from the deal.
// The wording is HTML from the editor, cleaned to a small tag set on save, so the PDF renderer only ever sees those tags.
import { money } from '@dmsamurai/shared/money';
import { formatPhone } from '@dmsamurai/shared/phone';
import type { DB } from '@dmsamurai/shared/db-types';
import type { FastifyInstance, FastifyReply } from 'fastify';
import { sql, type Kysely, type Selectable } from 'kysely';
import type { PDFImage } from 'pdf-lib';
import sanitizeHtml from 'sanitize-html';
import sharp from 'sharp';
import { z } from 'zod';
import { DESK, loadDeal } from './deals.js';
import { kysely } from './kysely.js';
import { Pdf, usd, usDate } from './pdf.js';
import { requireAdmin } from './rooftop.js';
import { files } from './storage.js';
import { HttpError, inDealership, requireSession, type Staff } from './tenant.js';
import { badInput } from './validate.js';

export const TEXT_KINDS = ['sale_terms', 'return_policy', 'privacy_notice', 'loan_terms'] as const;
type Kind = (typeof TEXT_KINDS)[number];
const TAGS = ['p', 'h2', 'h3', 'strong', 'em', 'b', 'i', 'ul', 'ol', 'li', 'br'];
const MAX_HTML = 50_000;
const MAX_LOGO = 5 * 1024 * 1024;
const UUID = z.guid();
const DOCS = ['packet', 'bill_of_sale', 'buyers_guide', 'privacy_notice', 'installment_contract', 'payment_schedule'] as const;
const LOAN_VIEWERS = ['owner', 'manager', 'office', 'f_and_i', 'collections'];
const METHOD_LABELS: Record<string, string> = { cash: 'Cash', check: 'Check', money_order: 'Money order', debit_card: 'Debit card',
  credit_card: 'Credit card', ach: 'Bank transfer (ACH)', cash_app_or_p2p: 'Cash App / Zelle / P2P', payment_kiosk: 'Payment kiosk' };

/** the {{fields}} a custom document can use, with what the editor shows for each */
export const FIELDS: Record<string, string> = {
  'today': "Today's date",
  'dealer.name': 'Rooftop name', 'dealer.address': 'Rooftop address', 'dealer.phone': 'Rooftop phone', 'dealer.license': 'Dealer license #',
  'deal.number': 'Deal #', 'deal.date': 'Contract date', 'deal.price': 'Vehicle price', 'deal.total': 'Total cash price',
  'deal.down_payment': 'Down payment', 'deal.balance_due': 'Balance due', 'salesperson.name': 'Salesperson',
  'buyer.name': 'Buyer name', 'buyer.number': 'Customer #', 'buyer.address': 'Buyer address', 'buyer.phone': 'Buyer phone', 'buyer.email': 'Buyer email',
  'vehicle.description': 'Year, make, model', 'vehicle.vin': 'VIN', 'vehicle.stock_number': 'Stock #', 'vehicle.color': 'Color',
  'vehicle.odometer': 'Odometer at sale',
  'trade.description': 'Trade-in year, make, model', 'trade.vin': 'Trade-in VIN',
  'loan.amount_financed': 'Amount financed (BHPH)', 'loan.apr': 'APR (BHPH)', 'loan.payment': 'Payment (BHPH)',
  'loan.frequency': 'Payment frequency (BHPH)', 'loan.number_of_payments': 'Number of payments (BHPH)',
  'loan.first_due_date': 'First payment due (BHPH)', 'loan.finance_charge': 'Finance charge (BHPH)',
  'loan.total_of_payments': 'Total of payments (BHPH)',
};
const FIELD_RE = /\{\{\s*([a-z_.]+)\s*\}\}/g;
const escapeHtml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
/** fills in the {{fields}}; the values are text, escaped so they can't add tags */
export const fillFields = (html: string, values: Record<string, string>) =>
  html.replace(FIELD_RE, (_, k: string) => escapeHtml(values[k] ?? ''));
const CustomDocInput = z.object({
  id: UUID.optional(),
  title: z.string().trim().min(1).max(100),
  html: z.string().max(MAX_HTML * 2),
  inPacket: z.boolean(),
  signatures: z.boolean(),
});

const logoKey = (dealershipId: string) => `logos/${dealershipId}/logo.png`;
const requireDesk = (staff: Staff) => {
  if (!staff.roles.some((r) => DESK.includes(r))) throw new HttpError(403, 'not_allowed');
};

/** What the editor sent, down to the tags the PDF prints; '' when nothing readable is left. */
export function cleanHtml(html: string) {
  const clean = sanitizeHtml(html, { allowedTags: TAGS, allowedAttributes: {} }).trim();
  return sanitizeHtml(clean, { allowedTags: [], allowedAttributes: {} }).replace(/&nbsp;/g, ' ').trim() ? clean : '';
}

type Dealer = Selectable<DB['platform.dealership']>;

export async function loadDealer(k: Kysely<DB>, staff: Staff) {
  const [dealer, texts] = await Promise.all([
    k.selectFrom('platform.dealership').selectAll().where('id', '=', staff.dealershipId).executeTakeFirstOrThrow(),
    k.selectFrom('sales.document_text').select(['kind', 'body_html']).execute(),
  ]);
  const logo = dealer.logo_updated_at ? await files.get(logoKey(staff.dealershipId)) : null;
  return { dealer, logo, text: Object.fromEntries(texts.map((t) => [t.kind, t.body_html])) as Partial<Record<Kind, string>> };
}

const cityLine = (d: { city: string | null; state: string | null; postal_code: string | null }) =>
  [d.city, [d.state, d.postal_code].filter(Boolean).join(' ')].filter(Boolean).join(', ');

/** logo on the left, the dealer's name, address, phone and license beside it */
export function letterhead(pdf: Pdf, d: Dealer, logo: PDFImage | null) {
  const top = pdf.y;
  const h = logo ? pdf.image(logo, pdf.left, 150, 54) : 0;
  const x = logo ? pdf.left + 170 : pdf.left;
  pdf.text(d.legal_name ?? d.name, { size: 12, bold: true, x });
  for (const line of [d.address_line1, d.address_line2, cityLine(d), d.phone && formatPhone(d.phone),
    d.dealer_license_no && `Dealer license # ${d.dealer_license_no}`]) {
    if (line) pdf.text(line, { size: 9, x });
  }
  pdf.y = Math.min(pdf.y, top - h) - 6;
  pdf.rule();
}

export function title(pdf: Pdf, s: string) {
  pdf.text(s, { size: 16, bold: true });
  pdf.gap(6);
}

const vehicleName = (v: { model_year: number | null; make: string | null; model: string | null; trim?: string | null }) =>
  [v.model_year, v.make, v.model, v.trim].filter(Boolean).join(' ');

// The FTC's Used Car Rule (16 CFR 455). shortcut: the wording follows the FTC's form as of the 2024 revision;
// compare it against ftc.gov's current Buyers Guide whenever the FTC changes the rule.
const DEFECTS: [string, string][] = [
  ['Frame & Body', 'Frame: cracks, corrective welds, or rusted through. Dogtracks: bent or twisted frame.'],
  ['Engine', 'Oil leakage, excluding normal seepage. Cracked block or head. Belts missing or inoperable. Knocks or misses related to camshaft lifters and push rods. Abnormal exhaust discharge.'],
  ['Transmission & Drive Shaft', 'Improper fluid level or leakage, excluding normal seepage. Cracked or damaged case which is visible. Abnormal noise or vibration caused by faulty transmission or drive shaft. Improper shifting or functioning in any gear. Manual clutch slips or chatters.'],
  ['Differential', 'Improper fluid level or leakage, excluding normal seepage. Cracked or damaged housing which is visible. Abnormal noise or vibration caused by faulty differential.'],
  ['Cooling System', 'Leakage including radiator. Improperly functioning water pump.'],
  ['Electrical System', 'Battery leakage. Improperly functioning alternator, generator, battery, or starter.'],
  ['Fuel System', 'Visible leakage.'],
  ['Inoperable Accessories', 'Gauges or warning devices. Air conditioner. Heater & defroster.'],
  ['Brake System', 'Failure warning light broken. Pedal not firm under pressure (DOT spec.). Not enough pedal reserve (DOT spec.). Does not stop vehicle in straight line (DOT spec.). Hoses damaged. Drum or rotor too thin (Mfgr. specs.). Lining or pad thickness less than 1/32 inch. Power unit not operating or leaking. Structural or mechanical parts damaged.'],
  ['Steering System', 'Too much free play at steering wheel (DOT specs.). Free play in linkage more than 1/4 inch. Steering gear binds or jams. Front wheels aligned incorrectly (DOT specs.). Power unit belts cracked or slipping. Power unit fluid level improper.'],
  ['Suspension System', 'Ball joint seals damaged. Structural parts bent or damaged. Stabilizer bar disconnected. Spring broken. Shock absorber mounting loose. Rubber bushings damaged or missing. Radius rod damaged or missing. Shock absorber leaking or functioning improperly.'],
  ['Tires', 'Tread depth less than 2/32 inch. Sizes mismatched. Visible damage.'],
  ['Wheels', 'Visible cracks, damage or repairs. Mounting bolts loose or missing.'],
  ['Exhaust System', 'Leakage.'],
];

interface GuideCar { model_year: number | null; make: string | null; model: string | null; vin: string | null; stock_number: string | null }

/** the two-sided window form; its pages carry no page numbers */
function buyersGuide(pdf: Pdf, d: Dealer, car: GuideCar, type: string, terms: string | null) {
  pdf.unnumbered.add(pdf.page);
  pdf.text('BUYERS GUIDE', { size: 26, bold: true, align: 'center' });
  pdf.gap(4);
  pdf.runs([{ text: 'IMPORTANT: ', bold: true }, { text: 'Spoken promises are difficult to enforce. Ask the dealer to put all promises in writing. Keep this form.' }], { size: 10 });
  pdf.gap(8);
  pdf.fields([['Vehicle make', car.make], ['Model', car.model], ['Year', car.model_year == null ? '' : String(car.model_year)],
    ['Vehicle identification number (VIN)', car.vin], ['Dealer stock number (optional)', car.stock_number]], 2, 11);
  pdf.rule();
  pdf.heading('Warranties for this vehicle:', 13);
  if (type === 'implied_only') {
    pdf.checkbox(true, [{ text: 'IMPLIED WARRANTIES ONLY. ', bold: true }, { text: "The dealer doesn't make any promises to fix things that need repair when you buy the vehicle or afterward. But implied warranties under your state's laws may give you some rights to have the dealer take care of serious problems that were not apparent when you bought the vehicle." }], { size: 10.5 });
  } else {
    pdf.checkbox(type === 'as_is', [{ text: 'AS IS - NO DEALER WARRANTY. ', bold: true }, { text: 'THE DEALER DOES NOT PROVIDE A WARRANTY FOR ANY REPAIRS AFTER SALE.' }], { size: 10.5 });
  }
  const warranty = type.startsWith('dealer_warranty');
  pdf.checkbox(warranty, [{ text: 'DEALER WARRANTY', bold: true }], { size: 10.5 });
  pdf.checkbox(type === 'dealer_warranty_full', [{ text: 'FULL WARRANTY.', bold: true }], { size: 10, x: pdf.left + 22 });
  pdf.checkbox(type === 'dealer_warranty_limited', [{ text: 'LIMITED WARRANTY. ', bold: true }, { text: 'The dealer will pay the share of the labor and parts shown below for the covered systems that fail during the warranty period. Ask the dealer for a copy of the warranty, and for any documents that explain warranty coverage, exclusions, and the dealer\'s repair obligations. Implied warranties under your state\'s laws may give you even more rights.' }], { size: 10, x: pdf.left + 22 });
  if (warranty) pdf.fields([['Systems covered, share paid and duration', terms || '(not filled in: ask the dealer)']], 1, 10);
  pdf.gap(4);
  pdf.heading('Non-dealer warranties for this vehicle:', 11);
  pdf.checkbox(false, [{ text: "MANUFACTURER'S WARRANTY STILL APPLIES. ", bold: true }, { text: "The manufacturer's original warranty has not expired on some components of the vehicle." }], { size: 9.5 });
  pdf.checkbox(false, [{ text: "MANUFACTURER'S USED VEHICLE WARRANTY APPLIES.", bold: true }], { size: 9.5 });
  pdf.checkbox(false, [{ text: 'OTHER USED VEHICLE WARRANTY APPLIES.', bold: true }], { size: 9.5 });
  pdf.checkbox(false, [{ text: 'SERVICE CONTRACT. ', bold: true }, { text: 'A service contract on this vehicle is available for an extra charge. Ask for details about coverage, deductible, price, and exclusions.' }], { size: 9.5 });
  pdf.gap(4);
  pdf.runs([{ text: 'ASK THE DEALER IF YOUR MECHANIC CAN INSPECT THE VEHICLE ON OR OFF THE LOT.', bold: true }], { size: 10 });
  pdf.gap(4);
  pdf.runs([{ text: 'OBTAIN A VEHICLE HISTORY REPORT AND CHECK FOR OPEN SAFETY RECALLS. ', bold: true }, { text: 'For information on how to obtain a vehicle history report, visit ftc.gov/usedcars. To check for open safety recalls, visit safercar.gov. You will need the vehicle identification number (VIN) shown above to make the best use of these resources.' }], { size: 9.5 });
  pdf.gap(4);
  pdf.runs([{ text: 'SEE OTHER SIDE for important additional information, including a list of major defects that may occur in used motor vehicles.', bold: true }], { size: 10 });
  pdf.gap(4);
  pdf.text('Si el concesionario gestiona la venta en español, pídale una copia de la Guía del Comprador en español.', { size: 9.5, italic: true });

  pdf.newPage();
  pdf.unnumbered.add(pdf.page);
  pdf.text('Here is a list of some major defects that may occur in used motor vehicles.', { size: 10.5, bold: true });
  pdf.gap(4);
  for (const [system, defects] of DEFECTS) pdf.runs([{ text: `${system}: `, bold: true }, { text: defects }], { size: 8.5 });
  pdf.rule();
  pdf.fields([['Dealer name', d.legal_name ?? d.name], ['Telephone', d.phone && formatPhone(d.phone)],
    ['Address', [d.address_line1, d.address_line2, cityLine(d)].filter(Boolean).join(', ')]], 2, 10);
  pdf.fields([['For complaints after sale, contact', [d.name, d.phone && formatPhone(d.phone)].filter(Boolean).join(', ')]], 1, 10);
  pdf.rule();
  pdf.runs([{ text: 'IMPORTANT: ', bold: true }, { text: 'The information on this form is part of any contract to buy this vehicle. Removal of this label from a motor vehicle prior to consumer purchase (except for purpose of test-driving) is a violation of federal law (16 C.F.R. 455).' }], { size: 9 });
}

type Deal = Awaited<ReturnType<typeof loadDeal>>;
const ODOMETER = { actual: 'reflects the actual mileage', exceeds_mechanical_limits: 'reflects mileage in excess of its mechanical limits', not_actual: 'is not the actual mileage (WARNING: odometer discrepancy)' } as const;

function billOfSale(pdf: Pdf, d: Dealer, logo: PDFImage | null, deal: Deal, address: string | null, text: Partial<Record<Kind, string>>) {
  const { deal: row, unit, buyer, totals, trade, financing } = deal;
  letterhead(pdf, d, logo);
  title(pdf, 'BILL OF SALE');
  pdf.fields([['Deal #', row.deal_number], ['Date', usDate(row.contract_date) || usDate(new Date().toISOString().slice(0, 10))],
    ['Salesperson', deal.salesperson], ['Sale type', { cash: 'Cash', outside_finance: 'Financed (outside lender)', bhph: 'Buy here, pay here' }[row.deal_type] ?? row.deal_type]]);
  pdf.heading('Buyer');
  pdf.fields([['Name', buyer.display_name], ['Customer #', buyer.customer_number], ['Address', address], ['Phone', buyer.phone && formatPhone(buyer.phone)], ['Email', buyer.email]]);
  pdf.heading('Vehicle');
  pdf.fields([['Vehicle', vehicleName(unit)], ['VIN', unit.vin], ['Stock #', unit.stock_number], ['Color', unit.exterior_color],
    ['Odometer at sale', row.odometer_out == null ? null : `${row.odometer_out.toLocaleString('en-US')} miles`]]);
  if (row.odometer_status && row.odometer_out != null) {
    pdf.gap(2);
    pdf.text('Odometer statement: to the best of the seller\'s knowledge the odometer reading above', { size: 9 });
    for (const [k, label] of Object.entries(ODOMETER)) pdf.checkbox(row.odometer_status === k, [{ text: label }], { size: 9, x: pdf.left + 12 });
  }
  if (trade) {
    pdf.heading('Trade-in');
    pdf.fields([['Vehicle', vehicleName(trade)], ['VIN', trade.vin], ['Odometer', trade.odometer == null ? null : `${trade.odometer.toLocaleString('en-US')} miles`],
      ['Payoff to', trade.payoff_lender]]);
  }
  pdf.heading('Price');
  pdf.amount('Vehicle price', usd(row.selling_price));
  if (!money(row.discount).isZero()) pdf.amount('Discount', usd(`-${row.discount}`), { indent: 10 });
  for (const f of deal.fees) pdf.amount(f.description || deal.feeCodes[f.fee_code as keyof typeof deal.feeCodes]?.label || f.fee_code, usd(f.amount), { indent: 10 });
  pdf.amount(`Sales tax${row.sales_tax_rate ? ` (${money(row.sales_tax_rate).toString()}% of ${usd(totals.taxableAmount)})` : ''}`, usd(totals.salesTax), { indent: 10 });
  pdf.amount('Total cash price', usd(totals.totalPrice), { bold: true, line: true });
  if (trade) {
    pdf.amount('Less trade-in allowance', usd(`-${totals.tradeAllowance}`), { indent: 10 });
    if (!money(totals.tradePayoff).isZero()) pdf.amount('Plus payoff owed on the trade-in', usd(totals.tradePayoff), { indent: 10 });
  }
  if (!money(totals.downPayment).isZero()) pdf.amount(`Less ${row.deal_type === 'cash' ? 'paid' : 'down payment'}${deal.paymentMethod ? ` (${deal.paymentMethod.replace(/_/g, ' ')})` : ''}`, usd(`-${totals.downPayment}`), { indent: 10 });
  pdf.amount(row.deal_type === 'outside_finance' ? 'Amount financed' : 'Balance due', usd(totals.balanceDue), { bold: true, line: true });
  if (row.deal_type === 'outside_finance' && financing) {
    pdf.heading('Financing');
    pdf.fields([['Lender', financing.lender_name], ['APR', financing.apr && `${money(financing.apr).toString()}%`],
      ['Term', financing.term_months ? `${financing.term_months} months` : null], ['Payment', financing.payment && usd(financing.payment)],
      ['First payment', usDate(financing.first_payment_date)]]);
    pdf.text('The lender\'s retail installment contract, signed separately, sets the terms of the loan.', { size: 8.5, italic: true });
  }
  pdf.gap(6);
  // 16 CFR 455.3(b): this exact sentence must be in the sale contract (Spanish sales use the Spanish version)
  pdf.runs([{ text: 'The information you see on the window form for this vehicle is part of this contract. Information on the window form overrides any contrary provisions in the contract of sale.', bold: true }], { size: 10 });
  for (const [kind, label] of [['sale_terms', 'Terms of sale'], ['return_policy', 'Return policy']] as const) {
    if (!text[kind]) continue;
    pdf.heading(label);
    pdf.html(text[kind]!);
  }
  pdf.ensure(110); // both signature rows on the same page
  pdf.signatures(['Buyer', 'Date']);
  pdf.signatures([`For ${d.name}`, 'Date']);
}

function fieldValues(d: Dealer, deal: Deal, address: string | null): Record<string, string> {
  const { deal: row, unit, buyer, totals, trade, loanPlan: plan } = deal;
  return {
    'today': usDate(new Date().toISOString().slice(0, 10)),
    'dealer.name': d.legal_name ?? d.name, 'dealer.address': [d.address_line1, d.address_line2, cityLine(d)].filter(Boolean).join(', '),
    'dealer.phone': d.phone ? formatPhone(d.phone) : '', 'dealer.license': d.dealer_license_no ?? '',
    'deal.number': row.deal_number, 'deal.date': usDate(row.contract_date), 'deal.price': usd(row.selling_price),
    'deal.total': usd(totals.totalPrice), 'deal.down_payment': usd(totals.downPayment), 'deal.balance_due': usd(totals.balanceDue),
    'salesperson.name': deal.salesperson ?? '',
    'buyer.name': buyer.display_name ?? '', 'buyer.number': buyer.customer_number ?? '', 'buyer.address': address ?? '',
    'buyer.phone': buyer.phone ? formatPhone(buyer.phone) : '', 'buyer.email': buyer.email ?? '',
    'vehicle.description': vehicleName(unit), 'vehicle.vin': unit.vin ?? '', 'vehicle.stock_number': unit.stock_number ?? '',
    'vehicle.color': unit.exterior_color ?? '',
    'vehicle.odometer': row.odometer_out == null ? '' : `${row.odometer_out.toLocaleString('en-US')} miles`,
    'trade.description': trade ? vehicleName(trade) : '', 'trade.vin': trade?.vin ?? '',
    'loan.amount_financed': plan ? usd(totals.balanceDue) : '', 'loan.apr': plan ? `${money(deal.bhph!.apr).toString()}%` : '',
    'loan.payment': plan ? usd(plan.payment) : '', 'loan.frequency': plan ? FREQ[deal.bhph!.payment_frequency] ?? '' : '',
    'loan.number_of_payments': plan ? String(plan.schedule.length) : '', 'loan.first_due_date': plan ? usDate(plan.schedule[0]!.dueDate) : '',
    'loan.finance_charge': plan ? usd(plan.financeCharge) : '', 'loan.total_of_payments': plan ? usd(plan.totalOfPayments) : '',
  };
}

type CustomDoc = { title: string; body_html: string; signatures: boolean };
function customDocument(pdf: Pdf, d: Dealer, logo: PDFImage | null, doc: CustomDoc, values: Record<string, string>) {
  letterhead(pdf, d, logo);
  title(pdf, doc.title);
  pdf.html(fillFields(doc.body_html, values), 10);
  if (doc.signatures) {
    pdf.ensure(110);
    pdf.signatures(['Buyer', 'Date']);
    pdf.signatures([`For ${d.name}`, 'Date']);
  }
}

const FREQ: Record<string, string> = { weekly: 'weekly', biweekly: 'every two weeks', semimonthly: 'twice a month', monthly: 'monthly' };

/** BHPH: the retail installment contract, with the federal Truth in Lending box (Regulation Z, 12 CFR 1026.18) */
function installmentContract(pdf: Pdf, d: Dealer, logo: PDFImage | null, deal: Deal, address: string | null, html: string | undefined) {
  const { deal: row, unit, buyer, totals, trade, bhph: t, loanPlan: plan } = deal;
  const p = plan!;
  letterhead(pdf, d, logo);
  title(pdf, 'RETAIL INSTALLMENT CONTRACT AND SECURITY AGREEMENT');
  pdf.fields([['Contract date', usDate(row.contract_date)], ['Deal #', row.deal_number],
    ['Buyer', buyer.display_name], ['Buyer address', address], ['Seller-creditor', d.legal_name ?? d.name],
    ['Seller address', [d.address_line1, d.address_line2, cityLine(d)].filter(Boolean).join(', ')]]);
  pdf.fields([['Vehicle', vehicleName(unit)], ['VIN', unit.vin], ['Stock #', unit.stock_number],
    ['Odometer', row.odometer_out == null ? null : `${row.odometer_out.toLocaleString('en-US')} miles`]]);
  pdf.gap(2);
  pdf.text('You, the buyer, may buy the vehicle above for cash or on credit. By signing this contract you choose to buy it on credit: you agree to pay the seller-creditor the Amount Financed and the Finance Charge on the payment schedule below.', { size: 9 });
  pdf.gap(6);
  // TILA: the down payment includes the trade-in's net value (negative equity is financed instead)
  const down = money(totals.downPayment).plus(money(totals.netTrade).gt(0) ? money(totals.netTrade) : money('0'));
  const salePrice = money(p.totalOfPayments).plus(down);
  pdf.boxes([
    { title: 'Annual percentage rate', note: 'The cost of your credit as a yearly rate.', value: `${money(t!.apr).toFixed(2)} %`, strong: true },
    { title: 'Finance charge', note: 'The dollar amount the credit will cost you.', value: usd(p.financeCharge), strong: true },
    { title: 'Amount financed', note: 'The amount of credit provided to you or on your behalf.', value: usd(totals.balanceDue) },
    { title: 'Total of payments', note: 'The amount you will have paid after you have made all payments as scheduled.', value: usd(p.totalOfPayments) },
    { title: 'Total sale price', note: `The total cost of your purchase on credit, including your down payment of ${usd(down.toFixed(2))}.`, value: usd(salePrice.toFixed(2)) },
  ]);
  pdf.heading('Your payment schedule', 10);
  const n = p.schedule.length;
  const same = p.finalPayment === p.payment;
  pdf.table([{ label: 'Number of payments', width: 2 }, { label: 'Amount of payments', width: 2, align: 'right' }, { label: 'When payments are due', width: 4 }], [
    [String(same ? n : n - 1), usd(p.payment), `${FREQ[t!.payment_frequency]}, starting ${usDate(p.schedule[0]!.dueDate)}`],
    ...(same || n === 1 ? [] : [['1', usd(p.finalPayment), `final payment, ${usDate(p.maturityDate)}`]]),
  ], 9);
  pdf.gap(4);
  const late = t!.late_fee_amount && money(t!.late_fee_amount).gt(0)
    ? `If a payment is more than ${t!.late_fee_grace_days ?? 0} days late, you will be charged ${usd(t!.late_fee_amount)}. ` : '';
  pdf.runs([
    { text: 'Late charge. ', bold: true }, { text: late || 'None. ' },
    { text: 'Prepayment. ', bold: true }, { text: 'If you pay off early, you will not have to pay a penalty. ' },
    { text: 'Security interest. ', bold: true }, { text: 'You are giving a security interest in the vehicle being purchased. ' },
    { text: 'See the rest of this contract for information about nonpayment, default, any required repayment in full before the scheduled date, and prepayment refunds and penalties.' },
  ], { size: 8.5 });
  pdf.gap(2);
  pdf.text('Simple interest: the Finance Charge is figured daily on the unpaid principal at the Annual Percentage Rate. The figures above assume each payment is made on its due date; paying early or late changes the Finance Charge and the final payment.', { size: 8, italic: true });
  pdf.heading('Itemization of the amount financed', 10);
  pdf.amount('Cash price of the vehicle', usd(totals.vehiclePrice));
  if (!money(totals.dealerFees).isZero()) pdf.amount('Dealer fees', usd(totals.dealerFees), { indent: 10 });
  if (!money(totals.governmentFees).isZero()) pdf.amount('Paid to public officials (title, registration)', usd(totals.governmentFees), { indent: 10 });
  pdf.amount('Sales tax', usd(totals.salesTax), { indent: 10 });
  pdf.amount('Total cash price', usd(totals.totalPrice), { bold: true, line: true });
  if (trade) {
    pdf.amount(`Trade-in allowance (${vehicleName(trade)})`, usd(`-${totals.tradeAllowance}`), { indent: 10 });
    if (!money(totals.tradePayoff).isZero()) pdf.amount(`Paid to ${trade.payoff_lender ?? 'the lienholder'} for the trade-in's payoff`, usd(totals.tradePayoff), { indent: 10 });
  }
  if (!money(totals.downPayment).isZero()) pdf.amount('Cash down payment', usd(`-${totals.downPayment}`), { indent: 10 });
  pdf.amount('Amount financed', usd(totals.balanceDue), { bold: true, line: true });
  pdf.gap(6);
  // 16 CFR 455.3(b): in the contract of sale
  pdf.runs([{ text: 'The information you see on the window form for this vehicle is part of this contract. Information on the window form overrides any contrary provisions in the contract of sale.', bold: true }], { size: 9 });
  pdf.gap(4);
  // 16 CFR 433.2: the FTC Holder Rule notice, required in a seller's consumer credit contract
  pdf.runs([{ text: 'NOTICE: ANY HOLDER OF THIS CONSUMER CREDIT CONTRACT IS SUBJECT TO ALL CLAIMS AND DEFENSES WHICH THE DEBTOR COULD ASSERT AGAINST THE SELLER OF GOODS OR SERVICES OBTAINED PURSUANT HERETO OR WITH THE PROCEEDS HEREOF. RECOVERY HEREUNDER BY THE DEBTOR SHALL NOT EXCEED AMOUNTS PAID BY THE DEBTOR HEREUNDER.', bold: true }], { size: 8.5 });
  if (html) {
    pdf.heading('Other terms', 10);
    pdf.html(html, 8.5);
  }
  pdf.ensure(110);
  pdf.text('By signing you agree to this contract and acknowledge you received a completed copy of it.', { size: 9, bold: true });
  pdf.signatures(['Buyer', 'Date']);
  pdf.signatures([`Seller-creditor: ${d.name}, by`, 'Date']);
}

/** BHPH: every installment, with what goes to interest and principal if each is paid on its due date */
function paymentSchedule(pdf: Pdf, d: Dealer, logo: PDFImage | null, deal: Deal) {
  const p = deal.loanPlan!;
  letterhead(pdf, d, logo);
  title(pdf, 'PAYMENT SCHEDULE');
  pdf.fields([['Buyer', deal.buyer.display_name], ['Deal #', deal.deal.deal_number], ['Vehicle', vehicleName(deal.unit)], ['VIN', deal.unit.vin],
    ['Amount financed', usd(deal.totals.balanceDue)], ['APR', `${money(deal.bhph!.apr).toFixed(2)} %`]]);
  pdf.text('If every payment is made on its due date. Paying early or late changes the interest, and so the final payment.', { size: 8.5, italic: true });
  pdf.gap(4);
  pdf.table([{ label: '#', width: 1 }, { label: 'Due', width: 2 }, { label: 'Payment', width: 2, align: 'right' }, { label: 'Interest', width: 2, align: 'right' },
    { label: 'Principal', width: 2, align: 'right' }, { label: 'Balance after', width: 2, align: 'right' }],
  p.schedule.map((s) => [String(s.n), usDate(s.dueDate), usd(s.payment), usd(s.interest), usd(s.principal), usd(s.balance)]));
  pdf.gap(4);
  pdf.amount('Total of payments', usd(p.totalOfPayments), { bold: true, line: true });
  pdf.amount('Finance charge', usd(p.financeCharge));
}

function privacyNotice(pdf: Pdf, d: Dealer, logo: PDFImage | null, html: string | undefined) {
  letterhead(pdf, d, logo);
  title(pdf, 'PRIVACY NOTICE');
  if (html) pdf.html(html, 10);
  else pdf.text('No privacy notice has been written yet. An owner can add one under Rooftop > Paperwork.', { italic: true });
}

export async function embedLogo(pdf: Pdf, logo: Buffer | null) {
  return logo ? pdf.doc.embedPng(logo) : null;
}

export function sendPdf(reply: FastifyReply, data: Buffer, filename: string) {
  return reply.type('application/pdf').header('cache-control', 'private, no-store')
    .header('content-disposition', `inline; filename="${filename.replace(/[^\w.-]/g, '_')}"`).send(data);
}

export function registerPaperworkRoutes(app: FastifyInstance) {
  // ---- logo (owners, admins) ----
  app.get('/api/admin/rooftop/logo', (req, reply) =>
    inDealership(req, async (_db, staff) => {
      const data = await files.get(logoKey(staff.dealershipId));
      if (!data) throw new HttpError(404, 'not_found');
      // the URL carries ?v=<logo_updated_at>, so a new logo is a new URL
      return reply.type('image/png').header('cache-control', 'private, max-age=86400').send(data);
    }));

  app.post('/api/admin/rooftop/logo', async (req) => {
    await requireSession(req); // before spending CPU on the image
    if (!req.isMultipart()) throw new HttpError(400, 'no_file');
    const file = await req.file();
    if (!file) throw new HttpError(400, 'no_file');
    if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.mimetype)) throw new HttpError(415, 'not_an_image');
    const input = await file.toBuffer().catch((err: { code?: string }) => {
      throw err.code === 'FST_REQ_FILE_TOO_LARGE' ? new HttpError(413, 'file_too_large') : err;
    });
    if (input.length > MAX_LOGO) throw new HttpError(413, 'file_too_large');
    // re-encoded: rejects anything that isn't an image and drops metadata; PNG keeps a transparent background
    const png = await sharp(input, { limitInputPixels: 50_000_000 }).rotate()
      .resize({ width: 1200, height: 400, fit: 'inside', withoutEnlargement: true }).png().toBuffer()
      .catch(() => { throw new HttpError(415, 'not_an_image'); });
    return inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      await files.put(logoKey(staff.dealershipId), png);
      const { updated } = await kysely(db).updateTable('platform.dealership').set({ logo_updated_at: sql`now()` })
        .where('id', '=', staff.dealershipId).returning(sql<string>`logo_updated_at::text`.as('updated')).executeTakeFirstOrThrow();
      await kysely(db).insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'dealership', record_id: staff.dealershipId,
        action: 'update', changed_fields: JSON.stringify({ logo: 'uploaded' }),
      }).execute();
      return { logoUpdatedAt: updated };
    });
  });

  app.post('/api/admin/rooftop/logo/delete', (req) =>
    inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      await kysely(db).updateTable('platform.dealership').set({ logo_updated_at: null }).where('id', '=', staff.dealershipId).execute();
      await kysely(db).insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'dealership', record_id: staff.dealershipId,
        action: 'update', changed_fields: JSON.stringify({ logo: 'removed' }),
      }).execute();
      await files.remove([logoKey(staff.dealershipId)]);
      return { ok: true };
    }));

  // ---- wording (owners, admins) ----
  app.get('/api/admin/rooftop/paperwork', (req) =>
    inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      const k = kysely(db);
      const [dealer, texts, documents] = await Promise.all([
        k.selectFrom('platform.dealership').select(sql<string | null>`logo_updated_at::text`.as('logo_updated_at'))
          .where('id', '=', staff.dealershipId).executeTakeFirstOrThrow(),
        k.selectFrom('sales.document_text').select(['kind', 'body_html']).execute(),
        k.selectFrom('sales.custom_document').select(['id', 'title', 'body_html as html', 'in_packet as inPacket', 'signatures'])
          .orderBy('title').execute(),
      ]);
      return {
        logoUpdatedAt: dealer.logo_updated_at, documents, fields: FIELDS,
        texts: Object.fromEntries(TEXT_KINDS.map((kind) => [kind, texts.find((t) => t.kind === kind)?.body_html ?? ''])),
      };
    }));

  app.post<{ Params: { kind: string } }>('/api/admin/rooftop/paperwork/:kind', async (req, reply) => {
    const kind = req.params.kind as Kind;
    if (!TEXT_KINDS.includes(kind)) throw new HttpError(404, 'not_found');
    const parsed = z.object({ html: z.string().max(MAX_HTML * 2) }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const html = cleanHtml(parsed.data.html);
    if (html.length > MAX_HTML) throw new HttpError(413, 'too_long');
    return inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      const k = kysely(db);
      if (!html) await k.deleteFrom('sales.document_text').where('kind', '=', kind).execute();
      else {
        await k.insertInto('sales.document_text')
          .values({ dealership_id: staff.dealershipId, kind, body_html: html, updated_by: staff.appUserId })
          .onConflict((oc) => oc.columns(['dealership_id', 'kind']).doUpdateSet({ body_html: html, updated_by: staff.appUserId, updated_at: sql`now()` }))
          .execute();
      }
      await k.insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'document_text', record_id: staff.dealershipId,
        action: 'update', changed_fields: JSON.stringify({ kind, length: html.length }),
      }).execute();
      return { html };
    });
  });

  // ---- the rooftop's own documents (owners, admins) ----
  app.post('/api/admin/rooftop/documents', async (req, reply) => {
    const parsed = CustomDocInput.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { id, title: docTitle, inPacket, signatures } = parsed.data;
    const html = cleanHtml(parsed.data.html);
    if (!html) throw new HttpError(400, 'empty');
    if (html.length > MAX_HTML) throw new HttpError(413, 'too_long');
    const unknown = [...html.matchAll(FIELD_RE)].map((m) => m[1]!).find((f) => !(f in FIELDS));
    if (unknown) return reply.code(400).send({ error: 'unknown_field', field: unknown });
    return inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      const k = kysely(db);
      const values = { title: docTitle, body_html: html, in_packet: inPacket, signatures, updated_by: staff.appUserId };
      const row = id
        ? await k.updateTable('sales.custom_document').set({ ...values, updated_at: sql`now()` }).where('id', '=', id)
          .returning('id').executeTakeFirst()
        : await k.insertInto('sales.custom_document').values({ ...values, dealership_id: staff.dealershipId }).returning('id').executeTakeFirstOrThrow();
      if (!row) throw new HttpError(404, 'not_found');
      await k.insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'custom_document', record_id: row.id,
        action: id ? 'update' : 'insert', changed_fields: JSON.stringify({ title: docTitle, length: html.length }),
      }).execute();
      return { id: row.id, title: docTitle, html, inPacket, signatures };
    });
  });

  app.post<{ Params: { id: string } }>('/api/admin/rooftop/documents/:id/delete', (req) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireAdmin(staff);
      const k = kysely(db);
      const row = await k.deleteFrom('sales.custom_document').where('id', '=', req.params.id).returning('title').executeTakeFirst();
      if (!row) throw new HttpError(404, 'not_found');
      await k.insertInto('platform.audit_log').values({
        dealership_id: staff.dealershipId, user_id: staff.appUserId, table_name: 'custom_document', record_id: req.params.id,
        action: 'delete', changed_fields: JSON.stringify({ title: row.title }),
      }).execute();
      return { ok: true };
    });
  });

  // ---- PDFs (the desk); opened in a new tab, so the rooftop comes in ?dealership= ----
  app.get<{ Params: { id: string }; Querystring: { doc?: string } }>('/api/deals/:id/paperwork.pdf', (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    // ?doc= is one of DOCS, or a custom document's id
    const customId = UUID.safeParse(req.query.doc).success ? req.query.doc! : null;
    const doc = (customId ? 'custom' : req.query.doc ?? 'packet') as (typeof DOCS)[number] | 'custom';
    if (doc !== 'custom' && !DOCS.includes(doc)) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireDesk(staff);
      const k = kysely(db);
      const deal = await loadDeal(k, req.params.id, staff);
      const [{ dealer, logo, text }, addr, iu, customs] = await Promise.all([
        loadDealer(k, staff),
        k.selectFrom('master.customer_address').select(['line1', 'line2', 'city', 'state', 'postal_code'])
          .where('customer_id', '=', deal.deal.buyer_id).orderBy('is_primary', 'desc').executeTakeFirst(),
        k.selectFrom('sales.inventory_unit').select('dealer_warranty_terms').where('id', '=', deal.unit.id).executeTakeFirstOrThrow(),
        doc === 'custom' || doc === 'packet'
          ? k.selectFrom('sales.custom_document').select(['title', 'body_html', 'signatures'])
            .$if(doc === 'custom', (q) => q.where('id', '=', customId!)).$if(doc === 'packet', (q) => q.where('in_packet', '=', true))
            .orderBy('title').execute()
          : [],
      ]);
      if (doc === 'custom' && !customs.length) throw new HttpError(404, 'not_found');
      const loanDocs = deal.deal.deal_type === 'bhph' && !!deal.loanPlan;
      if ((doc === 'installment_contract' || doc === 'payment_schedule') && !loanDocs) throw new HttpError(409, 'no_loan_terms');
      const address = !addr ? null : [addr.line1, addr.line2, cityLine(addr)].filter(Boolean).join(', ');
      const name = doc === 'custom' ? customs[0]!.title
        : { packet: 'Deal', bill_of_sale: 'Bill of sale', buyers_guide: 'Buyers Guide', privacy_notice: 'Privacy notice',
          installment_contract: 'Installment contract', payment_schedule: 'Payment schedule' }[doc];
      const pdf = await Pdf.create(`${name} ${deal.deal.deal_number}`);
      const img = await embedLogo(pdf, logo);
      let first = true;
      const page = () => { if (!first) pdf.newPage(); first = false; };
      if (doc === 'packet' || doc === 'bill_of_sale') {
        page();
        billOfSale(pdf, dealer, img, deal, address, text);
      }
      if (doc === 'installment_contract' || (doc === 'packet' && loanDocs)) {
        page();
        installmentContract(pdf, dealer, img, deal, address, text.loan_terms);
      }
      if (doc === 'payment_schedule' || (doc === 'packet' && loanDocs)) {
        page();
        paymentSchedule(pdf, dealer, img, deal);
      }
      if (doc === 'packet' || doc === 'buyers_guide') {
        page();
        buyersGuide(pdf, dealer, deal.unit, deal.deal.buyers_guide_type ?? deal.unit.buyers_guide_type ?? 'as_is', iu.dealer_warranty_terms);
      }
      if (doc === 'privacy_notice' || (doc === 'packet' && text.privacy_notice)) {
        page();
        privacyNotice(pdf, dealer, img, text.privacy_notice);
      }
      const values = fieldValues(dealer, deal, address);
      for (const c of customs) {
        page();
        customDocument(pdf, dealer, img, c, values);
      }
      return sendPdf(reply, await pdf.save(), `${doc === 'custom' ? name.toLowerCase() : doc}-${deal.deal.deal_number}.pdf`);
    });
  });

  // a loan payment's receipt
  app.get<{ Params: { id: string; paymentId: string } }>('/api/loans/:id/payments/:paymentId/receipt.pdf', (req, reply) => {
    if (!UUID.safeParse(req.params.id).success || !UUID.safeParse(req.params.paymentId).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      if (!staff.roles.some((r) => LOAN_VIEWERS.includes(r))) throw new HttpError(403, 'not_allowed');
      const k = kysely(db);
      const p = await k.selectFrom('bhph.loan_payment as p').innerJoin('bhph.loan_account as l', 'l.id', 'p.loan_account_id')
        .innerJoin('master.v_customer_list as c', 'c.id', 'l.borrower_id').innerJoin('master.vehicle as v', 'v.id', 'l.vehicle_id')
        .leftJoin('platform.app_user as u', 'u.id', 'p.received_by')
        .select(['p.receipt_number', 'p.received_at', 'p.effective_date', 'p.amount', 'p.method', 'p.processor_ref', 'p.reversed_at',
          'l.account_number', 'l.next_due_date', 'l.payment_amount', 'c.display_name', 'v.vin', 'v.model_year', 'v.make', 'v.model',
          sql<string | null>`u.first_name || ' ' || u.last_name`.as('received_by')])
        .where('p.id', '=', req.params.paymentId).where('p.loan_account_id', '=', req.params.id).executeTakeFirst();
      if (!p) throw new HttpError(404, 'not_found');
      const row = await k.selectFrom('bhph.loan_ledger').select(['principal_delta', 'interest_delta', 'fees_delta', 'principal_balance_after', 'interest_due_after', 'fees_due_after'])
        .where('loan_payment_id', '=', req.params.paymentId).where('txn_type', '=', 'payment').executeTakeFirstOrThrow();
      const { dealer, logo } = await loadDealer(k, staff);
      const pdf = await Pdf.create(`Receipt ${p.receipt_number}`);
      letterhead(pdf, dealer, await embedLogo(pdf, logo));
      title(pdf, 'PAYMENT RECEIPT');
      if (p.reversed_at) pdf.text('This payment was reversed.', { bold: true });
      pdf.fields([['Receipt #', p.receipt_number], ['Date', usDate(p.effective_date)], ['Account #', p.account_number], ['Customer', p.display_name],
        ['Vehicle', vehicleName(p)], ['VIN', p.vin], ['Paid by', METHOD_LABELS[p.method] ?? p.method], ['Reference', p.processor_ref], ['Received by', p.received_by]]);
      pdf.heading('Payment', 10);
      const neg = (v: string) => usd(money(v).neg().toFixed(2));
      pdf.amount('Late and other fees', neg(row.fees_delta), { indent: 10 });
      pdf.amount('Interest', neg(row.interest_delta), { indent: 10 });
      pdf.amount('Principal', neg(row.principal_delta), { indent: 10 });
      pdf.amount('Amount paid', usd(p.amount), { bold: true, line: true });
      pdf.heading('After this payment', 10);
      pdf.amount('Principal balance', usd(row.principal_balance_after));
      if (!money(row.fees_due_after).isZero()) pdf.amount('Fees still owed', usd(row.fees_due_after));
      if (p.next_due_date && p.next_due_date < p.effective_date) pdf.amount(`Behind: oldest unpaid payment was due ${usDate(p.next_due_date)}`, '');
      else if (p.next_due_date) pdf.amount(`Next payment due ${usDate(p.next_due_date)}`, usd(p.payment_amount));
      pdf.gap(10);
      pdf.text('Thank you. Keep this receipt.', { size: 9, italic: true });
      return sendPdf(reply, await pdf.save(), `receipt-${p.receipt_number}.pdf`);
    });
  });

  app.get<{ Params: { id: string } }>('/api/inventory/:id/buyers-guide.pdf', (req, reply) => {
    if (!UUID.safeParse(req.params.id).success) throw new HttpError(404, 'not_found');
    return inDealership(req, async (db, staff) => {
      requireDesk(staff);
      const k = kysely(db);
      const car = await k.selectFrom('sales.inventory_unit as iu').innerJoin('master.vehicle as v', 'v.id', 'iu.vehicle_id')
        .select(['iu.stock_number', 'iu.buyers_guide_type', 'iu.dealer_warranty_terms', 'v.vin', 'v.model_year', 'v.make', 'v.model'])
        .where('iu.id', '=', req.params.id).executeTakeFirst();
      if (!car) throw new HttpError(404, 'not_found');
      const dealer = await k.selectFrom('platform.dealership').selectAll().where('id', '=', staff.dealershipId).executeTakeFirstOrThrow();
      const pdf = await Pdf.create(`Buyers Guide ${car.stock_number}`);
      buyersGuide(pdf, dealer, car, car.buyers_guide_type, car.dealer_warranty_terms);
      // the list shows which cars still need a guide in the window
      await k.updateTable('sales.inventory_unit').set({ buyers_guide_printed_at: sql`now()` }).where('id', '=', req.params.id).execute();
      return sendPdf(reply, await pdf.save(), `buyers-guide-${car.stock_number}.pdf`);
    });
  });
}
