<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Inventory list & aging (inventory.html). Filters live in the URL, so Back returns to the same view. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsKpi from '../../components/ds/DsKpi.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatInt, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { photoUrl, STATUS_LABELS, toneBadge, vehicleName, type InventoryRow } from './inventory';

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

async function load() {
  if (!dealershipId.value) return;
  loading.value = true;
  error.value = '';
  const params = new URLSearchParams({ status: status.value, sort: sort.value, page: String(page.value) });
  if (route.query.q) params.set('q', String(route.query.q));
  try {
    [data.value, kpis.value] = await Promise.all([
      api<Page>(`/api/inventory?${params}`, { dealershipId: dealershipId.value }),
      api<Kpis>('/api/inventory/kpis', { dealershipId: dealershipId.value }),
    ]);
  } catch (err) {
    error.value = err instanceof ApiError && err.code === 'two_factor_required'
      ? 'Turn on two-factor sign-in to open inventory (account menu → Two-factor sign-in).'
      : "Couldn't load inventory. Try again.";
  } finally {
    loading.value = false;
  }
}
watch(() => [route.query, dealershipId.value], load, { immediate: true });

const columns = computed(() => [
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
      <DsButton v-if="data?.showCost" icon="add" @click="router.push({ name: 'inventory-add' })">Add vehicle</DsButton>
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

    <DsAlert v-if="error">{{ error }}</DsAlert>

    <DsTable v-else :columns="columns" :rows="data?.rows ?? []" row-key="id" :empty="loading ? 'Loading…' : 'No vehicles match.'">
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

    <div v-if="data && data.total > data.pageSize" class="d-flex justify-content-end align-items-center gap-3 mt-4">
      <span class="small fg-3">{{ range }}</span>
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page <= 1" @click="setQuery({ page: String(page - 1) })">Previous</DsButton>
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page >= lastPage" @click="setQuery({ page: String(page + 1) })">Next</DsButton>
    </div>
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
