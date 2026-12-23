<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Inventory list & aging (inventory.html). Filters live in the URL, so Back returns to the same view. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError } from '../../api';
import ImportCsvModal, { type ImportField } from '../../components/ImportCsvModal.vue';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsKpi from '../../components/ds/DsKpi.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatInt, formatMoney } from '../../format';
import { amount, choice, isDate, isMoney, isOneOf, isoDate, isWhole, whole } from '../../importing';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { photoUrl, SOURCE_LABELS, STATUS_LABELS, toneBadge, vehicleName, type InventoryRow } from './inventory';

// "Add many": a CSV of cars, each saved like the Add vehicle form (a purchase entry in the books for each)
const importOpen = ref(false);
const IMPORT_SOURCES = Object.fromEntries(['auction', 'online_auction', 'wholesaler', 'street_purchase', 'dealer_trade', 'other'].map((k) => [k, SOURCE_LABELS[k]!]));
const IMPORT_STATUS = { available: 'Available', in_recon: 'In recon', in_transit: 'In transit' };
const IMPORT_PAID = { paid: 'Paid', unpaid: 'Owed' };
const IMPORT_FIELDS: ImportField[] = [
  { key: 'vin', label: 'VIN', example: '1HGCV1F34KA021775', required: true, unique: true,
    check: (v) => (!v || /^[A-HJ-NPR-Z0-9]{17}$/i.test(v) ? null : '17 letters and digits, no I, O or Q') },
  { key: 'modelYear', label: 'Year', example: '2019', required: true, check: isWhole(1950, new Date().getFullYear() + 2) },
  { key: 'make', label: 'Make', example: 'Honda', required: true },
  { key: 'model', label: 'Model', example: 'Accord', required: true },
  { key: 'trim', label: 'Trim', example: 'Sport' },
  { key: 'bodyStyle', label: 'Body style', example: 'Sedan' },
  { key: 'exteriorColor', label: 'Color', example: 'Black' },
  { key: 'odometer', label: 'Mileage', example: '58210', required: true, check: isWhole(0, 2_000_000) },
  { key: 'stockNumber', label: 'Stock #', example: '', unique: true },
  { key: 'purchaseDate', label: 'Purchase date', example: '2026-12-01', required: true, check: isDate },
  { key: 'purchasePrice', label: 'Purchase price', example: '15800.00', required: true, check: isMoney },
  { key: 'buyerFee', label: 'Buyer fee', example: '395.00', check: isMoney },
  { key: 'listPrice', label: 'List price', example: '20995.00', check: isMoney },
  { key: 'source', label: 'Bought from', example: 'Auction', check: isOneOf(IMPORT_SOURCES) },
  { key: 'status', label: 'Status', example: 'Available', check: isOneOf(IMPORT_STATUS) },
  { key: 'paidStatus', label: 'Paid', example: 'Paid', check: isOneOf(IMPORT_PAID) },
  { key: 'lotLocation', label: 'Lot location', example: 'Row A' },
];
const importCar = (r: Record<string, string>) => api('/api/inventory', {
  dealershipId: dealershipId.value!,
  body: {
    vin: r.vin, modelYear: whole(r.modelYear!), make: r.make, model: r.model, trim: r.trim, bodyStyle: r.bodyStyle, exteriorColor: r.exteriorColor,
    odometer: whole(r.odometer!), stockNumber: r.stockNumber, purchaseDate: isoDate(r.purchaseDate!), purchasePrice: amount(r.purchasePrice!),
    buyerFee: amount(r.buyerFee!) || '0', listPrice: amount(r.listPrice!) || null, lotLocation: r.lotLocation,
    source: choice(r.source!, IMPORT_SOURCES, 'auction'), status: choice(r.status!, IMPORT_STATUS, 'available'), paidStatus: choice(r.paidStatus!, IMPORT_PAID, 'paid'),
  },
});

interface Kpis { in_stock: string; over_60_days: string; in_transit: string; in_recon: string; stock_cost: string | null; avg_days: number | null; sold_30_days: string }
interface Page { rows: InventoryRow[]; total: number; page: number; pageSize: number; showCost: boolean }

const FILTERS = { in_stock: 'In stock', available: 'Available', in_recon: 'In recon', in_transit: 'In transit', hold: 'On hold', sold: 'Sold', all: 'All' } as const;
const SORTS = { age: 'Oldest first', stock: 'Stock #', price: 'Highest price', year: 'Newest year' } as const;

const route = useRoute();
const router = useRouter();
const str = (v: unknown, fallback: string) => (typeof v === 'string' && v ? v : fallback);

const status = computed(() => str(route.query.status, 'in_stock'));
const sort = computed(() => str(route.query.sort, 'age'));
const page = computed(() => Math.max(1, Number(str(route.query.page, '1')) || 1));
const search = ref(str(route.query.q, ''));

function setQuery(patch: Record<string, string | undefined>) {
  void router.replace({ query: { ...route.query, page: undefined, ...patch } });
}

// wait for a pause in typing before searching
let timer: ReturnType<typeof setTimeout> | undefined;
watch(search, (q) => {
  clearTimeout(timer);
  timer = setTimeout(() => setQuery({ q: q.trim() || undefined }), 250);
});

const data = ref<Page | null>(null);
const kpis = ref<Kpis | null>(null);
const error = ref('');
const loading = ref(false);

// a page change fetches only that page: the figures above and the ticked cars stay as they are
let kpisFor = '';
async function load() {
  if (!dealershipId.value) return;
  loading.value = true;
  error.value = '';
  const params = new URLSearchParams({ status: status.value, sort: sort.value, page: String(page.value) });
  if (route.query.q) params.set('q', String(route.query.q));
  const id = dealershipId.value;
  try {
    const [rows, k] = await Promise.all([
      api<Page>(`/api/inventory?${params}`, { dealershipId: id }),
      kpisFor === id ? kpis.value : api<Kpis>('/api/inventory/kpis', { dealershipId: id }),
    ]);
    [data.value, kpis.value, kpisFor] = [rows, k, id];
  } catch (err) {
    error.value = err instanceof ApiError && err.code === 'two_factor_required'
      ? 'Turn on two-factor sign-in to open inventory (account menu → Two-factor sign-in).'
      : "Couldn't load inventory. Try again.";
  } finally {
    loading.value = false;
  }
}
watch(() => [route.query, dealershipId.value], load, { immediate: true });
watch(dealershipId, () => { kpisFor = ''; picked.value = new Map(); });
// after adding cars: the figures change too
function reloadAll() { kpisFor = ''; void load(); }

// cars ticked for export, kept across pages and filters (id → stock #, for the summary)
const picked = ref(new Map<string, string>());
const pageRows = computed(() => data.value?.rows ?? []);
const pagePicked = computed(() => pageRows.value.filter((r) => picked.value.has(r.id)).length);
function pick(row: InventoryRow, on: boolean) {
  const next = new Map(picked.value);
  if (on) next.set(row.id, row.stock_number); else next.delete(row.id);
  picked.value = next;
}
function pickPage(on: boolean) {
  const next = new Map(picked.value);
  for (const r of pageRows.value) if (on) next.set(r.id, r.stock_number); else next.delete(r.id);
  picked.value = next;
}
const MAX_EXPORT = 50; // the API's limit per file
const exporting = ref(false);
const exportError = ref('');
async function exportPicked() {
  exporting.value = true;
  exportError.value = '';
  try {
    const res = await fetch('/api/inventory/export', {
      method: 'POST', headers: { 'content-type': 'application/json', 'x-dealership-id': dealershipId.value! },
      body: JSON.stringify({ ids: [...picked.value.keys()] }),
    });
    if (!res.ok) throw new Error(String(res.status));
    const a = document.createElement('a');
    a.href = URL.createObjectURL(await res.blob());
    a.download = /filename="([^"]+)"/.exec(res.headers.get('content-disposition') ?? '')?.[1] ?? 'inventory-export.zip';
    a.click();
    URL.revokeObjectURL(a.href);
  } catch {
    exportError.value = "Couldn't make the export. Try again, or pick fewer cars.";
  } finally {
    exporting.value = false;
  }
}

const columns = computed(() => [
  { key: 'pick', label: 'Pick' },
  { key: 'stock_number', label: 'Stock' },
  { key: 'vehicle', label: 'Vehicle' },
  { key: 'vin', label: 'VIN' },
  { key: 'odometer_in', label: 'Miles', align: 'end' as const },
  { key: 'age', label: 'Age' },
  { key: 'status', label: 'Status' },
  { key: 'list_price', label: 'Price', align: 'end' as const },
  ...(data.value?.showCost ? [
    { key: 'total_cost', label: 'Cost', align: 'end' as const },
    { key: 'potential_gross', label: 'Gross', align: 'end' as const },
  ] : []),
]);

const lastPage = computed(() => (data.value ? Math.max(1, Math.ceil(data.value.total / data.value.pageSize)) : 1));
// page numbers around the current one: 1 … 4 5 [6] 7 8 … 20
const pageNumbers = computed(() => {
  const last = lastPage.value, p = page.value;
  const keep = [...new Set([1, last, ...[p - 2, p - 1, p, p + 1, p + 2].filter((n) => n >= 1 && n <= last)])].sort((x, y) => x - y);
  return keep.flatMap((n, i) => (i && n - keep[i - 1]! > 1 ? ['…', n] : [n]));
});
const range = computed(() => {
  if (!data.value?.total) return '';
  const from = (data.value.page - 1) * data.value.pageSize + 1;
  return `${from}–${Math.min(from + data.value.pageSize - 1, data.value.total)} of ${data.value.total}`;
});
const daysSupply = computed(() => {
  const sold = Number(kpis.value?.sold_30_days ?? 0);
  return sold ? Math.round(Number(kpis.value!.in_stock) / (sold / 30)) : null;
});
</script>

<template>
  <AppShell>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-6">
      <h1 class="h2 mb-0">Inventory</h1>
      <div v-if="data?.showCost" class="d-flex flex-wrap gap-2">
        <DsButton variant="outline" icon="upload" @click="importOpen = true">Add multiple</DsButton>
        <DsButton icon="add" @click="router.push({ name: 'inventory-add' })">Add vehicle</DsButton>
      </div>
    </div>

    <div class="row g-4 mb-6">
      <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Units in stock" :value="kpis?.in_stock" /></div>
      <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Over 60 days" :value="kpis?.over_60_days" /></div>
      <div class="col-12 sm:col-6 xl:col-3">
        <DsKpi label="In transit / recon" :value="kpis ? `${kpis.in_transit} / ${kpis.in_recon}` : null" />
      </div>
      <div class="col-12 sm:col-6 xl:col-3">
        <DsKpi v-if="kpis?.stock_cost != null" label="Cost in stock" :value="formatMoney(kpis.stock_cost, true)">
          <small>avg {{ kpis.avg_days ?? 0 }} days on lot</small>
        </DsKpi>
        <DsKpi v-else label="Days supply" :value="daysSupply" />
      </div>
    </div>

    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-4">
      <div class="d-flex flex-wrap gap-2" role="group" aria-label="Filter by status">
        <DsChip v-for="(text, key) in FILTERS" :key="key" :active="status === key" @click="setQuery({ status: key === 'in_stock' ? undefined : key })">
          {{ text }}
        </DsChip>
      </div>
      <div class="d-flex gap-2 align-items-center">
        <DsSearch v-model="search" label="Search inventory" placeholder="Search stock #, VIN, model" style="max-width: 320px" />
        <DsSelect
          :model-value="sort"
          label="Sort"
          class="visually-hidden-label mb-0"
          :options="SORTS"
          @update:model-value="setQuery({ sort: $event === 'age' ? undefined : $event })"
        />
      </div>
    </div>

    <div v-if="picked.size" class="d-flex flex-wrap align-items-center gap-3 mb-3" role="status">
      <span class="fw-semibold">{{ picked.size }} {{ picked.size === 1 ? 'car' : 'cars' }} picked</span>
      <DsButton icon="download" :loading="exporting" :disabled="picked.size > MAX_EXPORT" @click="exportPicked">Export CSV + photos</DsButton>
      <DsButton variant="text" theme="secondary" @click="picked = new Map()">Clear</DsButton>
      <span v-if="picked.size > MAX_EXPORT" class="small fg-danger">Up to {{ MAX_EXPORT }} cars per export: untick {{ picked.size - MAX_EXPORT }}.</span>
      <span v-else class="small fg-3">A .zip with vehicles.csv and each car's photos, to upload to CarGurus, Carfax and other sites.</span>
    </div>
    <DsAlert v-if="exportError">{{ exportError }}</DsAlert>
    <DsAlert v-if="error">{{ error }}</DsAlert>

    <DsTable v-else :columns="columns" :rows="data?.rows ?? []" row-key="id" :empty="loading ? 'Loading…' : 'No vehicles match.'">
      <template #head-pick>
        <DsCheckbox :model-value="!!pageRows.length && pagePicked === pageRows.length" :indeterminate="pagePicked > 0 && pagePicked < pageRows.length"
          label="Pick every car on this page" hide-label @update:model-value="pickPage" />
      </template>
      <template #cell-pick="{ row }">
        <DsCheckbox :model-value="picked.has(row.id)" :label="`Pick ${row.stock_number}`" hide-label @update:model-value="pick(row, $event)" />
      </template>
      <template #cell-stock_number="{ row }">
        <RouterLink class="id" :to="{ name: 'inventory-unit', params: { id: row.id } }">{{ row.stock_number }}</RouterLink>
      </template>
      <template #cell-vehicle="{ row }">
        <div class="d-flex align-items-center gap-3">
          <img v-if="row.main_photo_id" class="list-thumb" :src="photoUrl(row.main_photo_id, 'thumb', dealershipId)" alt="" loading="lazy" width="64" height="48" />
          <span v-else class="list-thumb" aria-hidden="true"></span>
          <div>
            <div class="text-nowrap">{{ vehicleName(row) }}</div>
            <div class="small fg-3">
              {{ row.exterior_color }}<template v-if="!row.photos_count"> · no photos</template>
              <template v-if="row.title_brand !== 'clean'"> · <span class="fg-danger">{{ row.title_brand }} title</span></template>
            </div>
          </div>
        </div>
      </template>
      <template #cell-vin="{ row }"><span class="id">{{ row.vin }}</span></template>
      <template #cell-odometer_in="{ row }">{{ formatInt(row.odometer_in) }}</template>
      <template #cell-age="{ row }">
        <DsBadge v-bind="toneBadge(row.age_tone)">{{ row.days_in_stock }} {{ row.days_in_stock === 1 ? 'day' : 'days' }}</DsBadge>
      </template>
      <template #cell-status="{ row }">
        <DsBadge v-bind="toneBadge(row.status_tone)">{{ STATUS_LABELS[row.status] ?? row.status }}</DsBadge>
      </template>
      <template #cell-list_price="{ row }">
        <span v-if="row.list_price">{{ formatMoney(row.list_price, true) }}</span>
        <span v-else class="fg-3">Not priced</span>
      </template>
      <template #cell-total_cost="{ row }">{{ formatMoney(row.total_cost, true) }}</template>
      <template #cell-potential_gross="{ row }">
        <span :class="{ 'fg-danger': row.potential_gross?.startsWith('-') }">{{ formatMoney(row.potential_gross, true) }}</span>
      </template>
    </DsTable>

    <nav v-if="data && data.total > data.pageSize" class="d-flex flex-wrap justify-content-end align-items-center gap-2 mt-4" aria-label="Pages">
      <span class="small fg-3 me-2">{{ range }}</span>
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page <= 1" @click="setQuery({ page: String(page - 1) })">‹ Previous</DsButton>
      <template v-for="(n, i) in pageNumbers" :key="i">
        <span v-if="n === '…'" class="fg-3" aria-hidden="true">…</span>
        <DsButton v-else :variant="n === page ? 'solid' : 'outline'" theme="secondary" size="sm" :aria-current="n === page ? 'page' : undefined"
          @click="setQuery({ page: n === 1 ? undefined : String(n) })">{{ n }}</DsButton>
      </template>
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page >= lastPage" @click="setQuery({ page: String(page + 1) })">Next ›</DsButton>
    </nav>
    <ImportCsvModal v-model="importOpen" title="Add multiple vehicles" noun="vehicles" file-name="vehicles-template" :fields="IMPORT_FIELDS" :save="importCar" @done="reloadAll">
      <ul class="ps-4 mb-0">
        <li>Dates: 2026-12-01 or 12/1/2026. Money: plain numbers; $ and commas are fine.</li>
        <li>Stock #: leave it blank to number the car automatically.</li>
        <li>Bought from: {{ Object.values(IMPORT_SOURCES).join(', ') }}. Blank = Auction.</li>
        <li>Status: Available, In recon or In transit. Blank = Available. Paid: Paid or Owed. Blank = Paid. Floorplanned cars: add them one at a time.</li>
        <li>Each car is added to your books as a purchase, the same as the Add vehicle form.</li>
      </ul>
    </ImportCsvModal>
  </AppShell>
</template>

<style scoped>
.list-thumb {
  flex-shrink: 0;
  width: 64px;
  height: 48px;
  object-fit: cover;
  background: var(--bs-bg-2);
}

/* the sort picker sits in the toolbar: its label is for screen readers only */
.visually-hidden-label :deep(.form-label) {
  position: absolute;
  width: 1px;
  height: 1px;
  overflow: hidden;
  clip-path: inset(50%);
  white-space: nowrap;
}
</style>
