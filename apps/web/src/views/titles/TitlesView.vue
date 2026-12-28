<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Titles & tags: what's still open. Sold cars whose buyer's title isn't done (soonest temp tag to run out first),
     then cars in stock whose title we don't have in hand yet. Each row opens the car, where the title is updated. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsKpi from '../../components/ds/DsKpi.vue';
import DsTable from '../../components/ds/DsTable.vue';
import DsTabs from '../../components/ds/DsTabs.vue';
import { formatDate } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { toneBadge } from '../inventory/inventory';
import { INBOUND_STATUS, OUTBOUND_STATUS, tagLeft, TITLE_TONE } from './titles';

interface Row {
  unit_id: string; stock_number: string; vin: string; model_year: number; make: string; model: string; unit_status: string;
  kind: 'inbound' | 'outbound'; title_status: string; problem_note: string | null; inbound_status: string | null;
  deal_id: string | null; deal_number: string | null; contract_date: string | null; buyer: string | null;
  tag_number: string | null; tag_expires: string | null; days_left: number | null; [k: string]: unknown;
}
interface Data { today: string; counts: { notInHand: number; buyersWaiting: number; noTag: number; tagsSoon: number; tagsExpired: number }; rows: Row[] }

const data = ref<Data | null>(null);
const error = ref('');
const tab = ref<'sold' | 'stock'>('sold');

async function load() {
  if (!dealershipId.value) return;
  error.value = '';
  try {
    data.value = await api<Data>('/api/titles', { dealershipId: dealershipId.value });
  } catch (err) {
    error.value = err instanceof ApiError && err.status === 403 ? "Your role doesn't include titles." : "Couldn't load titles.";
  }
}
watch(dealershipId, load, { immediate: true });

const rows = computed(() => data.value?.rows.filter((r) => r.kind === (tab.value === 'sold' ? 'outbound' : 'inbound')) ?? []);
const columns = computed(() => tab.value === 'sold'
  ? [{ key: 'stock_number', label: 'Stock #' }, { key: 'vehicle', label: 'Vehicle' }, { key: 'buyer', label: 'Buyer' },
    { key: 'contract_date', label: 'Sold' }, { key: 'title_status', label: "Buyer's title" }, { key: 'inbound', label: 'Our title' },
    { key: 'tag', label: 'Temp tag' }]
  : [{ key: 'stock_number', label: 'Stock #' }, { key: 'vehicle', label: 'Vehicle' }, { key: 'vin', label: 'VIN' },
    { key: 'title_status', label: 'Our title' }]);
const statusLabel = (r: Row) => (r.kind === 'inbound' ? INBOUND_STATUS : OUTBOUND_STATUS)[r.title_status as never] ?? r.title_status;
</script>

<template>
  <AppShell>
    <div class="vstack gap-4" style="max-width: 80rem">
      <div>
        <h1 class="h2 mb-1">Titles & tags</h1>
        <p class="fg-3 mb-0">Open title work. Open a car to update its title or issue a temp tag.</p>
      </div>
      <DsAlert v-if="error">{{ error }}</DsAlert>
      <template v-else-if="data">
        <div class="row g-4">
          <div class="col-12 sm:col-6 xl:col"><DsKpi label="Buyers waiting on a title" :value="data.counts.buyersWaiting" /></div>
          <div class="col-12 sm:col-6 xl:col"><DsKpi label="Sold without a temp tag" :value="data.counts.noTag" /></div>
          <div class="col-12 sm:col-6 xl:col"><DsKpi label="Tags running out (7 days)" :value="data.counts.tagsSoon" /></div>
          <div class="col-12 sm:col-6 xl:col"><DsKpi label="Tags expired" :value="data.counts.tagsExpired" /></div>
          <div class="col-12 sm:col-6 xl:col"><DsKpi label="Titles not in hand" :value="data.counts.notInHand" /></div>
        </div>
        <DsTabs v-model="tab" label="Title work" :tabs="{ sold: `Sold (${data.counts.buyersWaiting})`, stock: `In stock (${data.counts.notInHand})` }" />
        <DsCard>
          <DsTable :columns="columns" :rows="rows" row-key="unit_id"
                   :empty="tab === 'sold' ? 'Every sold car has its title done.' : 'Every car in stock has its title in hand.'">
            <template #cell-stock_number="{ row }"><RouterLink class="id" :to="{ name: 'inventory-unit', params: { id: row.unit_id } }">{{ row.stock_number }}</RouterLink></template>
            <template #cell-vehicle="{ row }"><span class="text-nowrap">{{ row.model_year }} {{ row.make }} {{ row.model }}</span></template>
            <template #cell-vin="{ row }"><span class="id">{{ row.vin }}</span></template>
            <template #cell-buyer="{ row }">
              <RouterLink v-if="row.deal_id" :to="{ name: 'deal', params: { id: row.deal_id } }">{{ row.buyer }}</RouterLink>
            </template>
            <template #cell-contract_date="{ row }"><span class="text-nowrap">{{ formatDate(row.contract_date) }}</span></template>
            <template #cell-title_status="{ row }">
              <DsBadge v-bind="toneBadge(TITLE_TONE[row.title_status] ?? 'neutral')">{{ statusLabel(row) }}</DsBadge>
              <div v-if="row.problem_note" class="small fg-danger">{{ row.problem_note }}</div>
            </template>
            <template #cell-inbound="{ row }">
              <DsBadge v-bind="toneBadge(TITLE_TONE[row.inbound_status ?? 'pending'] ?? 'neutral')">
                {{ INBOUND_STATUS[(row.inbound_status ?? 'pending') as keyof typeof INBOUND_STATUS] }}
              </DsBadge>
            </template>
            <template #cell-tag="{ row }">
              <template v-if="row.tag_number && row.days_left != null">
                <span class="id">{{ row.tag_number }}</span>
                <DsBadge class="ms-2" v-bind="toneBadge(tagLeft(row.days_left).tone)">{{ tagLeft(row.days_left).text }}</DsBadge>
              </template>
              <DsBadge v-else v-bind="toneBadge('warning')">No tag</DsBadge>
            </template>
          </DsTable>
        </DsCard>
      </template>
      <p v-else class="fg-3">Loading…</p>
    </div>
  </AppShell>
</template>
