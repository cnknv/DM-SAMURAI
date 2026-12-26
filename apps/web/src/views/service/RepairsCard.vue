<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- The repair orders of one customer (their page) or one car (its inventory page: recon and repairs after the sale).
     Hidden for roles that don't see service (the repair order list answers 403). -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { api, ApiError } from '../../api';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatDate, formatMoney } from '../../format';
import { dealershipId } from '../../session';
import { toneBadge } from '../inventory/inventory';
import { RO_STATUS, RO_TONE } from './service';

const props = defineProps<{ customerId?: string; vehicleId?: string }>();

interface Row {
  id: string; ro_number: string; ro_type: string; status: string; opened_at: string; grand_total: string | null; customer_name: string | null;
  vehicle: string; [k: string]: unknown;
}
const data = ref<{ rows: Row[]; total: number } | null>(null);
const hidden = ref(false);
const error = ref('');

async function load() {
  if (!dealershipId.value || (!props.customerId && !props.vehicleId)) return;
  const params = new URLSearchParams({ status: 'all' });
  if (props.customerId) params.set('customerId', props.customerId);
  if (props.vehicleId) params.set('vehicleId', props.vehicleId);
  error.value = '';
  try {
    data.value = await api(`/api/service/ros?${params}`, { dealershipId: dealershipId.value });
  } catch (err) {
    if (err instanceof ApiError && err.status === 403) hidden.value = true;
    else error.value = "Couldn't load repairs.";
  }
}
watch(() => [props.customerId, props.vehicleId, dealershipId.value], load, { immediate: true });

const columns = computed(() => [
  { key: 'ro_number', label: 'RO #' }, { key: 'opened_at', label: 'Opened' },
  props.customerId ? { key: 'vehicle', label: 'Vehicle' } : { key: 'who', label: 'For' },
  { key: 'status', label: 'Status' }, { key: 'grand_total', label: 'Invoice', align: 'end' as const },
]);
</script>

<template>
  <DsCard v-if="!hidden" title="Repairs">
    <p v-if="error" class="fg-danger mb-0">{{ error }}</p>
    <template v-else>
      <DsTable :columns="columns" :rows="data?.rows ?? []" row-key="id" :empty="data ? 'No repairs yet.' : 'Loading…'">
        <template #cell-ro_number="{ row }"><RouterLink class="id" :to="{ name: 'service-ro', params: { id: row.id } }">{{ row.ro_number }}</RouterLink></template>
        <template #cell-opened_at="{ row }"><span class="text-nowrap">{{ formatDate(row.opened_at.slice(0, 10)) }}</span></template>
        <template #cell-vehicle="{ row }"><span class="text-nowrap">{{ row.vehicle }}</span></template>
        <template #cell-who="{ row }">{{ row.ro_type === 'internal' ? 'Recon (our car)' : row.customer_name }}</template>
        <template #cell-status="{ row }"><DsBadge v-bind="toneBadge(RO_TONE[row.status] ?? 'neutral')">{{ RO_STATUS[row.status] ?? row.status }}</DsBadge></template>
        <template #cell-grand_total="{ row }">{{ row.grand_total ? formatMoney(row.grand_total) : '' }}</template>
      </DsTable>
      <p v-if="data && data.total > data.rows.length" class="small fg-3 mt-3 mb-0">The newest {{ data.rows.length }} of {{ data.total }}.</p>
    </template>
  </DsCard>
</template>
