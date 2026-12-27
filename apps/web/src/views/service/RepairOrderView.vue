<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- One repair order: its jobs (the 3 Cs, labor, parts, sublet), fees, the service contract claim and live totals, and the steps:
     approval → work done → invoice (or post to the car) → payment, and the claim's payment.
     Technicians write cause and correction only. -->
<script setup lang="ts">
import { money } from '@dmsamurai/shared/money';
import { roTotals, lineLabor, linePrice, type PayType } from '@dmsamurai/shared/ro';
import { computed, reactive, ref, useTemplateRef, watch } from 'vue';
import { useRoute } from 'vue-router';
import JobPhotos from './JobPhotos.vue';
import { api, ApiError, type Issue } from '../../api';
import NotifyCard, { type NotifyInfo } from '../../components/NotifyCard.vue';
import PdfPreview from '../../components/PdfPreview.vue';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsModal from '../../components/ds/DsModal.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatMoment, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { toneBadge } from '../inventory/inventory';
import { showPhone } from '../customers/customer';
import { APPROVAL, CLAIM_STATUS, JOB_STATUS, PAID_BY, PAY_TYPE, PAYMENT_METHOD, RO_STATUS, RO_TONE, type RoClaimForm, type RoDetail, type RoFeeForm, type RoJobForm,
  type ServiceOptions } from './service';

const route = useRoute();
const id = computed(() => String(route.params.id));
const detail = ref<RoDetail | null>(null);
const options = ref<ServiceOptions | null>(null);
const loadError = ref('');
const error = ref('');
const errors = ref<Record<string, string>>({});
const busy = ref('');
const pdf = useTemplateRef<InstanceType<typeof PdfPreview>>('pdf');

// the editable copy of the RO; saved as a whole
const form = reactive({ mileageIn: '', mileageOut: '', promisedAt: '', jobs: [] as RoJobForm[], fees: [] as RoFeeForm[], claim: null as RoClaimForm | null });
const snapshot = ref('');
const formJson = () => JSON.stringify(form);
const dirty = computed(() => !!detail.value && formJson() !== snapshot.value);

function show(d: RoDetail) {
  detail.value = d;
  Object.assign(form, {
    mileageIn: d.ro.mileageIn?.toString() ?? '', mileageOut: d.ro.mileageOut?.toString() ?? '', promisedAt: d.ro.promisedAt ?? '',
    jobs: structuredClone(d.jobs), fees: structuredClone(d.fees),
    claim: d.claim ? { providerId: d.claim.providerId, providerName: '', contractNumber: d.claim.contractNumber, authorizationNumber: d.claim.authorizationNumber,
      authorizedAmount: d.claim.authorizedAmount, deductible: d.claim.deductible } : null,
  });
  snapshot.value = formJson();
  errors.value = {};
}

// photos save on their own: take only the photos from the answer, so unsaved edits on the form stay
const photosOf = (j: RoJobForm, kind: 'cause' | 'correction') => detail.value?.jobs.find((x) => x.id === j.id)?.photos?.[kind] ?? [];
function photosChanged(d: RoDetail) {
  if (!detail.value) return;
  detail.value = { ...detail.value, jobs: detail.value.jobs.map((x) => ({ ...x, photos: d.jobs.find((y) => y.id === x.id)?.photos })) };
}

// texts and emails to the customer about this RO (NotifyCard): the estimate with its approval link, "your car is ready"
const notify = ref<NotifyInfo | null>(null);
const loadNotify = async () => {
  notify.value = await api<NotifyInfo>(`/api/service/ros/${id.value}/notify`, { dealershipId: dealershipId.value }).catch(() => null);
};
const RO_NOTICES = { ro_estimate_approval: 'Estimate to approve', vehicle_ready: 'Vehicle ready' };
const notReady = computed(() => {
  const r = detail.value;
  if (!r) return {};
  const waiting = r.jobs.some((j) => j.status === 'recommended' && j.payType === 'customer');
  return {
    ...(!(['estimate', 'open'].includes(r.ro.status) && waiting) && { ro_estimate_approval: 'Nothing is waiting for the customer to approve.' }),
    ...(!['completed', 'invoiced'].includes(r.ro.status) && { vehicle_ready: 'The work isn\'t done yet.' }),
    ...(dirty.value && { ro_estimate_approval: 'Save your changes first.' }),
  };
});

async function load() {
  if (!dealershipId.value) return;
  loadError.value = '';
  try {
    const [d, o] = await Promise.all([
      api<RoDetail>(`/api/service/ros/${id.value}`, { dealershipId: dealershipId.value }),
      api<ServiceOptions>('/api/service/options', { dealershipId: dealershipId.value }),
    ]);
    options.value = o;
    show(d);
    if (d.customer) void loadNotify();
    if (d.canWrite) void loadVendors();
  } catch (err) {
    loadError.value = err instanceof ApiError && err.status === 404 ? 'This repair order was not found.' : "Couldn't load the repair order. Try again.";
  }
}
watch(() => [id.value, dealershipId.value], load, { immediate: true });

const ro = computed(() => detail.value?.ro);
const internal = computed(() => ro.value?.roType === 'internal');
const canWrite = computed(() => !!detail.value?.canWrite);
const editable = computed(() => canWrite.value && ['estimate', 'open', 'completed'].includes(ro.value?.status ?? ''));
const storyOpen = computed(() => !canWrite.value && ['estimate', 'open', 'completed'].includes(ro.value?.status ?? ''));
const totals = computed(() => roTotals(form.jobs, form.fees, ro.value?.taxRate ?? '0', form.claim?.deductible || '0'));
const hasClaimJobs = computed(() => form.jobs.some((j) => j.payType === 'service_contract'));
// a job paid by a service contract needs the contract's details: start them when the first such job appears
watch(hasClaimJobs, (yes) => {
  if (yes && !form.claim) form.claim = { providerId: null, providerName: '', contractNumber: '', authorizationNumber: '', authorizedAmount: null, deductible: '0' };
});

// vendors: the shops sublet work goes to, and the service-contract companies
const NEW = '__new';
const vendors = ref<Record<string, string>>({});
async function loadVendors() {
  const list = await api<{ id: string; name: string }[]>('/api/vendors', { dealershipId: dealershipId.value }).catch(() => []);
  vendors.value = Object.fromEntries(list.map((v) => [v.id, v.name]));
}
const vendorOptions = (newLabel: string) => ({ ...vendors.value, [NEW]: newLabel });
const addSublet = (j: RoJobForm) => j.sublets.push({ vendorId: null, vendorName: '', description: '', invoiceNo: '', cost: '', price: '' });
const overApproved = computed(() => !internal.value && !!ro.value && ro.value.status !== 'estimate'
  && money(totals.value.total).gt(money(ro.value.authorizedAmount ?? '0')));
const techOptions = computed(() => ({ '': 'Not assigned', ...Object.fromEntries((options.value?.technicians ?? []).map((t) => [t.id, t.name])) }));
const payTypes = computed(() => Object.fromEntries(Object.entries(PAY_TYPE).filter(([k]) => (k === 'internal') === internal.value)) as Record<string, string>);
const noCharge = (j: RoJobForm) => !internal.value && j.payType !== 'customer' && j.payType !== 'service_contract';
const vehicleLine = computed(() => {
  const v = detail.value?.vehicle;
  return v ? [v.modelYear, v.make, v.model, v.trim].filter(Boolean).join(' ') : '';
});

function addJob() {
  form.jobs.push({
    payType: internal.value ? 'internal' : 'customer', status: internal.value ? 'approved' : 'recommended', complaint: '', cause: '', correction: '',
    hours: '', rate: (internal.value ? options.value?.rates.internal : options.value?.rates.customer) ?? '', technicianId: null, declinedReason: '', parts: [],
    sublets: [],
  });
}
const addPart = (j: RoJobForm) => j.parts.push({ partNumber: '', description: '', quantity: '1', unitCost: '', unitPrice: '', taxable: true });
// pick from the parts catalog: fills the line and links it, so a shelf part comes off the shelf at invoice
interface CatalogPart { id: string; part_number: string; brand: string | null; description: string; default_cost: string | null; default_price: string | null;
  avg_cost: string | null; is_stocked: boolean; on_hand: string; core_charge: string | null; taxable: boolean; warranty_months: number | null;
  stock_number: string | null; [key: string]: unknown }
const PICK_COLUMNS = [{ key: 'part_number', label: 'Part #' }, { key: 'description', label: 'Description' },
  { key: 'on_hand', label: 'On hand', align: 'end' as const }, { key: 'default_price', label: 'Price', align: 'end' as const }, { key: 'add', label: '' }];
const picker = reactive({ open: false, job: null as RoJobForm | null, q: '', rows: [] as CatalogPart[], loading: false });
const cost4 = (v: string) => money(v).toFixed(Math.max(2, money(v).decimalPlaces()));
const qtyText = (q: string) => String(Number(q));
let pickTimer: ReturnType<typeof setTimeout> | undefined;
async function findParts() {
  picker.loading = true;
  try {
    picker.rows = (await api<{ rows: CatalogPart[] }>(`/api/service/parts?${new URLSearchParams({ q: picker.q.trim() })}`, { dealershipId: dealershipId.value })).rows;
  } catch {
    picker.rows = [];
  } finally {
    picker.loading = false;
  }
}
watch(() => picker.q, () => {
  clearTimeout(pickTimer);
  pickTimer = setTimeout(findParts, 250);
});
function openPicker(j: RoJobForm) {
  Object.assign(picker, { open: true, job: j, q: '', rows: [] });
  void findParts();
}
function pick(c: CatalogPart) {
  const cost = c.avg_cost ?? c.default_cost;
  picker.job!.parts.push({
    partId: c.id, stocked: c.is_stocked, onHand: c.on_hand, partNumber: c.part_number, description: c.description, quantity: '1',
    unitCost: cost ? cost4(cost) : '', unitPrice: c.default_price ?? '', taxable: c.taxable, warrantyMonths: c.warranty_months,
  });
  // the core deposit is its own line: take it off if the customer brings the old part back
  if (c.core_charge && Number(c.core_charge) > 0) {
    picker.job!.parts.push({ partNumber: '', description: `Core charge: ${c.description}`, quantity: '1', unitCost: '0', unitPrice: c.core_charge, taxable: c.taxable });
  }
  picker.open = false;
}
const partNote = (p: RoJobForm['parts'][number]) => [
  p.partId ? (p.stocked ? `Shelf · ${qtyText(p.onHand ?? '0')} on hand` : 'Catalog') : '',
  p.warrantyMonths ? `${p.warrantyMonths} mo warranty` : '', p.taxable ? '' : 'no tax',
].filter(Boolean).join(' · ');
const addFee = () => form.fees.push({ code: 'shop_supplies', description: '', amount: '', taxable: true });

const body = () => ({
  mileageIn: form.mileageIn ? Number(form.mileageIn) : null, mileageOut: form.mileageOut ? Number(form.mileageOut) : null, promisedAt: form.promisedAt || null,
  jobs: form.jobs.map((j) => ({ ...j, hours: j.hours || '0', rate: j.rate || '0', technicianId: j.technicianId || null,
    parts: j.parts.map((p) => ({ ...p, unitCost: p.unitCost || '0' })),
    sublets: j.sublets.map((x) => ({ vendorId: x.vendorId || null, vendorName: x.vendorId ? '' : x.vendorName, description: x.description, invoiceNo: x.invoiceNo,
      cost: x.cost || '0', price: x.price || '0' })) })),
  fees: form.fees,
  claim: hasClaimJobs.value && form.claim
    ? { ...form.claim, providerName: form.claim.providerId ? '' : form.claim.providerName, authorizedAmount: form.claim.authorizedAmount || null, deductible: form.claim.deductible || '0' }
    : null,
});

const MESSAGES: Record<string, string> = {
  ro_locked: 'This repair order is invoiced: it can no longer change.', wrong_status: 'This step was already taken. The page is up to date now.',
  nothing_approved: 'Approve at least one job first.', over_approved: 'The total is more than the customer approved. Record their approval again first.',
  incomplete: 'Every job needs a decision, and each approved job needs its cause and correction.', not_allowed: "Your role can't do that.",
  over_claim_authorized: 'The claim is more than the contract company authorized. Get a new authorization, or move work to customer pay.',
};
function fail(err: unknown) {
  if (err instanceof ApiError && err.issues?.length) errors.value = Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]));
  error.value = err instanceof ApiError && err.code === 'invalid_input' ? 'Check the highlighted fields.'
    : (err instanceof ApiError && MESSAGES[err.code]) || "That didn't work. Try again.";
  if (err instanceof ApiError && err.code === 'wrong_status') void load();
}

async function save() {
  busy.value = 'save';
  error.value = '';
  errors.value = {};
  try {
    const newVendor = form.jobs.some((j) => j.sublets.some((x) => !x.vendorId)) || (!!form.claim && !form.claim.providerId);
    show(await api<RoDetail>(`/api/service/ros/${id.value}`, { dealershipId: dealershipId.value, body: body() }));
    if (newVendor) void loadVendors();
    return true;
  } catch (err) {
    fail(err);
    return false;
  } finally {
    busy.value = '';
  }
}

/** a step on the RO; unsaved changes are saved first */
async function step(action: string, payload: object = {}) {
  if (dirty.value && !(await save())) return false;
  busy.value = action;
  error.value = '';
  try {
    show(await api<RoDetail>(`/api/service/ros/${id.value}/${action}`, { dealershipId: dealershipId.value, body: payload }));
    if (detail.value?.customer) void loadNotify(); // "work done" may have sent the vehicle-ready message
    return true;
  } catch (err) {
    fail(err);
    return false;
  } finally {
    busy.value = '';
  }
}

const approval = reactive({ open: false, method: 'in_person' });
async function approve() {
  if (await step('approve', internal.value ? {} : { method: approval.method })) approval.open = false;
}
const voidOpen = ref(false);
async function voidRo() {
  if (await step('void')) voidOpen.value = false;
}

const payment = reactive({ open: false, method: 'cash', amount: '', reference: '' });
function openPayment() {
  Object.assign(payment, { open: true, method: 'cash', amount: detail.value?.balance ?? '', reference: '' });
  errors.value = {};
}
async function takePayment() {
  if (await step('payments', { method: payment.method, amount: payment.amount, reference: payment.reference })) payment.open = false;
}

// the contract company paid the claim
const claimPay = reactive({ open: false, amount: '', method: 'check', reference: '', note: '' });
const CLAIM_METHODS = { check: 'Check', ach: 'Bank transfer (ACH)', credit_card: 'Card' };
const claimShort = computed(() => !!claimPay.amount && money(claimPay.amount).lt(money(detail.value?.totals.claimNet ?? '0')));
function openClaimPay() {
  Object.assign(claimPay, { open: true, amount: detail.value?.totals.claimNet ?? '', method: 'check', reference: '', note: '' });
  errors.value = {};
}
async function payClaim() {
  if (await step('claim-payment', { amount: claimPay.amount, method: claimPay.method, reference: claimPay.reference, note: claimShort.value ? claimPay.note : '' })) claimPay.open = false;
}

// technicians: cause and correction, one job at a time
async function saveStory(j: RoJobForm) {
  busy.value = `story-${j.id}`;
  error.value = '';
  try {
    show(await api<RoDetail>(`/api/service/ros/${id.value}/jobs/${j.id}/story`, { dealershipId: dealershipId.value, body: { cause: j.cause, correction: j.correction } }));
  } catch (err) {
    fail(err);
  } finally {
    busy.value = '';
  }
}

const printTitle = computed(() => (['invoiced', 'closed'].includes(ro.value?.status ?? '') && !internal.value ? 'Invoice' : 'Repair order'));
const openPdf = () => pdf.value?.open(`/api/service/ros/${id.value}/pdf?dealership=${encodeURIComponent(dealershipId.value!)}`, `${printTitle.value} ${ro.value?.roNumber}`);
const jobErr = (i: number, field: string) => errors.value[`jobs.${i}.${field}`];
</script>

<template>
  <AppShell>
    <div class="mb-4"><RouterLink :to="{ name: 'service' }" class="small">← Service</RouterLink></div>
    <DsAlert v-if="loadError">{{ loadError }}</DsAlert>
    <template v-else-if="detail && ro">
      <div class="d-flex flex-wrap justify-content-between align-items-start gap-3 mb-6">
        <div>
          <h1 class="h2 mb-1">
            RO <span class="id">{{ ro.roNumber }}</span>
            <DsBadge v-bind="toneBadge(RO_TONE[ro.status] ?? 'neutral')" class="ms-2 align-middle">{{ RO_STATUS[ro.status] }}</DsBadge>
          </h1>
          <div class="fg-3">
            {{ vehicleLine }} · <span class="id">{{ detail.vehicle.vin }}</span>
            <template v-if="internal">
              · lot car <RouterLink class="id" :to="{ name: 'inventory-unit', params: { id: detail.vehicle.inventoryUnitId! } }">#{{ detail.vehicle.stockNumber }}</RouterLink>
            </template>
          </div>
          <div v-if="detail.customer">
            <RouterLink :to="{ name: 'customer', params: { id: detail.customer.id } }">{{ detail.customer.name }}</RouterLink>
            <span class="fg-3"> · {{ [showPhone(detail.customer.phone), detail.customer.email].filter(Boolean).join(' · ') }}</span>
          </div>
        </div>
        <div class="d-flex flex-wrap gap-2">
          <DsButton variant="outline" icon="print" @click="openPdf">Print {{ printTitle.toLowerCase() }}</DsButton>
          <template v-if="canWrite">
            <DsButton v-if="['estimate', 'open'].includes(ro.status) && !internal && (ro.status === 'estimate' || overApproved)" :loading="busy === 'approve'" @click="approval.open = true">
              Record approval
            </DsButton>
            <DsButton v-if="ro.status === 'estimate' && internal" :loading="busy === 'approve'" @click="approve">Start work</DsButton>
            <DsButton v-if="ro.status === 'open'" icon="finalize" :loading="busy === 'complete'" @click="step('complete')">Work done</DsButton>
            <DsButton v-if="ro.status === 'completed'" variant="outline" :loading="busy === 'reopen'" @click="step('reopen')">Reopen</DsButton>
            <DsButton v-if="ro.status === 'completed'" icon="finalize" :loading="busy === 'invoice'" @click="step('invoice')">{{ internal ? 'Post to the car' : 'Invoice' }}</DsButton>
            <DsButton v-if="ro.status === 'invoiced'" icon="loans" @click="openPayment">Take payment</DsButton>
            <DsButton v-if="detail.claim?.status === 'submitted'" variant="outline" @click="openClaimPay">Claim paid</DsButton>
            <DsButton v-if="editable" variant="text" theme="danger" @click="voidOpen = true">Void</DsButton>
          </template>
        </div>
      </div>

      <DsAlert v-if="error" class="mb-4">{{ error }}</DsAlert>
      <DsAlert v-if="overApproved && canWrite && editable" theme="warning" class="mb-4">
        The total ({{ formatMoney(totals.total) }}) is more than the {{ formatMoney(ro.authorizedAmount) }} the customer approved. Get their OK, then record their approval again.
      </DsAlert>

      <div class="row g-4">
        <div class="col-12 lg:col-8 vstack gap-4">
          <DsCard v-for="(j, i) in form.jobs" :key="j.id ?? i" :title="`Job ${String.fromCharCode(65 + i)}`">
            <template v-if="editable">
              <div class="row g-3">
                <div class="col-12"><DsInput v-model="j.complaint" label="Complaint" :rows="2" :maxlength="1000" :error="jobErr(i, 'complaint')" required /></div>
                <div class="col-12 lg:col-4"><DsSelect v-model="j.status" label="Status" :options="JOB_STATUS" :error="jobErr(i, 'status')" /></div>
                <div class="col-12 lg:col-4">
                  <DsSelect v-if="!internal" v-model="j.payType" label="Who pays" :options="payTypes" :error="jobErr(i, 'payType')" />
                  <div v-else class="pt-2"><span class="small fg-3">Who pays</span><div>Internal (the car's cost)</div></div>
                </div>
                <div class="col-12 lg:col-4">
                  <DsSelect :model-value="j.technicianId ?? ''" label="Technician" :options="techOptions" :error="jobErr(i, 'technicianId')"
                    @update:model-value="j.technicianId = $event || null" />
                </div>
                <div v-if="j.status === 'declined'" class="col-12"><DsInput v-model="j.declinedReason" label="Why declined" :maxlength="200" /></div>
                <div class="col-12 lg:col-6">
                  <DsInput v-model="j.cause" label="Cause (what was found)" :rows="2" :maxlength="2000" :error="jobErr(i, 'cause')" />
                  <JobPhotos :ro-id="ro.id" :job-id="j.id" kind="cause" :ids="photosOf(j, 'cause')" :can-edit="true" @changed="photosChanged" />
                </div>
                <div class="col-12 lg:col-6">
                  <DsInput v-model="j.correction" label="Correction (what was done)" :rows="2" :maxlength="2000" :error="jobErr(i, 'correction')" />
                  <JobPhotos :ro-id="ro.id" :job-id="j.id" kind="correction" :ids="photosOf(j, 'correction')" :can-edit="true" @changed="photosChanged" />
                </div>
                <div class="col-6 lg:col-3"><DsInput v-model="j.hours" label="Labor hours" inputmode="decimal" :maxlength="6" :error="jobErr(i, 'hours')" /></div>
                <div class="col-6 lg:col-3"><DsMoney v-model="j.rate" label="Rate per hour" :error="jobErr(i, 'rate')" /></div>
                <div class="col-12 lg:col-6 d-flex align-items-end pb-2">
                  <span class="fg-3">Labor {{ formatMoney(lineLabor(j)) }}<template v-if="noCharge(j)"> · no charge</template><template v-if="j.payType === 'service_contract'"> · billed to the contract</template></span>
                </div>
              </div>

              <h3 class="h6 mt-4 mb-2">Parts</h3>
              <div v-for="(p, pi) in j.parts" :key="pi" class="row g-2 align-items-start mb-2">
                <div class="col-12 lg:col-2">
                  <DsInput v-model="p.partNumber" label="Part #" hide-label placeholder="Part #" :maxlength="50" :readonly="!!p.partId" :error="jobErr(i, `parts.${pi}.partNumber`)" />
                  <div v-if="p.partId || !p.taxable" class="small fg-3">{{ partNote(p) }}</div>
                </div>
                <div class="col-12 lg:col-4"><DsInput v-model="p.description" label="Description" hide-label placeholder="Description" :maxlength="200" :error="jobErr(i, `parts.${pi}.description`)" /></div>
                <div class="col-4 lg:col-1"><DsInput v-model="p.quantity" label="Quantity" hide-label placeholder="Qty" inputmode="decimal" :maxlength="7" :error="jobErr(i, `parts.${pi}.quantity`)" /></div>
                <div class="col-4 lg:col-2"><DsMoney v-model="p.unitCost" label="Cost each" hide-label :error="jobErr(i, `parts.${pi}.unitCost`)" /></div>
                <div class="col-4 lg:col-2"><DsMoney v-model="p.unitPrice" label="Price each" hide-label :error="jobErr(i, `parts.${pi}.unitPrice`)" /></div>
                <div class="col-12 lg:col-1 d-flex justify-content-end">
                  <DsButton variant="text" theme="danger" size="sm" icon="delete" :aria-label="`Remove part ${pi + 1}`" @click="j.parts.splice(pi, 1)" />
                </div>
              </div>
              <div v-if="j.parts.length" class="small fg-3 mb-2">Part #, description, quantity, cost each, price each</div>
              <template v-if="j.sublets.length">
                <h3 class="h6 mt-4 mb-2">Sublet (sent to another shop)</h3>
                <div v-for="(x, xi) in j.sublets" :key="xi" class="row g-2 align-items-start mb-2">
                  <div class="col-12 lg:col-3">
                    <DsSelect :model-value="x.vendorId ?? NEW" label="Shop" hide-label :options="vendorOptions('New shop…')"
                      @update:model-value="x.vendorId = $event === NEW ? null : $event" />
                    <DsInput v-if="!x.vendorId" v-model="x.vendorName" class="mt-2" label="Shop name" hide-label placeholder="Shop name" :maxlength="100"
                      :error="jobErr(i, `sublets.${xi}.vendorName`)" />
                  </div>
                  <div class="col-12 lg:col-3"><DsInput v-model="x.description" label="Work done" hide-label placeholder="Work done" :maxlength="200" :error="jobErr(i, `sublets.${xi}.description`)" /></div>
                  <div class="col-4 lg:col-2"><DsInput v-model="x.invoiceNo" label="Their invoice #" hide-label placeholder="Their invoice #" :maxlength="50" /></div>
                  <div class="col-4 lg:col-2"><DsMoney v-model="x.cost" label="They charge us" hide-label :error="jobErr(i, `sublets.${xi}.cost`)" /></div>
                  <div class="col-4 lg:col-1"><DsMoney v-model="x.price" label="We charge" hide-label :error="jobErr(i, `sublets.${xi}.price`)" /></div>
                  <div class="col-12 lg:col-1 d-flex justify-content-end">
                    <DsButton variant="text" theme="danger" size="sm" icon="delete" :aria-label="`Remove sublet ${xi + 1}`" @click="j.sublets.splice(xi, 1)" />
                  </div>
                </div>
                <div class="small fg-3 mb-2">Shop, work done, their invoice #, what they charge us, what we charge{{ internal ? ' (a lot car gets their cost)' : '' }}</div>
              </template>
              <div class="d-flex flex-wrap justify-content-between gap-2 mt-2">
                <div class="d-flex flex-wrap gap-2">
                  <DsButton variant="outline" size="sm" icon="parts" @click="openPicker(j)">From parts</DsButton>
                  <DsButton variant="outline" size="sm" icon="add" @click="addPart(j)">Add part</DsButton>
                  <DsButton variant="outline" size="sm" icon="add" @click="addSublet(j)">Add sublet</DsButton>
                </div>
                <DsButton v-if="form.jobs.length > 1" variant="text" theme="danger" size="sm" @click="form.jobs.splice(i, 1)">Remove job</DsButton>
              </div>
            </template>

            <template v-else>
              <div class="d-flex flex-wrap gap-2 mb-2">
                <DsBadge v-bind="toneBadge(j.status === 'declined' ? 'neutral' : j.status === 'recommended' ? 'info' : 'success')">{{ JOB_STATUS[j.status] }}</DsBadge>
                <DsBadge v-if="j.payType !== 'customer'" v-bind="toneBadge('neutral')">{{ PAY_TYPE[j.payType as PayType] }}</DsBadge>
                <span v-if="j.technician" class="small fg-3">{{ j.technician }}</span>
              </div>
              <p class="mb-2"><strong>Complaint:</strong> {{ j.complaint }}</p>
              <template v-if="storyOpen && j.status !== 'declined'">
                <div class="row g-3">
                  <div class="col-12 lg:col-6">
                    <DsInput v-model="j.cause" label="Cause (what was found)" :rows="3" :maxlength="2000" />
                    <JobPhotos :ro-id="ro.id" :job-id="j.id" kind="cause" :ids="photosOf(j, 'cause')" :can-edit="true" @changed="photosChanged" />
                  </div>
                  <div class="col-12 lg:col-6">
                    <DsInput v-model="j.correction" label="Correction (what was done)" :rows="3" :maxlength="2000" />
                    <JobPhotos :ro-id="ro.id" :job-id="j.id" kind="correction" :ids="photosOf(j, 'correction')" :can-edit="true" @changed="photosChanged" />
                  </div>
                </div>
                <DsButton class="mt-2" size="sm" :loading="busy === `story-${j.id}`" @click="saveStory(j)">Save notes</DsButton>
              </template>
              <template v-else>
                <p v-if="j.cause" class="mb-2"><strong>Cause:</strong> {{ j.cause }}</p>
                <JobPhotos :ro-id="ro.id" :job-id="j.id" kind="cause" :ids="photosOf(j, 'cause')" :can-edit="false" @changed="photosChanged" />
                <p v-if="j.correction" class="mb-2"><strong>Correction:</strong> {{ j.correction }}</p>
                <JobPhotos :ro-id="ro.id" :job-id="j.id" kind="correction" :ids="photosOf(j, 'correction')" :can-edit="false" @changed="photosChanged" />
              </template>
              <p v-if="j.declinedReason" class="small fg-3 mb-2">Declined: {{ j.declinedReason }}</p>
              <ul class="list-unstyled small mb-0">
                <li v-if="Number(j.hours)">{{ j.hours }} h labor<template v-if="canWrite"> · {{ formatMoney(lineLabor(j)) }}</template></li>
                <li v-for="(p, pi) in j.parts" :key="pi">{{ p.quantity }} × {{ [p.partNumber, p.description].filter(Boolean).join(' ') }}<template v-if="canWrite"> · {{ formatMoney(linePrice(p)) }}</template></li>
                <li v-for="(x, xi) in j.sublets" :key="`s${xi}`">Sublet: {{ x.description }} ({{ x.vendorName }})<template v-if="canWrite"> · {{ formatMoney(internal ? x.cost : x.price) }}</template></li>
              </ul>
            </template>
          </DsCard>
          <div v-if="editable"><DsButton variant="outline" icon="add" @click="addJob">Add job</DsButton></div>

          <DsCard v-if="!internal && form.claim && (hasClaimJobs || detail.claim)" title="Service contract">
            <div v-if="editable" class="row g-3">
              <div class="col-12 lg:col-6">
                <DsSelect :model-value="form.claim.providerId ?? NEW" label="Contract company" :options="vendorOptions('New company…')"
                  @update:model-value="form.claim.providerId = $event === NEW ? null : $event" />
                <DsInput v-if="!form.claim.providerId" v-model="form.claim.providerName" class="mt-2" label="Company name" hide-label placeholder="Company name"
                  :maxlength="100" :error="errors['claim.providerName']" />
              </div>
              <div class="col-12 lg:col-6"><DsInput v-model="form.claim.contractNumber" label="Contract #" :maxlength="50" :error="errors['claim.contractNumber']" required /></div>
              <div class="col-12 lg:col-4"><DsInput v-model="form.claim.authorizationNumber" label="Authorization #" :maxlength="50" /></div>
              <div class="col-6 lg:col-4">
                <DsMoney :model-value="form.claim.authorizedAmount ?? ''" label="Amount authorized" :error="errors['claim.authorizedAmount']"
                  @update:model-value="form.claim.authorizedAmount = $event || null" />
              </div>
              <div class="col-6 lg:col-4"><DsMoney v-model="form.claim.deductible" label="Deductible (customer pays)" :error="errors['claim.deductible']" /></div>
              <p class="col-12 small fg-3 mb-0">Jobs set to "Service contract" are billed to the company at their price. Call in the claim and write down the authorization before the work.</p>
            </div>
            <template v-else-if="detail.claim">
              <p class="mb-1">{{ detail.claim.providerName }} · contract <span class="id">{{ detail.claim.contractNumber }}</span>
                <template v-if="detail.claim.authorizationNumber"> · authorization <span class="id">{{ detail.claim.authorizationNumber }}</span></template></p>
              <p class="mb-1">
                <DsBadge v-bind="toneBadge(detail.claim.status === 'submitted' ? 'warning' : detail.claim.status === 'short_paid' ? 'danger' : 'neutral')">{{ CLAIM_STATUS[detail.claim.status] ?? detail.claim.status }}</DsBadge>
                <span class="ms-2">Billed {{ formatMoney(detail.totals.claimNet) }}</span>
                <template v-if="detail.claim.paidAmount"> · paid {{ formatMoney(detail.claim.paidAmount) }} on {{ detail.claim.paidAt }}</template>
              </p>
              <p v-if="detail.claim.note" class="small fg-3 mb-0">{{ detail.claim.note }}</p>
            </template>
          </DsCard>

          <DsCard v-if="!internal && (editable || form.fees.length)" title="Shop fees">
            <template v-if="editable">
              <div v-for="(f, fi) in form.fees" :key="fi" class="row g-2 align-items-start mb-2">
                <div class="col-12 lg:col-3"><DsSelect v-model="f.code" label="Fee" hide-label :options="options?.feeCodes ?? {}" /></div>
                <div class="col-12 lg:col-4"><DsInput v-model="f.description" label="Description" hide-label placeholder="Description (optional)" :maxlength="100" /></div>
                <div class="col-6 lg:col-2"><DsMoney v-model="f.amount" label="Amount" hide-label :error="errors[`fees.${fi}.amount`]" /></div>
                <div class="col-6 lg:col-2 pt-2"><DsCheckbox v-model="f.taxable" label="Taxed" /></div>
                <div class="col-12 lg:col-1 d-flex justify-content-end">
                  <DsButton variant="text" theme="danger" size="sm" icon="delete" :aria-label="`Remove fee ${fi + 1}`" @click="form.fees.splice(fi, 1)" />
                </div>
              </div>
              <DsButton variant="outline" size="sm" icon="add" @click="addFee">Add fee</DsButton>
            </template>
            <ul v-else class="list-unstyled mb-0">
              <li v-for="(f, fi) in form.fees" :key="fi" class="d-flex justify-content-between"><span>{{ f.description }}</span><span>{{ formatMoney(f.amount) }}</span></li>
            </ul>
          </DsCard>

          <DsCard title="Visit">
            <div class="row g-3">
              <div class="col-6 lg:col-3"><DsInput v-model="form.mileageIn" label="Mileage in" inputmode="numeric" :maxlength="7" :readonly="!editable" :error="errors.mileageIn" /></div>
              <div class="col-6 lg:col-3"><DsInput v-model="form.mileageOut" label="Mileage out" inputmode="numeric" :maxlength="7" :readonly="!editable" :error="errors.mileageOut" /></div>
              <div v-if="!internal" class="col-12 lg:col-6"><DsInput v-model="form.promisedAt" type="datetime-local" label="Promised for" :readonly="!editable" :error="errors.promisedAt" /></div>
            </div>
            <p class="small fg-3 mt-3 mb-0">
              Opened {{ formatMoment(ro.openedAt) }}<template v-if="ro.advisor"> by {{ ro.advisor }}</template>
              <template v-if="ro.completedAt"> · work done {{ formatMoment(ro.completedAt) }}</template>
              <template v-if="ro.invoicedAt"> · {{ internal ? 'posted' : 'invoiced' }} {{ formatMoment(ro.invoicedAt) }}</template>
            </p>
          </DsCard>

          <div v-if="editable" class="d-flex gap-2 align-items-center">
            <DsButton :loading="busy === 'save'" :disabled="!dirty" @click="save">Save changes</DsButton>
            <span v-if="dirty" class="small fg-3">Unsaved changes. The steps above save them first.</span>
          </div>

          <NotifyCard v-if="notify && detail.customer && !internal && canWrite" :info="notify" :send-url="`/api/service/ros/${id}/notify`"
            :messages-url="`/api/service/ros/${id}/notify`" :notices="RO_NOTICES" :customer-id="detail.customer.id" :unavailable="notReady"
            :errors="{ nothing_to_approve: 'Nothing is waiting for the customer to approve.', not_done: 'The work isn\'t done yet.' }" @sent="loadNotify" />
        </div>

        <div class="col-12 lg:col-4 vstack gap-4">
          <DsCard v-if="canWrite" :title="internal ? 'Cost to the car' : 'Totals'">
            <dl v-if="internal" class="mb-0">
              <div class="d-flex justify-content-between"><dt class="fw-normal">Labor (internal rate)</dt><dd class="mb-1">{{ formatMoney(totals.shopLabor) }}</dd></div>
              <div class="d-flex justify-content-between"><dt class="fw-normal">Parts (cost)</dt><dd class="mb-1">{{ formatMoney(totals.shopParts) }}</dd></div>
              <div v-if="Number(totals.shopSublet)" class="d-flex justify-content-between"><dt class="fw-normal">Sublet (cost)</dt><dd class="mb-1">{{ formatMoney(totals.shopSublet) }}</dd></div>
              <div class="d-flex justify-content-between fw-semibold"><dt>Added to the car's cost</dt><dd class="mb-0">{{ formatMoney(totals.shopTotal) }}</dd></div>
            </dl>
            <dl v-else class="mb-0">
              <div class="d-flex justify-content-between"><dt class="fw-normal">Labor</dt><dd class="mb-1">{{ formatMoney(totals.labor) }}</dd></div>
              <div class="d-flex justify-content-between"><dt class="fw-normal">Parts</dt><dd class="mb-1">{{ formatMoney(totals.parts) }}</dd></div>
              <div v-if="Number(totals.sublet)" class="d-flex justify-content-between"><dt class="fw-normal">Sublet</dt><dd class="mb-1">{{ formatMoney(totals.sublet) }}</dd></div>
              <div v-if="Number(totals.fees)" class="d-flex justify-content-between"><dt class="fw-normal">Shop fees</dt><dd class="mb-1">{{ formatMoney(totals.fees) }}</dd></div>
              <div class="d-flex justify-content-between"><dt class="fw-normal">Sales tax ({{ Number(ro.taxRate) }} %)</dt><dd class="mb-1">{{ formatMoney(totals.tax) }}</dd></div>
              <div v-if="Number(totals.claimTotal)" class="d-flex justify-content-between"><dt class="fw-normal">Deductible</dt><dd class="mb-1">{{ formatMoney(totals.deductible) }}</dd></div>
              <div class="d-flex justify-content-between fw-semibold"><dt>Total</dt><dd class="mb-1">{{ formatMoney(totals.total) }}</dd></div>
              <div v-if="Number(totals.claimTotal)" class="d-flex justify-content-between small fg-3"><dt class="fw-normal">Billed to the contract</dt><dd class="mb-1">{{ formatMoney(totals.claimNet) }}</dd></div>
              <div v-if="Number(totals.pending)" class="d-flex justify-content-between small fg-3"><dt class="fw-normal">Waiting for approval</dt><dd class="mb-1">{{ formatMoney(totals.pending) }}</dd></div>
              <template v-if="['invoiced', 'closed'].includes(ro.status)">
                <div class="d-flex justify-content-between"><dt class="fw-normal">Paid</dt><dd class="mb-1">{{ formatMoney(detail.paid) }}</dd></div>
                <div class="d-flex justify-content-between fw-semibold"><dt>Balance due</dt><dd class="mb-0">{{ formatMoney(detail.balance) }}</dd></div>
              </template>
            </dl>
            <p v-if="!internal" class="small fg-3 mt-3 mb-0">Labor and sublet aren't taxed. Parts and taxed fees are.</p>
          </DsCard>

          <DsCard v-if="!internal && ro.authorizedAt" title="Customer approval">
            <p class="mb-0">{{ formatMoney(ro.authorizedAmount) }} · {{ ro.authorizationMethod === 'online' ? `Online, signed ${ro.authorizedBy}`
              : APPROVAL[ro.authorizationMethod ?? ''] ?? ro.authorizationMethod }}</p>
            <p class="small fg-3 mb-0">{{ formatMoment(ro.authorizedAt) }}</p>
          </DsCard>

          <DsCard v-if="detail.payments.length" title="Payments">
            <ul class="list-unstyled vstack gap-2 mb-0">
              <li v-for="p in detail.payments" :key="p.id">
                <div class="d-flex justify-content-between"><span>{{ PAID_BY[p.method] ?? p.method }}<template v-if="p.processor_ref"> #{{ p.processor_ref }}</template></span><span>{{ formatMoney(p.amount) }}</span></div>
                <div class="small fg-3">{{ formatMoment(p.received_at) }}<template v-if="p.received_by"> · {{ p.received_by }}</template></div>
              </li>
            </ul>
          </DsCard>
        </div>
      </div>
    </template>

    <DsModal v-model="approval.open" title="Record the customer's approval" size="sm">
      <form id="approve-form" class="vstack gap-3" @submit.prevent="approve">
        <p class="mb-0">The customer approves {{ formatMoney(totals.total) }} of work: the approved jobs as they stand now.</p>
        <DsSelect v-model="approval.method" label="How they approved it" :options="APPROVAL" />
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" @click="approval.open = false">Cancel</DsButton>
        <DsButton type="submit" form="approve-form" :loading="busy === 'approve'">Record approval</DsButton>
      </template>
    </DsModal>

    <DsModal v-model="payment.open" title="Take a payment" size="sm">
      <form id="pay-form" class="vstack gap-3" @submit.prevent="takePayment">
        <DsMoney v-model="payment.amount" label="Amount" :hint="`Balance due ${formatMoney(detail?.balance)}`" :error="errors.amount" required />
        <DsSelect v-model="payment.method" label="Paid by" :options="PAYMENT_METHOD" />
        <DsInput v-model="payment.reference" :label="payment.method === 'financing' ? 'Finance company and approval #' : 'Card last 4 / reference'" :maxlength="50" />
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" @click="payment.open = false">Cancel</DsButton>
        <DsButton type="submit" form="pay-form" :loading="busy === 'payments'">Take payment</DsButton>
      </template>
    </DsModal>

    <DsModal v-model="claimPay.open" title="The contract company paid" size="sm">
      <form id="claim-pay-form" class="vstack gap-3" @submit.prevent="payClaim">
        <DsMoney v-model="claimPay.amount" label="Amount received" :hint="`Billed ${formatMoney(detail?.totals.claimNet)}`" :error="errors.amount" required />
        <DsSelect v-model="claimPay.method" label="Paid by" :options="CLAIM_METHODS" />
        <DsInput v-model="claimPay.reference" label="Check # / reference" :maxlength="50" />
        <DsInput v-if="claimShort" v-model="claimPay.note" label="Why they paid less" :maxlength="200" :error="errors.note" required
          hint="The rest is written off as a claim short-pay." />
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" @click="claimPay.open = false">Cancel</DsButton>
        <DsButton type="submit" form="claim-pay-form" :loading="busy === 'claim-payment'">Record payment</DsButton>
      </template>
    </DsModal>

    <DsModal v-model="picker.open" title="Add a part from the catalog" size="lg">
      <div class="vstack gap-3">
        <DsSearch v-model="picker.q" label="Search parts" placeholder="Part #, brand, description" />
        <p v-if="!picker.rows.length" class="small fg-3 mb-0">{{ picker.loading ? 'Searching…' : 'No parts found. Add parts under Service → Parts, or type the part in.' }}</p>
        <DsTable v-else :columns="PICK_COLUMNS" :rows="picker.rows" row-key="id">
          <template #cell-part_number="{ row }"><span class="id text-nowrap">{{ row.part_number }}</span>
            <div class="small fg-3">{{ [row.stock_number, row.brand].filter(Boolean).join(' · ') }}</div></template>
          <template #cell-on_hand="{ row }">
            <span :class="row.is_stocked && Number(row.on_hand) <= 0 ? 'fg-danger' : row.is_stocked ? '' : 'small fg-3'">{{ row.is_stocked ? qtyText(row.on_hand) : 'Not stocked' }}</span>
          </template>
          <template #cell-default_price="{ row }">{{ row.default_price ? formatMoney(row.default_price) : '' }}</template>
          <template #cell-add="{ row }"><DsButton size="sm" variant="outline" :aria-label="`Add ${row.part_number}`" @click="pick(row)">Add</DsButton></template>
        </DsTable>
      </div>
    </DsModal>

    <DsModal v-model="voidOpen" title="Void this repair order?" size="sm">
      <p class="mb-0">It stays on file as voided, and nothing is charged. This can't be undone.</p>
      <template #footer>
        <DsButton variant="text" theme="secondary" @click="voidOpen = false">Keep it</DsButton>
        <DsButton theme="danger" :loading="busy === 'void'" @click="voidRo">Void</DsButton>
      </template>
    </DsModal>
    <PdfPreview ref="pdf" />
  </AppShell>
</template>
