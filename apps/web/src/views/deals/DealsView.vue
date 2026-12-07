<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Deals: open quotes first; sold and cancelled behind the chips. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatDate, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, myRoles } from '../../session';
import { vehicleName } from '../inventory/inventory';
import { DEAL_STATUS, DEAL_TYPES, dealTone } from './deal';

interface Row {
  id: string; deal_number: string; deal_type: string; status: string; contract_date: string | null; stock_number: string;
  model_year: number; make: string; model: string; trim: string | null; buyer_name: string; buyer_id: string; salesperson: string | null;
  selling_price: string; discount: string; front_gross: string | null; inventory_unit_id: string;
  [key: string]: unknown;
}
const FILTERS = { open: 'Open', finalized: 'Sold', cancelled: 'Cancelled', all: 'All' } as const;

const route = useRoute();
const router = useRouter();
const status = computed(() => (typeof route.query.status === 'string' ? route.query.status : 'open'));
const search = ref(typeof route.query.q === 'string' ? route.query.q : '');
const data = ref<{ rows: Row[]; showCost: boolean } | null>(null);
const error = ref('');
const loading = ref(false);

let timer: ReturnType<typeof setTimeout> | undefined;
watch(search, (q) => {
  clearTimeout(timer);
  timer = setTimeout(() => void router.replace({ query: { ...route.query, q: q.trim() || undefined } }), 250);
});

async function load() {
  if (!dealershipId.value) return;
  loading.value = true;
  error.value = '';
  const params = new URLSearchParams({ status: status.value });
  if (typeof route.query.q === 'string') params.set('q', route.query.q);
  try {
    data.value = await api(`/api/deals?${params}`, { dealershipId: dealershipId.value });
  } catch {
    error.value = "Couldn't load deals. Try again.";
  } finally {
    loading.value = false;
  }
}
watch(() => [route.query, dealershipId.value], load, { immediate: true });

const columns = computed(() => [
  { key: 'deal_number', label: 'Deal' }, { key: 'buyer_name', label: 'Buyer' }, { key: 'vehicle', label: 'Vehicle' },
  { key: 'deal_type', label: 'Type' }, { key: 'status', label: 'Status' }, { key: 'contract_date', label: 'Date' },
  { key: 'salesperson', label: 'Salesperson' }, { key: 'price', label: 'Price', align: 'end' as const },
  ...(data.value?.showCost ? [{ key: 'front_gross', label: 'Gross', align: 'end' as const }] : []),
]);
const canSell = computed(() => myRoles.value.some((r) => ['owner', 'manager', 'office', 'sales', 'f_and_i'].includes(r)));
</script>

<template>
  <AppShell>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-6">
      <h1 class="h2 mb-0">Deals</h1>
      <DsButton v-if="canSell" icon="add" @click="router.push({ name: 'deal-add' })">Start a deal</DsButton>
    </div>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-4">
      <div class="d-flex flex-wrap gap-2" role="group" aria-label="Filter by status">
        <DsChip v-for="(text, key) in FILTERS" :key="key" :active="status === key" @click="router.replace({ query: { ...route.query, status: key === 'open' ? undefined : key } })">
          {{ text }}
        </DsChip>
      </div>
      <DsSearch v-model="search" label="Search deals" placeholder="Deal #, stock #, buyer, VIN" style="max-width: 320px" />
    </div>
    <DsAlert v-if="error">{{ error }}</DsAlert>
    <DsTable v-else :columns="columns" :rows="data?.rows ?? []" row-key="id" :empty="loading ? 'Loading…' : 'No deals here.'">
      <template #cell-deal_number="{ row }"><RouterLink class="id" :to="{ name: 'deal', params: { id: row.id } }">{{ row.deal_number }}</RouterLink></template>
      <template #cell-buyer_name="{ row }"><RouterLink :to="{ name: 'customer', params: { id: row.buyer_id } }">{{ row.buyer_name }}</RouterLink></template>
      <template #cell-vehicle="{ row }"><span class="text-nowrap">{{ vehicleName(row) }}</span> <span class="id fg-3">#{{ row.stock_number }}</span></template>
      <template #cell-deal_type="{ row }">{{ DEAL_TYPES[row.deal_type] ?? row.deal_type }}</template>
      <template #cell-status="{ row }"><DsBadge v-bind="dealTone(row.status)">{{ DEAL_STATUS[row.status] ?? row.status }}</DsBadge></template>
      <template #cell-contract_date="{ row }">{{ formatDate(row.contract_date) }}</template>
      <template #cell-price="{ row }">{{ formatMoney(row.selling_price, true) }}</template>
      <template #cell-front_gross="{ row }">
        <span v-if="row.front_gross" :class="{ 'fg-danger': row.front_gross.startsWith('-') }">{{ formatMoney(row.front_gross, true) }}</span>
        <span v-else class="fg-3">—</span>
      </template>
    </DsTable>
  </AppShell>
</template>
