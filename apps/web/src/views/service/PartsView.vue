<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Parts: the rooftop's parts catalog and shelf stock. Add parts, receive a supplier's invoice, count the shelf.
     Repair orders pick parts from here; stocked parts come off the shelf when the RO is invoiced. -->
<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError, type Issue } from '../../api';
import ImportCsvModal, { type ImportField } from '../../components/ImportCsvModal.vue';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsModal from '../../components/ds/DsModal.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatMoney } from '../../format';
import { amount, isMoney, isWhole, isYesNo, yesNo, type Check } from '../../importing';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { toneBadge } from '../inventory/inventory';

interface PartRow {
  id: string; stock_number: string | null; part_number: string; brand: string | null; description: string; category: string | null; default_cost: string | null;
  default_price: string | null; is_stocked: boolean; on_hand: string; min_qty: string | null; bin_location: string | null; avg_cost: string | null;
  core_charge: string | null; taxable: boolean; upc: string | null; alt_numbers: string | null; warranty_months: number | null; fits: string | null;
  preferred_vendor_id: string | null; vendor_name: string | null;
  [key: string]: unknown;
}
const FILTERS = { all: 'All', stocked: 'On the shelf', low: 'Low stock' } as const;
const COLUMNS = [
  { key: 'stock_number', label: 'Stock #' }, { key: 'part_number', label: 'Part #' }, { key: 'description', label: 'Description' }, { key: 'bin_location', label: 'Bin' },
  { key: 'on_hand', label: 'On hand', align: 'end' as const }, { key: 'cost', label: 'Cost', align: 'end' as const },
  { key: 'default_price', label: 'Sell price', align: 'end' as const }, { key: 'actions', label: '' },
];

const route = useRoute();
const router = useRouter();
const filter = computed(() => (typeof route.query.filter === 'string' ? route.query.filter : 'all'));
const page = computed(() => Math.max(1, Number(route.query.page) || 1));
const search = ref(typeof route.query.q === 'string' ? route.query.q : '');
const data = ref<{ rows: PartRow[]; total: number; pageSize: number; canWrite: boolean } | null>(null);
const error = ref('');
const loading = ref(false);
const setQuery = (patch: Record<string, string | undefined>) => void router.replace({ query: { ...route.query, page: undefined, ...patch } });
let timer: ReturnType<typeof setTimeout> | undefined;
watch(search, (q) => {
  clearTimeout(timer);
  timer = setTimeout(() => setQuery({ q: q.trim() || undefined }), 250);
});
async function load() {
  if (!dealershipId.value) return;
  loading.value = true;
  error.value = '';
  const params = new URLSearchParams({ filter: filter.value, page: String(page.value) });
  if (typeof route.query.q === 'string') params.set('q', route.query.q);
  try {
    data.value = await api(`/api/service/parts?${params}`, { dealershipId: dealershipId.value });
  } catch {
    error.value = "Couldn't load parts. Try again.";
  } finally {
    loading.value = false;
  }
}
watch(() => [route.query, dealershipId.value], load, { immediate: true });
const lastPage = computed(() => (data.value ? Math.max(1, Math.ceil(data.value.total / data.value.pageSize)) : 1));
const low = (p: PartRow) => p.is_stocked && Number(p.on_hand) <= Number(p.min_qty ?? 0);
const qtyText = (q: string) => String(Number(q));
const months = (v: string) => (v.trim() ? Number(v.trim()) : null);
const supplier = (f: { vendorId: string; newVendor: string }) =>
  ({ vendorId: f.vendorId && f.vendorId !== NEW ? f.vendorId : null, newVendor: f.vendorId === NEW ? f.newVendor : '' });
const toErrors = (err: unknown) => (err instanceof ApiError && err.issues.length
  ? Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]))
  : { form: "Couldn't save. Try again." });

// add / edit a part
const blank = () => ({ stockNumber: '', onHand: '', partNumber: '', brand: '', description: '', category: '', defaultCost: '', defaultPrice: '', isStocked: false, minQty: '',
  binLocation: '', vendorId: '', newVendor: '', coreCharge: '', taxable: true, upc: '', altNumbers: '', warrantyMonths: '', fits: '' });
const form = reactive({ open: false, id: null as string | null, f: blank(), errors: {} as Record<string, string> });
function openPart(p?: PartRow) {
  form.id = p?.id ?? null;
  form.f = p
    ? { stockNumber: p.stock_number ?? '', onHand: '', partNumber: p.part_number, brand: p.brand ?? '', description: p.description, category: p.category ?? '', defaultCost: p.default_cost ?? '',
        defaultPrice: p.default_price ?? '', isStocked: p.is_stocked, minQty: p.min_qty ? qtyText(p.min_qty) : '', binLocation: p.bin_location ?? '',
        vendorId: p.preferred_vendor_id ?? '', newVendor: '', coreCharge: p.core_charge ?? '', taxable: p.taxable, upc: p.upc ?? '', altNumbers: p.alt_numbers ?? '',
        warrantyMonths: p.warranty_months === null ? '' : String(p.warranty_months), fits: p.fits ?? '' }
    : blank();
  void loadVendors();
  form.errors = {};
  form.open = true;
}
async function savePart() {
  const f = form.f;
  try {
    await api(form.id ? `/api/service/parts/${form.id}` : '/api/service/parts', {
      dealershipId: dealershipId.value,
      body: { ...f, defaultCost: f.defaultCost || null, defaultPrice: f.defaultPrice || null, minQty: f.minQty || null, onHand: f.onHand.trim() || null,
        coreCharge: f.coreCharge || null, warrantyMonths: months(f.warrantyMonths), ...supplier(f) },
    });
    form.open = false;
    await load();
  } catch (err) {
    form.errors = toErrors(err);
  }
}

// add many from a spreadsheet, through the same API as the Add part form
const importOpen = ref(false);
const isQty: Check = (v) => (!v || /^\d{1,5}(\.\d{1,2})?$/.test(v.replace(/[,\s]/g, '')) ? null : 'a number like 12');
const IMPORT_FIELDS: ImportField[] = [
  { key: 'stockNumber', label: 'Stock #', example: '', unique: true },
  { key: 'partNumber', label: 'Part #', example: 'D1234', required: true },
  { key: 'brand', label: 'Brand', example: 'Acme' },
  { key: 'description', label: 'Description', example: 'Brake pads, front', required: true },
  { key: 'category', label: 'Category', example: 'Brakes' },
  { key: 'defaultCost', label: 'Cost', example: '30.00', check: isMoney },
  { key: 'defaultPrice', label: 'Sell price', example: '70.00', check: isMoney },
  { key: 'isStocked', label: 'On the shelf', example: 'Yes', check: isYesNo },
  { key: 'onHand', label: 'On hand', example: '12', check: (v, r) => isQty(v, r) ?? (v && Number(v) > 0 && !r.defaultCost ? 'needs a cost' : null) },
  { key: 'minQty', label: 'Reorder at', example: '4', check: isQty },
  { key: 'binLocation', label: 'Bin', example: 'A-3' },
  { key: 'supplier', label: 'Supplier', example: 'NAPA' },
  { key: 'coreCharge', label: 'Core charge', example: '0', check: isMoney },
  { key: 'taxable', label: 'Taxable', example: 'Yes', check: isYesNo },
  { key: 'upc', label: 'Barcode', example: '', unique: true },
  { key: 'altNumbers', label: 'Other part #s', example: '' },
  { key: 'warrantyMonths', label: 'Warranty months', example: '12', check: isWhole(0, 999) },
  { key: 'fits', label: 'Fits', example: '' },
];
const importPart = (r: Record<string, string>) => {
  const qty = (v: string) => v.replace(/[,\s]/g, '') || null;
  // "On the shelf" blank: yes when a count is given
  const stocked = yesNo(r.isStocked!) ?? !!qty(r.onHand!);
  return api('/api/service/parts', {
    dealershipId: dealershipId.value,
    body: { ...r, defaultCost: amount(r.defaultCost!) || null, defaultPrice: amount(r.defaultPrice!) || null, isStocked: stocked,
      onHand: stocked ? qty(r.onHand!) : null, minQty: stocked ? qty(r.minQty!) : null, newVendor: r.supplier, coreCharge: amount(r.coreCharge!) || null,
      taxable: yesNo(r.taxable!) ?? true, warrantyMonths: months(r.warrantyMonths!.replace(/[,\s]/g, '')) },
  });
};

// receive from a supplier's invoice
const vendors = ref<Record<string, string>>({});
const NEW = '__new';
async function loadVendors() {
  const list = await api<{ id: string; name: string }[]>('/api/vendors', { dealershipId: dealershipId.value }).catch(() => []);
  vendors.value = { ...Object.fromEntries(list.map((v) => [v.id, v.name])), [NEW]: 'New supplier…' };
  return list.length;
}
const rcv = reactive({ open: false, part: null as PartRow | null, f: { quantity: '', unitCost: '', vendorId: '', newVendor: '', invoiceNumber: '', paid: false }, errors: {} as Record<string, string> });
async function openReceive(p: PartRow) {
  const n = await loadVendors();
  Object.assign(rcv, { open: true, part: p, errors: {}, f: {
    quantity: '', unitCost: p.default_cost ?? '', vendorId: p.preferred_vendor_id ?? (n ? '' : NEW), newVendor: '', invoiceNumber: '', paid: false } });
}
async function receive() {
  const f = rcv.f;
  try {
    await api(`/api/service/parts/${rcv.part!.id}/receive`, {
      dealershipId: dealershipId.value,
      body: { ...f, vendorId: f.vendorId && f.vendorId !== NEW ? f.vendorId : null, newVendor: f.vendorId === NEW ? f.newVendor : '' },
    });
    rcv.open = false;
    await load();
  } catch (err) {
    rcv.errors = toErrors(err);
  }
}

// shelf count
const cnt = reactive({ open: false, part: null as PartRow | null, onHand: '', errors: {} as Record<string, string> });
const openCount = (p: PartRow) => Object.assign(cnt, { open: true, part: p, onHand: qtyText(p.on_hand), errors: {} });
async function count() {
  try {
    await api(`/api/service/parts/${cnt.part!.id}/count`, { dealershipId: dealershipId.value, body: { onHand: cnt.onHand.trim() } });
    cnt.open = false;
    await load();
  } catch (err) {
    cnt.errors = toErrors(err);
  }
}
</script>

<template>
  <AppShell>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-6">
      <h1 class="h2 mb-0">Parts</h1>
      <div v-if="data?.canWrite" class="d-flex flex-wrap gap-2">
        <DsButton variant="outline" icon="upload" @click="importOpen = true">Import CSV</DsButton>
        <DsButton icon="add" @click="openPart()">Add part</DsButton>
      </div>
    </div>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-4">
      <div class="d-flex flex-wrap gap-2" role="group" aria-label="Filter parts">
        <DsChip v-for="(text, key) in FILTERS" :key="key" :active="filter === key" @click="setQuery({ filter: key === 'all' ? undefined : key })">{{ text }}</DsChip>
      </div>
      <DsSearch v-model="search" label="Search parts" placeholder="Stock #, part #, barcode, description, fits" style="max-width: 320px" />
    </div>
    <DsAlert v-if="error">{{ error }}</DsAlert>
    <DsTable v-else :columns="COLUMNS" :rows="data?.rows ?? []" row-key="id"
      :empty="loading ? 'Loading…' : 'No parts here yet. Add the parts you keep on the shelf or use often; repair orders can then pick them.'">
      <template #cell-stock_number="{ row }"><span class="id text-nowrap">{{ row.stock_number }}</span></template>
      <template #cell-part_number="{ row }"><span class="id text-nowrap">{{ row.part_number }}</span><div v-if="row.brand" class="small fg-3">{{ row.brand }}</div></template>
      <template #cell-description="{ row }">{{ row.description }}
        <div v-if="row.category || row.vendor_name || row.fits" class="small fg-3">{{ [row.category, row.vendor_name, row.fits].filter(Boolean).join(' · ') }}</div>
      </template>
      <template #cell-on_hand="{ row }">
        <template v-if="row.is_stocked">
          <DsBadge v-if="low(row)" v-bind="toneBadge('danger')">{{ qtyText(row.on_hand) }} · low</DsBadge>
          <template v-else>{{ qtyText(row.on_hand) }}</template>
        </template>
        <span v-else class="small fg-3">Not stocked</span>
      </template>
      <template #cell-cost="{ row }">{{ row.avg_cost ?? row.default_cost ? formatMoney((row.avg_cost ?? row.default_cost)!) : '' }}</template>
      <template #cell-default_price="{ row }">
        {{ row.default_price ? formatMoney(row.default_price) : '' }}
        <div v-if="row.core_charge || !row.taxable" class="small fg-3 text-nowrap">{{ [row.core_charge ? `+ ${formatMoney(row.core_charge)} core` : '', row.taxable ? '' : 'no tax'].filter(Boolean).join(' · ') }}</div>
      </template>
      <template #cell-actions="{ row }">
        <div v-if="data?.canWrite" class="d-flex justify-content-end gap-1 text-nowrap">
          <template v-if="row.is_stocked">
            <DsButton variant="text" size="sm" @click="openReceive(row)">Receive</DsButton>
            <DsButton variant="text" size="sm" @click="openCount(row)">Count</DsButton>
          </template>
          <DsButton variant="text" size="sm" @click="openPart(row)">Edit</DsButton>
        </div>
      </template>
    </DsTable>
    <nav v-if="data && data.total > data.pageSize" class="d-flex justify-content-end align-items-center gap-2 mt-4" aria-label="Pages">
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page <= 1" @click="setQuery({ page: String(page - 1) })">‹ Previous</DsButton>
      <span class="small fg-3">Page {{ page }} of {{ lastPage }}</span>
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page >= lastPage" @click="setQuery({ page: String(page + 1) })">Next ›</DsButton>
    </nav>

    <DsModal v-model="form.open" :title="form.id ? `Edit ${form.f.partNumber}` : 'Add part'" size="lg">
      <form id="part-form" class="vstack gap-3" @submit.prevent="savePart">
        <DsAlert v-if="form.errors.form">{{ form.errors.form }}</DsAlert>
        <div class="row g-3">
          <div class="col-12 lg:col-3"><DsInput v-model="form.f.stockNumber" label="Stock #" :maxlength="30" :hint="form.id ? 'Your number for it' : 'Blank: numbered for you'" :error="form.errors.stockNumber" /></div>
          <div class="col-12 lg:col-3"><DsInput v-model="form.f.partNumber" label="Part #" :maxlength="50" hint="The maker's number" :error="form.errors.partNumber" required /></div>
          <div class="col-12 lg:col-3"><DsInput v-model="form.f.brand" label="Brand" :maxlength="50" hint="Optional: Motorcraft…" /></div>
          <div class="col-12 lg:col-3"><DsInput v-model="form.f.category" label="Category" :maxlength="50" hint="Optional: brakes…" /></div>
          <div class="col-12"><DsInput v-model="form.f.description" label="Description" :maxlength="200" :error="form.errors.description" required /></div>
          <div class="col-12 lg:col-6"><DsMoney v-model="form.f.defaultCost" label="Cost each" hint="What you pay. Receiving updates it." :error="form.errors.defaultCost" /></div>
          <div class="col-12 lg:col-6"><DsMoney v-model="form.f.defaultPrice" label="Sell price each" hint="What the customer pays." :error="form.errors.defaultPrice" /></div>
          <div class="col-12 lg:col-6"><DsMoney v-model="form.f.coreCharge" label="Core charge" hint="Deposit on the old part (batteries, alternators…). Added to repair orders as its own line." :error="form.errors.coreCharge" /></div>
          <div class="col-12 lg:col-6"><DsInput v-model="form.f.warrantyMonths" label="Warranty, months" inputmode="numeric" :maxlength="3" hint="The supplier's warranty. Shows on the repair order." :error="form.errors.warrantyMonths" /></div>
          <div class="col-12"><DsCheckbox v-model="form.f.taxable" label="Charge sales tax on it" hint="Off for parts your state doesn't tax." /></div>
          <div class="col-12 lg:col-6">
            <DsSelect v-model="form.f.vendorId" label="Usual supplier" :options="vendors" placeholder="None" :error="form.errors.vendorId" />
          </div>
          <div v-if="form.f.vendorId === NEW" class="col-12 lg:col-6"><DsInput v-model="form.f.newVendor" label="Supplier name" :maxlength="100" :error="form.errors.newVendor" required /></div>
          <div class="col-12 lg:col-6"><DsInput v-model="form.f.upc" label="Barcode" :maxlength="40" hint="UPC on the box. Scan it into search to find the part." :error="form.errors.upc" /></div>
          <div class="col-12 lg:col-6"><DsInput v-model="form.f.altNumbers" label="Other part #s" :maxlength="200" hint="Aftermarket numbers for the same part, with commas." /></div>
          <div class="col-12"><DsInput v-model="form.f.fits" label="Fits" :maxlength="200" hint="Optional: Ford F-150 2015-2020, Expedition" /></div>
        </div>
        <DsCheckbox v-model="form.f.isStocked" switch label="Keep it on the shelf" hint="Count how many you have. Receiving adds to it; invoiced repair orders take from it." />
        <div v-if="form.errors.isStocked" class="small fg-danger">{{ form.errors.isStocked }}</div>
        <div v-if="form.f.isStocked" class="row g-3">
          <div v-if="!form.id" class="col-12"><DsInput v-model="form.f.onHand" label="On the shelf now" inputmode="decimal" :maxlength="8"
            hint="How many you already have. Valued at the cost each and added to your books as starting stock. Later stock comes in with Receive." :error="form.errors.onHand" /></div>
          <div class="col-12 lg:col-6"><DsInput v-model="form.f.minQty" label="Reorder at" inputmode="decimal" :maxlength="8" hint="Shows as low stock at or below this." :error="form.errors.minQty" /></div>
          <div class="col-12 lg:col-6"><DsInput v-model="form.f.binLocation" label="Bin" :maxlength="30" hint="Where it is: A-3, back shelf…" /></div>
        </div>
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" data-bs-dismiss="dialog">Cancel</DsButton>
        <DsButton type="submit" form="part-form">Save</DsButton>
      </template>
    </DsModal>

    <ImportCsvModal v-model="importOpen" title="Import parts" noun="parts" file-name="parts-template" :fields="IMPORT_FIELDS" :save="importPart" @done="load">
      <ul class="ps-4 mb-0">
        <li>Stock #: leave it blank to number the part automatically (P1001, P1002…).</li>
        <li>Money: plain numbers; $ and commas are fine.</li>
        <li>On the shelf: Yes or No. Blank = Yes when On hand has a number. On hand needs a cost: it's added to your books as starting stock.</li>
        <li>Supplier: a name. A supplier not on your list yet is added. Taxable: Yes or No, blank = Yes. Other part #s: separate them with commas.</li>
        <li>A part # already in your catalog (same brand) is refused, so importing the same file twice adds nothing.</li>
      </ul>
    </ImportCsvModal>

    <DsModal v-model="rcv.open" :title="`Receive ${rcv.part?.part_number ?? ''}`">
      <form id="receive-form" class="vstack gap-3" @submit.prevent="receive">
        <DsAlert v-if="rcv.errors.form">{{ rcv.errors.form }}</DsAlert>
        <p class="small fg-3 mb-0">{{ rcv.part?.description }} · {{ rcv.part ? qtyText(rcv.part.on_hand) : '' }} on hand now</p>
        <div class="row g-3">
          <div class="col-6"><DsInput v-model="rcv.f.quantity" label="Quantity" inputmode="decimal" :maxlength="8" :error="rcv.errors.quantity" required /></div>
          <div class="col-6"><DsMoney v-model="rcv.f.unitCost" label="Cost each" :error="rcv.errors.unitCost" required /></div>
        </div>
        <DsSelect v-model="rcv.f.vendorId" label="Supplier" :options="vendors" placeholder="Choose a supplier" :error="rcv.errors.vendorId" required />
        <DsInput v-if="rcv.f.vendorId === NEW" v-model="rcv.f.newVendor" label="Supplier name" :maxlength="100" :error="rcv.errors.newVendor" required />
        <DsInput v-model="rcv.f.invoiceNumber" label="Supplier's invoice #" :maxlength="50" :error="rcv.errors.invoiceNumber" required />
        <DsCheckbox v-model="rcv.f.paid" label="Paid now" hint="Leave off if it's on account with the supplier." />
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" data-bs-dismiss="dialog">Cancel</DsButton>
        <DsButton type="submit" form="receive-form">Receive</DsButton>
      </template>
    </DsModal>

    <DsModal v-model="cnt.open" :title="`Count ${cnt.part?.part_number ?? ''}`" size="sm">
      <form id="count-form" class="vstack gap-3" @submit.prevent="count">
        <DsAlert v-if="cnt.errors.form">{{ cnt.errors.form }}</DsAlert>
        <DsInput v-model="cnt.onHand" label="How many are on the shelf?" inputmode="decimal" :maxlength="8" :error="cnt.errors.onHand"
          hint="The difference goes to cost of parts in the books." required />
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" data-bs-dismiss="dialog">Cancel</DsButton>
        <DsButton type="submit" form="count-form">Save count</DsButton>
      </template>
    </DsModal>
  </AppShell>
</template>
