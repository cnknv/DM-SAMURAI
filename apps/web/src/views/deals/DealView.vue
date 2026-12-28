<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- The deal desk: price, fees, tax, down payment, lender terms, with a live recap computed by the same
     code the server uses (@dmsamurai/shared/deal). Finalizing marks the car sold and posts the sale. -->
<script setup lang="ts">
import { dealTotals, monthlyPayment } from '@dmsamurai/shared/deal';
import { paymentsFor, planLoan, type Frequency } from '@dmsamurai/shared/loan';
import { money } from '@dmsamurai/shared/money';
import { computed, reactive, ref, useTemplateRef, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import PdfPreview from '../../components/PdfPreview.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import { formatDate, formatInt, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, myRoles } from '../../session';
import { showPhone } from '../customers/customer';
import { photoUrl, vehicleName } from '../inventory/inventory';
import TitleCard from '../titles/TitleCard.vue';
import { DEAL_STATUS, DEAL_TYPES, dealTone, LENDER_TYPES, PAYMENT_METHODS } from './deal';

interface Fee { fee_code: string; description: string | null; amount: string; taxable: boolean; is_government: boolean }
interface Detail {
  deal: {
    id: string; deal_number: string; deal_type: string; status: string; selling_price: string; discount: string;
    sales_tax_rate: string | null; total_down: string; contract_date: string | null; odometer_out: number | null;
    front_gross: string | null; back_gross: string | null; finalized_at: string | null; funded_at: string | null; trade_tax_credit: boolean;
  };
  trade: { vin: string; model_year: number; make: string; model: string; trim: string | null; exterior_color: string | null;
    odometer: number | null; allowance: string; acv: string | null; payoff_amount: string; payoff_lender: string | null;
    payoff_good_through: string | null; resulting_inventory_unit_id: string | null; stock_number: string | null } | null;
  fees: Fee[];
  financing: { lender_id: string; lender_name: string | null; apr: string | null; term_months: number; payment: string;
    first_payment_date: string | null; lender_discount: string | null; approval_number: string | null } | null;
  unit: { id: string; stock_number: string; vin: string; model_year: number; make: string; model: string; trim: string | null;
    exterior_color: string | null; odometer_in: number | null; list_price: string | null; min_price: string | null;
    total_cost: string | null; main_photo_id: string | null; floorplan_amount: string | null; floorplan_lender: string | null };
  buyer: { id: string; display_name: string; customer_number: string; phone: string | null; email: string | null; city: string | null };
  salesperson: string | null; paymentMethod: string | null; showCost: boolean; canFinalize: boolean; canSign: boolean; missing: string[];
  feeCodes: Record<string, { label: string; government: boolean }>;
  documents: { id: string; title: string }[];
  bhph: { apr: string; number_of_payments: number; payment_frequency: string; first_due_date: string;
    late_fee_amount: string | null; late_fee_grace_days: number | null } | null;
  loan: { id: string; account_number: string; status: string } | null;
  stateRule: { state: string; max_apr: string | null; late_fee_max_amount: string | null; late_fee_max_pct: string | null; late_fee_grace_days: number | null } | null;
  loanPlan: { payment: string } | null;
}

const FREQUENCIES: Record<Frequency, string> = { weekly: 'Weekly', biweekly: 'Every two weeks', semimonthly: 'Twice a month', monthly: 'Monthly' };

const DESK = ['owner', 'manager', 'office', 'sales', 'f_and_i'];
const route = useRoute();
const router = useRouter();
const detail = ref<Detail | null>(null);
const loadError = ref('');
const docUrl = (doc: string) =>
  `/api/deals/${String(route.params.id)}/paperwork.pdf?doc=${doc}&dealership=${encodeURIComponent(dealershipId.value ?? '')}`;

// paperwork opens in a dialog
const pdf = useTemplateRef<InstanceType<typeof PdfPreview>>('pdf');
const openDoc = (doc: string, title: string) => pdf.value?.open(docUrl(doc), title);
const canEdit = computed(() => detail.value?.deal.status === 'quote' && myRoles.value.some((r) => DESK.includes(r)));

const f = reactive({
  dealType: 'cash', sellingPrice: '', discount: '', taxRatePercent: '', downPayment: '', paymentMethod: '',
  contractDate: '', odometerOut: '',
  fees: [] as { code: string; amount: string; taxable: boolean }[],
  lenderId: '', apr: '', termMonths: '', payment: '', firstPaymentDate: '', lenderDiscount: '', approvalNumber: '',
  loan: { apr: '', payments: '', frequency: 'weekly' as Frequency, firstDueDate: '', lateFee: '', graceDays: '' },
  hasTrade: false, tradeTaxCredit: true,
  trade: { vin: '', modelYear: '', make: '', model: '', trim: '', exteriorColor: '', odometer: '', allowance: '', acv: '',
    payoff: '', payoffLender: '', payoffGoodThrough: '' },
});
const savedJson = ref('');
const dirty = computed(() => JSON.stringify(f) !== savedJson.value);
const errors = ref<Record<string, string>>({});
const message = ref('');
const notice = ref('');
const busy = ref(false);
const tradeVinNote = ref('');

async function load() {
  loadError.value = '';
  try {
    const d = await api<Detail>(`/api/deals/${route.params.id}`, { dealershipId: dealershipId.value });
    detail.value = d;
    const fin = d.financing;
    Object.assign(f, {
      dealType: d.deal.deal_type, sellingPrice: d.deal.selling_price, discount: d.deal.discount === '0.00' ? '' : d.deal.discount,
      taxRatePercent: d.deal.sales_tax_rate ?? '0', downPayment: d.deal.total_down === '0.00' ? '' : d.deal.total_down,
      paymentMethod: d.paymentMethod ?? '', contractDate: d.deal.contract_date ?? '',
      odometerOut: d.deal.odometer_out == null ? '' : String(d.deal.odometer_out),
      fees: d.fees.map((x) => ({ code: x.fee_code, amount: x.amount, taxable: x.taxable })),
      lenderId: fin?.lender_id ?? '', apr: fin?.apr ?? '', termMonths: fin ? String(fin.term_months) : '',
      payment: fin && fin.payment !== '0.00' ? fin.payment : '', firstPaymentDate: fin?.first_payment_date ?? '',
      lenderDiscount: fin?.lender_discount ?? '', approvalNumber: fin?.approval_number ?? '',
      loan: {
        apr: d.bhph?.apr ?? '', payments: d.bhph ? String(d.bhph.number_of_payments) : '', frequency: (d.bhph?.payment_frequency ?? 'weekly') as Frequency,
        firstDueDate: d.bhph?.first_due_date ?? '', lateFee: d.bhph?.late_fee_amount ?? '',
        graceDays: d.bhph?.late_fee_grace_days == null ? '' : String(d.bhph.late_fee_grace_days),
      },
      hasTrade: !!d.trade, tradeTaxCredit: d.deal.trade_tax_credit,
      trade: {
        vin: d.trade?.vin ?? '', modelYear: d.trade ? String(d.trade.model_year) : '', make: d.trade?.make ?? '', model: d.trade?.model ?? '',
        trim: d.trade?.trim ?? '', exteriorColor: d.trade?.exterior_color ?? '',
        odometer: d.trade?.odometer == null ? '' : String(d.trade.odometer), allowance: d.trade?.allowance ?? '',
        acv: d.trade?.acv ?? '', payoff: d.trade && d.trade.payoff_amount !== '0.00' ? d.trade.payoff_amount : '',
        payoffLender: d.trade?.payoff_lender ?? '', payoffGoodThrough: d.trade?.payoff_good_through ?? '',
      },
    });
    tradeVinNote.value = '';
    savedJson.value = JSON.stringify(f);
    if (d.deal.deal_type === 'outside_finance' || canEdit.value) void loadLenders();
  } catch (err) {
    loadError.value = err instanceof ApiError && err.status === 404 ? 'Deal not found at this rooftop.' : "Couldn't load this deal.";
  }
}
watch(() => [route.params.id, dealershipId.value], load, { immediate: true });

// ---- live recap ----
const amt = (v: string) => (/^\d+(\.\d+)?$/.test(v.trim()) ? v.trim() : '0');
const totals = computed(() => {
  const codes = detail.value?.feeCodes ?? {};
  return dealTotals({
    sellingPrice: amt(f.sellingPrice), discount: amt(f.discount), taxRatePercent: amt(f.taxRatePercent), downPayment: amt(f.downPayment),
    fees: f.fees.map((x) => ({ amount: amt(x.amount), taxable: x.taxable, government: codes[x.code]?.government ?? false })),
    trade: f.hasTrade ? { allowance: amt(f.trade.allowance), payoff: amt(f.trade.payoff), taxCredit: f.tradeTaxCredit } : null,
  });
});
// allowance above ACV comes off the gross; until the trade is appraised, gross can't be known
const overAllowance = computed(() => (f.hasTrade && f.trade.acv ? money(amt(f.trade.allowance)).minus(money(amt(f.trade.acv))) : money('0')));
const gross = computed(() => {
  const cost = detail.value?.unit.total_cost;
  return cost == null ? null
    : money(totals.value.vehiclePrice).plus(money(totals.value.dealerFees)).minus(money(cost)).minus(overAllowance.value).toFixed(2);
});

// ---- trade-in VIN: fill year/make/model from the decoder when the VIN is complete ----
watch(() => f.trade.vin.trim().toUpperCase(), async (vin) => {
  if (!/^[A-HJ-NPR-Z0-9]{17}$/.test(vin) || !canEdit.value || vin === detail.value?.trade?.vin) return;
  tradeVinNote.value = 'Looking up this VIN…';
  try {
    const v = await api<{ modelYear: number | null; make: string; model: string; trim: string; warning: string | null }>(`/api/vin/${vin}`);
    if (vin !== f.trade.vin.trim().toUpperCase()) return;
    Object.assign(f.trade, { modelYear: v.modelYear ? String(v.modelYear) : f.trade.modelYear, make: v.make || f.trade.make,
      model: v.model || f.trade.model, trim: v.trim || f.trade.trim });
    tradeVinNote.value = v.warning ? `Filled in from the VIN, but check it: ${v.warning}` : 'Filled in from the VIN.';
  } catch {
    tradeVinNote.value = '';
  }
});
const underMin = computed(() => {
  const min = detail.value?.unit.min_price;
  return !!min && money(totals.value.vehiclePrice).lt(money(min));
});
const outside = computed(() => f.dealType === 'outside_finance');
const isBhph = computed(() => f.dealType === 'bhph');
const financed = computed(() => outside.value || isBhph.value);
// the loan as the contract will show it, live while the desk types (same math as the server: @dmsamurai/shared/loan)
const plan = computed(() => {
  const l = f.loan;
  const n = Number(l.payments);
  if (!isBhph.value || !f.contractDate || !l.firstDueDate || !Number.isInteger(n) || n < 1 || n > 520 || !money(totals.value.balanceDue).gt(0)) return null;
  try {
    return planLoan({ principal: totals.value.balanceDue, aprPercent: amt(l.apr), payments: n, frequency: l.frequency, contractDate: f.contractDate, firstDueDate: l.firstDueDate });
  } catch {
    return null;
  }
});
// "what payment do you want?": the count of payments that gets there. BHPH: it fills Number of payments while it is set.
const target = ref('');
const targetCount = computed(() => isBhph.value && target.value ? paymentsFor(totals.value.balanceDue, amt(f.loan.apr), amt(target.value), f.loan.frequency) : null);
watch(targetCount, (n) => { if (n && n <= 520) f.loan.payments = String(n); });
const termEstimate = computed(() => outside.value && f.payment && !money(amt(f.payment)).isZero() ? paymentsFor(totals.value.balanceDue, amt(f.apr), amt(f.payment), 'monthly') : null);
const estimate = computed(() => {
  const n = Number(f.termMonths);
  if (!outside.value || !Number.isInteger(n) || n < 1 || n > 120 || !money(totals.value.balanceDue).gt(0)) return '';
  return monthlyPayment(totals.value.balanceDue, amt(f.apr), n);
});

const feeOptions = computed(() => Object.fromEntries(Object.entries(detail.value?.feeCodes ?? {}).map(([k, v]) => [k, v.label])));
function addFee() {
  f.fees.push({ code: 'title_fee', amount: '', taxable: false });
}

// ---- lenders ----
const lenders = ref<Record<string, string>>({});
const newLender = reactive({ open: false, name: '', type: 'bank', busy: false });
async function loadLenders() {
  const list = await api<{ id: string; name: string }[]>('/api/lenders', { dealershipId: dealershipId.value });
  lenders.value = Object.fromEntries(list.map((l) => [l.id, l.name]));
}
async function addLender() {
  if (!newLender.name.trim()) return;
  newLender.busy = true;
  try {
    const { id } = await api<{ id: string }>('/api/lenders', { dealershipId: dealershipId.value, body: { name: newLender.name, lenderType: newLender.type } });
    await loadLenders();
    f.lenderId = id;
    Object.assign(newLender, { open: false, name: '', type: 'bank' });
  } finally {
    newLender.busy = false;
  }
}

// ---- save / finalize / cancel ----
function body() {
  return {
    dealType: f.dealType, sellingPrice: f.sellingPrice, discount: f.discount || '0', taxRatePercent: f.taxRatePercent || '0',
    fees: f.fees.filter((x) => x.amount !== '').map((x) => ({ code: x.code, amount: x.amount, taxable: x.taxable })),
    downPayment: f.downPayment || '0', paymentMethod: f.paymentMethod || null, contractDate: f.contractDate || null,
    odometerOut: f.odometerOut ? Number(f.odometerOut.replace(/[,\s]/g, '')) : null,
    bhph: isBhph.value && f.loan.apr && f.loan.payments && f.loan.firstDueDate ? {
      apr: f.loan.apr, payments: Number(f.loan.payments), frequency: f.loan.frequency, firstDueDate: f.loan.firstDueDate,
      lateFeeAmount: f.loan.lateFee || null, lateFeeGraceDays: f.loan.graceDays ? Number(f.loan.graceDays) : null,
    } : null,
    financing: outside.value ? {
      lenderId: f.lenderId || null, apr: f.apr || null, termMonths: f.termMonths ? Number(f.termMonths) : null,
      payment: f.payment || null, firstPaymentDate: f.firstPaymentDate || null, lenderDiscount: f.lenderDiscount || null,
      approvalNumber: f.approvalNumber || null,
    } : null,
    tradeTaxCredit: f.tradeTaxCredit,
    trade: f.hasTrade ? {
      vin: f.trade.vin, modelYear: Number(f.trade.modelYear), make: f.trade.make, model: f.trade.model, trim: f.trade.trim,
      exteriorColor: f.trade.exteriorColor, odometer: Number(f.trade.odometer.replace(/[,\s]/g, '')),
      allowance: f.trade.allowance || '0', acv: f.trade.acv || null, payoff: f.trade.payoff || '0',
      payoffLender: f.trade.payoffLender, payoffGoodThrough: f.trade.payoffGoodThrough || null,
    } : null,
  };
}
const ERRORS: Record<string, string> = {
  deal_not_editable: 'This deal is signed, finalized or cancelled, so it can no longer be changed here.',
  deal_incomplete: "Something's still missing: reload to see what.",
  trade_has_history: "The trade-in has been worked on since (costs, photos, a deal…), so it can't be taken out of stock. Undo that first.",
  trade_in_stock: 'The trade-in is already in stock under that VIN. Check the VIN.',
  not_allowed: "Your role can't do that.",
  loan_has_activity: 'The loan already has payments or fees on it, so the deal can no longer be unwound.',
};
// what a cash buyer pays: the total less the net trade (balance due is what's left after what's entered as paid)
const owed = computed(() => money(totals.value.balanceDue).plus(money(totals.value.downPayment)).toFixed(2));
async function save() {
  errors.value = {};
  message.value = '';
  notice.value = '';
  busy.value = true;
  try {
    await api(`/api/deals/${route.params.id}`, { dealershipId: dealershipId.value, body: body() });
    await load();
    notice.value = 'Saved.';
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') {
      // "trade.vin" → "tradeVin" so it can't clash with the deal's own fields
      errors.value = Object.fromEntries(err.issues.map((i: Issue) => [i.path.replace(/^financing\./, '').replace(/^bhph\./, 'loan.')
        .replace(/^trade\.(\w)/, (_m, c: string) => `trade${c.toUpperCase()}`), i.message]));
      message.value = 'Check the highlighted fields.';
    } else {
      message.value = (err instanceof ApiError && ERRORS[err.code]) || 'Saving failed. Try again.';
    }
  } finally {
    busy.value = false;
  }
}
/** A step on the deal (sign, reopen, finalize, funded, unwind): confirm, call, reload, say what happened. */
async function step(path: string, ask: string | null, done: string, body: object = {}) {
  if (ask && !confirm(ask)) return;
  message.value = '';
  notice.value = '';
  busy.value = true;
  try {
    await api(`/api/deals/${route.params.id}/${path}`, { dealershipId: dealershipId.value, body });
    await load();
    notice.value = done;
  } catch (err) {
    message.value = (err instanceof ApiError && ERRORS[err.code]) || "That didn't work. Reload and try again.";
    await load();
  } finally {
    busy.value = false;
  }
}
const sign = () => step('sign', 'Mark the contract signed? The desk locks; a manager can reopen it.', 'Signed. The buyer is now a customer.');
const reopen = () => step('reopen', 'Reopen the signed deal to change it? It goes back to a quote.', 'Reopened: you can change the deal again.');
const finalize = () => step('finalize', `Finalize deal ${detail.value!.deal.deal_number}? The car is marked sold and the sale is posted to the books.`,
  'Deal finalized. The car is sold.');
const funded = () => step('funded', 'Mark this deal funded? The lender paid the contract.', 'Funded: the payment is recorded in the bank.');
const unwindReason = ref('');
const unwind = () => step('unwind', `Unwind deal ${detail.value!.deal.deal_number}? Every entry it posted is reversed and the car goes back in stock.`,
  'Deal unwound. The car is back in stock.', { reason: unwindReason.value });
async function cancelDeal() {
  if (!confirm('Cancel this deal? The car goes back to available.')) return;
  message.value = '';
  busy.value = true;
  try {
    await api(`/api/deals/${route.params.id}/cancel`, { dealershipId: dealershipId.value, body: {} });
    await router.push({ name: 'deals' });
  } catch (err) {
    message.value = (err instanceof ApiError && ERRORS[err.code]) || "Couldn't cancel the deal.";
  } finally {
    busy.value = false;
  }
}
const now = new Date();
const today = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
</script>

<template>
  <AppShell>
    <div class="mb-4"><RouterLink :to="{ name: 'deals' }" class="small">← Deals</RouterLink></div>
    <DsAlert v-if="loadError">{{ loadError }}</DsAlert>

    <template v-else-if="detail">
      <div class="d-flex flex-wrap justify-content-between align-items-start gap-3 mb-6">
        <div>
          <div class="d-flex flex-wrap align-items-center gap-2 mb-1">
            <h1 class="h2 mb-0">Deal {{ detail.deal.deal_number }}</h1>
            <DsBadge v-bind="dealTone(detail.deal.status)">{{ DEAL_STATUS[detail.deal.status] }}</DsBadge>
            <DsBadge theme="secondary" variant="outline">{{ DEAL_TYPES[f.dealType] }}</DsBadge>
          </div>
          <div class="fg-3">
            <RouterLink :to="{ name: 'customer', params: { id: detail.buyer.id } }">{{ detail.buyer.display_name }}</RouterLink>
            <template v-if="detail.buyer.phone"> · {{ showPhone(detail.buyer.phone) }}</template>
            · <RouterLink :to="{ name: 'inventory-unit', params: { id: detail.unit.id } }">{{ vehicleName(detail.unit) }}</RouterLink>
            <span class="id"> #{{ detail.unit.stock_number }}</span>
            <template v-if="detail.salesperson"> · sold by {{ detail.salesperson }}</template>
          </div>
        </div>
        <img v-if="detail.unit.main_photo_id" class="deal-photo" :src="photoUrl(detail.unit.main_photo_id, 'thumb', dealershipId)" alt="" width="160" height="120" />
      </div>

      <div class="row g-4">
        <form class="col-12 lg:col-8 vstack gap-4" @submit.prevent="save">
          <fieldset :disabled="!canEdit" class="vstack gap-4">
            <DsCard title="Price">
              <div class="grid gap-4 md:grid-cols-4">
                <DsSelect v-model="f.dealType" label="Deal type" :options="{ cash: 'Cash', outside_finance: 'Outside finance', bhph: 'Buy here pay here' }" />
                <DsMoney v-model="f.sellingPrice" label="Selling price" :hint="detail.unit.list_price ? `List ${formatMoney(detail.unit.list_price, true)}` : undefined" :error="errors.sellingPrice" required />
                <DsMoney v-model="f.discount" label="Discount" :error="errors.discount" />
                <DsInput v-model="f.taxRatePercent" label="Sales tax %" inputmode="decimal" :maxlength="7" :error="errors.taxRatePercent" />
              </div>
              <DsAlert v-if="detail.showCost && underMin" theme="warning" class="mt-4 mb-0">
                Below the lowest price set for this car ({{ formatMoney(detail.unit.min_price, true) }}).
              </DsAlert>
            </DsCard>

            <DsCard title="Fees">
              <div class="vstack gap-3">
                <p v-if="!f.fees.length" class="fg-3 mb-0">No fees.</p>
                <div v-for="(fee, i) in f.fees" :key="i" class="grid gap-3 md:grid-cols-4 align-items-end">
                  <DsSelect v-model="fee.code" label="Fee" :options="feeOptions" />
                  <DsMoney v-model="fee.amount" label="Amount" :error="errors[`fees.${i}.amount`]" />
                  <DsCheckbox v-model="fee.taxable" label="Taxed" />
                  <div><DsButton v-if="canEdit" variant="text" theme="danger" size="sm" @click="f.fees.splice(i, 1)">Remove</DsButton></div>
                </div>
                <div v-if="canEdit"><DsButton variant="outline" theme="secondary" size="sm" @click="addFee">Add a fee</DsButton></div>
                <p class="small fg-3 mb-0">The doc fee is dealer income. Title, registration, tag and inspection fees are passed through to the state.</p>
              </div>
            </DsCard>

            <DsCard title="Trade-in">
              <div class="vstack gap-4">
                <DsCheckbox v-model="f.hasTrade" label="The buyer is trading in a car" />
                <template v-if="f.hasTrade">
                  <div class="grid gap-4 md:grid-cols-4">
                    <DsInput v-model="f.trade.vin" class="md:col-span-2" label="VIN" :maxlength="17" autocomplete="off"
                      :hint="tradeVinNote || undefined" :error="errors.tradeVin" />
                    <DsInput v-model="f.trade.modelYear" label="Year" inputmode="numeric" :maxlength="4" :error="errors.tradeModelYear" />
                    <DsInput v-model="f.trade.odometer" label="Miles" inputmode="numeric" :maxlength="9" :error="errors.tradeOdometer" />
                  </div>
                  <div class="grid gap-4 md:grid-cols-4">
                    <DsInput v-model="f.trade.make" label="Make" :maxlength="50" :error="errors.tradeMake" />
                    <DsInput v-model="f.trade.model" label="Model" :maxlength="50" :error="errors.tradeModel" />
                    <DsInput v-model="f.trade.trim" label="Trim" :maxlength="50" />
                    <DsInput v-model="f.trade.exteriorColor" label="Color" :maxlength="50" />
                  </div>
                  <div class="grid gap-4 md:grid-cols-4">
                    <DsMoney v-model="f.trade.allowance" label="Allowance" hint="Credited to the buyer" :error="errors.tradeAllowance" />
                    <DsMoney v-if="detail.showCost" v-model="f.trade.acv" label="ACV" hint="What it's really worth: its cost in stock" :error="errors.tradeAcv" />
                    <DsMoney v-model="f.trade.payoff" label="Payoff" hint="Still owed on it" :error="errors.tradePayoff" />
                    <DsInput v-if="f.trade.payoff" v-model="f.trade.payoffLender" label="Owed to" :maxlength="100" :error="errors.tradePayoffLender" />
                  </div>
                  <div class="grid gap-4 md:grid-cols-4 align-items-end">
                    <DsDate v-if="f.trade.payoff" v-model="f.trade.payoffGoodThrough" label="Payoff good through" />
                    <DsCheckbox v-model="f.tradeTaxCredit" class="md:col-span-3" label="Trade reduces the taxable amount"
                      hint="True in most states (Texas included). Untick where tax is on the full price." />
                  </div>
                  <p v-if="detail.showCost && f.trade.acv && !overAllowance.isZero()" class="small mb-0" :class="overAllowance.gt(0) ? 'fg-danger' : 'fg-3'">
                    {{ overAllowance.gt(0) ? `Over-allowance ${formatMoney(overAllowance.toFixed(2))}: comes off the gross.` : `Under-allowance ${formatMoney(overAllowance.neg().toFixed(2))}: adds to the gross.` }}
                  </p>
                  <p v-else-if="!f.trade.acv" class="small fg-3 mb-0">A manager sets the ACV before the deal is finalized.</p>
                  <p v-if="detail.trade?.stock_number" class="small mb-0">
                    In stock as <RouterLink :to="{ name: 'inventory-unit', params: { id: detail.trade.resulting_inventory_unit_id! } }">#{{ detail.trade.stock_number }}</RouterLink>.
                  </p>
                </template>
              </div>
            </DsCard>

            <DsCard title="Payment">
              <div class="vstack gap-4">
                <div class="grid gap-4 md:grid-cols-3">
                  <DsMoney v-model="f.downPayment" :label="financed ? 'Down payment' : 'Amount paid'" :hint="financed ? undefined : `Owed ${formatMoney(owed)}`" :error="errors.downPayment" />
                  <DsSelect v-model="f.paymentMethod" label="Paid by" :options="PAYMENT_METHODS" placeholder="Choose" :error="errors.paymentMethod" />
                  <div v-if="!financed && canEdit && totals.balanceDue !== '0.00'" class="align-self-end">
                    <DsButton variant="text" theme="secondary" size="sm" @click="f.downPayment = owed">Paid in full</DsButton>
                  </div>
                </div>
                <template v-if="outside">
                  <div class="grid gap-4 md:grid-cols-3">
                    <DsSelect v-model="f.lenderId" label="Lender" :options="lenders" placeholder="Choose" :error="errors.lenderId" />
                    <DsInput v-model="f.approvalNumber" label="Approval #" :maxlength="50" />
                    <div v-if="canEdit && !newLender.open" class="align-self-end">
                      <DsButton variant="text" theme="secondary" size="sm" @click="newLender.open = true">Add a lender</DsButton>
                    </div>
                  </div>
                  <div v-if="newLender.open" class="grid gap-3 md:grid-cols-3 align-items-end">
                    <DsInput v-model="newLender.name" label="Lender name" :maxlength="100" />
                    <DsSelect v-model="newLender.type" label="Type" :options="LENDER_TYPES" />
                    <div class="d-flex gap-2">
                      <DsButton size="sm" :loading="newLender.busy" @click="addLender">Add</DsButton>
                      <DsButton variant="text" theme="secondary" size="sm" @click="newLender.open = false">Cancel</DsButton>
                    </div>
                  </div>
                  <div class="grid gap-4 md:grid-cols-4">
                    <DsInput v-model="f.apr" label="APR %" inputmode="decimal" :maxlength="7" :error="errors.apr" />
                    <DsInput v-model="f.termMonths" label="Term (months)" inputmode="numeric" :maxlength="3" :error="errors.termMonths"
                      :hint="termEstimate && String(termEstimate) !== f.termMonths ? `About ${termEstimate} at this payment` : undefined" />
                    <DsMoney v-model="f.payment" label="Monthly payment" :hint="estimate ? `About ${formatMoney(estimate)} at this APR` : undefined" :error="errors.payment" />
                    <DsDate v-model="f.firstPaymentDate" label="First payment" />
                  </div>
                  <div class="grid gap-4 md:grid-cols-4">
                    <DsMoney v-model="f.lenderDiscount" label="Lender discount" hint="Fee the lender keeps from funding" :error="errors.lenderDiscount" />
                  </div>
                </template>
                <template v-if="isBhph">
                  <p class="small fg-3 mb-0">You are the lender. Finalizing the deal opens the loan with these terms.</p>
                  <div class="grid gap-4 md:grid-cols-4">
                    <DsInput v-model="f.loan.apr" label="APR %" inputmode="decimal" :maxlength="7" :error="errors['loan.apr']"
                      :hint="detail.stateRule?.max_apr ? `${detail.stateRule.state} maximum ${detail.stateRule.max_apr} %` : undefined" />
                    <DsSelect v-model="f.loan.frequency" label="Paid" :options="FREQUENCIES" />
                    <DsMoney v-model="target" label="Payment you want" :error="target && !targetCount ? 'Too low to pay it off at this APR' : targetCount && targetCount > 520 ? 'Too many payments' : undefined"
                      hint="Optional: fills Number of payments" />
                    <DsInput v-model="f.loan.payments" label="Number of payments" inputmode="numeric" :maxlength="3" :error="errors['loan.payments']" />
                  </div>
                  <div class="grid gap-4 md:grid-cols-4">
                    <DsDate v-model="f.loan.firstDueDate" label="First payment due" :error="errors['loan.firstDueDate']" />
                    <DsMoney v-model="f.loan.lateFee" label="Late fee" :error="errors['loan.lateFeeAmount']"
                      :hint="detail.stateRule?.late_fee_max_amount ? `${detail.stateRule.state} maximum ${formatMoney(detail.stateRule.late_fee_max_amount)}` : undefined" />
                    <DsInput v-model="f.loan.graceDays" label="Grace days" inputmode="numeric" :maxlength="2" :error="errors['loan.lateFeeGraceDays']"
                      :hint="detail.stateRule?.late_fee_grace_days != null ? `${detail.stateRule.state} minimum ${detail.stateRule.late_fee_grace_days}` : 'Days after the due date before the fee'" />
                  </div>
                  <DsAlert v-if="!detail.stateRule" theme="warning" class="mb-0">
                    No lending rules are on file for this rooftop's state, so the APR and late fee aren't checked against a limit. Check your state's rules.
                  </DsAlert>
                  <dl v-if="plan" class="loan-figures mb-0">
                    <div><dt>Payment</dt><dd>{{ formatMoney(plan.payment) }} <span class="fg-3 small">{{ FREQUENCIES[f.loan.frequency].toLowerCase() }}</span></dd></div>
                    <div v-if="plan.finalPayment !== plan.payment"><dt>Final payment</dt><dd>{{ formatMoney(plan.finalPayment) }} <span class="fg-3 small">{{ formatDate(plan.maturityDate) }}</span></dd></div>
                    <div><dt>Finance charge</dt><dd>{{ formatMoney(plan.financeCharge) }}</dd></div>
                    <div><dt>Total of payments</dt><dd>{{ formatMoney(plan.totalOfPayments) }}</dd></div>
                    <div><dt>Last payment</dt><dd>{{ formatDate(plan.maturityDate) }}</dd></div>
                  </dl>
                  <p v-else class="small fg-3 mb-0">Fill in the terms and the contract date to see the payment.</p>
                </template>
              </div>
            </DsCard>

            <DsCard title="Delivery">
              <div class="grid gap-4 md:grid-cols-3">
                <DsDate v-model="f.contractDate" label="Contract date" :max="today" :error="errors.contractDate" />
                <DsInput v-model="f.odometerOut" label="Odometer at sale" inputmode="numeric" :maxlength="9"
                  :hint="detail.unit.odometer_in != null ? `${formatInt(detail.unit.odometer_in)} when bought` : undefined" :error="errors.odometerOut" />
              </div>
            </DsCard>
          </fieldset>

          <DsAlert v-if="message">{{ message }}</DsAlert>
          <DsAlert v-if="notice" theme="success">{{ notice }}</DsAlert>
          <div v-if="canEdit" class="d-flex flex-wrap gap-2">
            <DsButton type="submit" :loading="busy" :disabled="!dirty">Save</DsButton>
            <DsButton variant="text" theme="danger" icon="cancel" :disabled="busy" @click="cancelDeal">Cancel deal</DsButton>
          </div>
        </form>

        <div class="col-12 lg:col-4 vstack gap-4">
          <DsCard title="Recap">
            <dl class="vstack gap-2 mb-0">
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Vehicle</dt><dd class="mb-0">{{ formatMoney(totals.vehiclePrice) }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Dealer fees</dt><dd class="mb-0">{{ formatMoney(totals.dealerFees) }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">State fees</dt><dd class="mb-0">{{ formatMoney(totals.governmentFees) }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Sales tax <span class="fg-3">on {{ formatMoney(totals.taxableAmount) }}</span></dt><dd class="mb-0">{{ formatMoney(totals.salesTax) }}</dd></div>
              <div class="d-flex justify-content-between gap-3 fw-semibold border-top pt-2"><dt>Total</dt><dd class="mb-0">{{ formatMoney(totals.totalPrice) }}</dd></div>
              <template v-if="f.hasTrade">
                <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">Trade allowance</dt><dd class="mb-0">− {{ formatMoney(totals.tradeAllowance) }}</dd></div>
                <div v-if="totals.tradePayoff !== '0.00'" class="d-flex justify-content-between gap-3"><dt class="fw-normal">Trade payoff</dt><dd class="mb-0">+ {{ formatMoney(totals.tradePayoff) }}</dd></div>
              </template>
              <div class="d-flex justify-content-between gap-3"><dt class="fw-normal">{{ financed ? 'Down payment' : 'Paid' }}</dt><dd class="mb-0">− {{ formatMoney(totals.downPayment) }}</dd></div>
              <div class="d-flex justify-content-between gap-3 fw-semibold">
                <dt>{{ financed ? 'Amount financed' : 'Still due' }}</dt>
                <dd class="mb-0" :class="{ 'fg-danger': totals.balanceDue.startsWith('-') }">{{ formatMoney(totals.balanceDue) }}</dd>
              </div>
              <template v-if="detail.showCost">
                <div class="d-flex justify-content-between gap-3 border-top pt-2"><dt class="fw-normal fg-3">Car's cost</dt><dd class="mb-0 fg-3">{{ formatMoney(detail.unit.total_cost) }}</dd></div>
                <div v-if="!overAllowance.isZero()" class="d-flex justify-content-between gap-3">
                  <dt class="fw-normal fg-3">{{ overAllowance.gt(0) ? 'Over-allowance' : 'Under-allowance' }}</dt>
                  <dd class="mb-0 fg-3">{{ overAllowance.gt(0) ? '−' : '+' }} {{ formatMoney(overAllowance.abs().toFixed(2)) }}</dd>
                </div>
                <div class="d-flex justify-content-between gap-3">
                  <dt class="fw-normal">{{ detail.deal.status === 'finalized' ? 'Front gross' : 'Gross' }}</dt>
                  <dd class="mb-0" :class="{ 'fg-danger': (detail.deal.front_gross ?? gross ?? '').startsWith('-') }">{{ formatMoney(detail.deal.front_gross ?? gross) }}</dd>
                </div>
                <div v-if="detail.deal.back_gross && detail.deal.back_gross !== '0.00'" class="d-flex justify-content-between gap-3">
                  <dt class="fw-normal">Back gross</dt><dd class="mb-0">{{ formatMoney(detail.deal.back_gross) }}</dd>
                </div>
              </template>
            </dl>
          </DsCard>

          <DsCard v-if="detail.deal.status === 'quote' || detail.deal.status === 'contracted'" :title="detail.deal.status === 'quote' ? 'Next steps' : 'Signed'">
            <div class="vstack gap-3">
              <template v-if="detail.missing.length">
                <p class="mb-0">Still needed:</p>
                <ul class="mb-0">
                  <li v-for="m in detail.missing" :key="m">{{ m }}</li>
                </ul>
              </template>
              <p v-else-if="detail.deal.status === 'quote'" class="mb-0">Ready. Mark it signed when the buyer signs; finalizing marks the car sold and posts the sale.</p>
              <p v-else class="mb-0">The buyer signed: the deal is locked. Finalize it when the car is delivered.</p>
              <p v-if="detail.showCost && detail.unit.floorplan_amount && detail.unit.floorplan_amount !== '0.00'" class="small fg-3 mb-0">
                Floored with {{ detail.unit.floorplan_lender }}: the {{ formatMoney(detail.unit.floorplan_amount) }} payoff is recorded from the bank.
              </p>
              <p v-if="dirty" class="small fg-3 mb-0">Save your changes first.</p>
              <div class="d-flex flex-wrap gap-2">
                <DsButton v-if="detail.deal.status === 'quote' && detail.canSign" variant="outline" :disabled="busy || dirty || detail.missing.length > 0" @click="sign">Mark signed</DsButton>
                <DsButton v-if="detail.canFinalize" icon="finalize" :disabled="busy || dirty || detail.missing.length > 0" :loading="busy" @click="finalize">Finalize deal</DsButton>
              </div>
              <p v-if="!detail.canFinalize" class="small fg-3 mb-0">A manager finalizes the deal.</p>
              <div v-if="detail.deal.status === 'contracted'" class="d-flex flex-wrap gap-2">
                <DsButton v-if="detail.canFinalize" variant="text" theme="secondary" size="sm" :disabled="busy" @click="reopen">Reopen to change</DsButton>
                <DsButton v-if="detail.canSign" variant="text" theme="danger" size="sm" icon="cancel" :disabled="busy" @click="cancelDeal">Cancel deal</DsButton>
              </div>
            </div>
          </DsCard>
          <DsCard v-else-if="detail.deal.status === 'finalized'" title="Sold">
            <div class="vstack gap-3">
              <p class="mb-0">Finalized {{ formatDate(detail.deal.contract_date) }}. The sale is in the books.</p>
              <p v-if="detail.loan" class="mb-0">
                Loan <RouterLink :to="{ name: 'loan', params: { id: detail.loan.id } }">{{ detail.loan.account_number }}</RouterLink> is open for this deal.
              </p>
              <template v-if="detail.deal.deal_type === 'outside_finance'">
                <p v-if="detail.deal.funded_at" class="mb-0">Funded by the lender {{ formatDate(detail.deal.funded_at.slice(0, 10)) }}.</p>
                <template v-else>
                  <p class="mb-0 fg-3">Waiting for the lender to fund the contract.</p>
                  <div v-if="detail.canFinalize"><DsButton variant="outline" :disabled="busy" @click="funded">Mark funded</DsButton></div>
                </template>
              </template>
              <form v-if="detail.canFinalize" class="vstack gap-2 border-top pt-3" @submit.prevent="unwind">
                <DsInput v-model="unwindReason" label="Unwind this deal" placeholder="Why (e.g. financing fell through)" :maxlength="500"
                  hint="Reverses every entry the deal posted and puts the car back in stock." />
                <div><DsButton type="submit" variant="outline" theme="danger" :disabled="busy || unwindReason.trim().length < 3">Unwind deal</DsButton></div>
              </form>
            </div>
          </DsCard>
          <DsCard v-else-if="detail.deal.status === 'unwound'" title="Unwound">
            <p class="mb-0">This deal was unwound: its entries are reversed and the car went back in stock.</p>
          </DsCard>
          <DsCard v-if="detail.canSign && !['cancelled', 'unwound'].includes(detail.deal.status)" title="Paperwork">
            <div class="vstack gap-2">
              <p class="small fg-3 mb-0">{{ dirty ? 'Save first: the documents print what is saved.' : 'Opens the PDF to print or download.' }}</p>
              <div class="d-flex flex-wrap gap-2">
                <DsButton icon="print" @click="openDoc('packet', 'Deal packet')">Deal packet</DsButton>
                <DsButton variant="outline" @click="openDoc('bill_of_sale', 'Bill of sale')">Bill of sale</DsButton>
                <template v-if="detail.deal.deal_type === 'bhph' && detail.loanPlan">
                  <DsButton variant="outline" @click="openDoc('installment_contract', 'Installment contract')">Installment contract</DsButton>
                  <DsButton variant="outline" @click="openDoc('payment_schedule', 'Payment schedule')">Payment schedule</DsButton>
                </template>
                <DsButton variant="outline" @click="openDoc('buyers_guide', 'Buyers Guide')">Buyers Guide</DsButton>
                <DsButton variant="outline" @click="openDoc('privacy_notice', 'Privacy notice')">Privacy notice</DsButton>
                <DsButton v-for="d in detail.documents" :key="d.id" variant="outline" @click="openDoc(d.id, d.title)">{{ d.title }}</DsButton>
              </div>
            </div>
          </DsCard>
          <!-- keyed on the status: signing or finalizing here makes the buyer's title and temp tag appear -->
          <TitleCard v-if="['contracted', 'funded', 'finalized'].includes(detail.deal.status)" :key="detail.deal.status" :unit-id="detail.unit.id" />
        </div>
      </div>
      <PdfPreview ref="pdf" />
    </template>
  </AppShell>
</template>

<style scoped>
.loan-figures {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(9rem, 1fr));
  gap: 0.75rem;
}
.loan-figures dt { font-weight: normal; font-size: 0.8125rem; color: var(--bs-fg-3); }
.loan-figures dd { margin: 0; font-weight: 600; }
.deal-photo {
  width: 160px;
  height: 120px;
  object-fit: cover;
  background: var(--bs-bg-2);
}
fieldset {
  border: 0;
  margin: 0;
  padding: 0;
  min-width: 0;
}
</style>
