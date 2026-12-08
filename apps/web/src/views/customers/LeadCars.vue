<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- A person's "Interested in": the cars on their lead, plus adding another car from stock. -->
<script setup lang="ts">
import { computed, ref } from 'vue';
import { api } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatMoney } from '../../format';
import { dealershipId } from '../../session';
import { STATUS_LABELS, vehicleName, type InventoryRow } from '../inventory/inventory';

export interface Interest { id: string; stock_number: string; model_year: number; make: string; model: string; trim: string | null;
  list_price: string | null; status: string; added_at: string; deal_status: string | null; their_deal: boolean; [k: string]: unknown }
const props = defineProps<{ personId: string; cars: Interest[] }>();
const emit = defineEmits<{ changed: [] }>();
const adding = ref(false);
const stock = ref<InventoryRow[]>([]);
const pick = ref('');
const error = ref('');
const busy = ref(false);

// cars in stock that aren't on the list yet
const options = computed(() => Object.fromEntries(stock.value.filter((u) => !props.cars.some((c) => c.id === u.id))
  .map((u) => [u.id, `${vehicleName(u)} · #${u.stock_number}${u.list_price ? ` · ${formatMoney(u.list_price, true)}` : ''}`])));

async function startAdding() {
  adding.value = true;
  pick.value = '';
  try {
    // shortcut: the first 100 cars in stock; add a search when lots outgrow that
    stock.value = (await api<{ rows: InventoryRow[] }>('/api/inventory?pageSize=100', { dealershipId: dealershipId.value })).rows;
  } catch {
    error.value = "Couldn't load the cars.";
  }
}

async function call(path: string, body: object) {
  busy.value = true;
  error.value = '';
  try {
    await api(path, { dealershipId: dealershipId.value, body });
    adding.value = false;
    emit('changed');
  } catch {
    error.value = 'That didn\'t work. Try again.';
  } finally {
    busy.value = false;
  }
}
const add = () => pick.value && call(`/api/customers/${props.personId}/interests`, { inventoryUnitId: pick.value });
const remove = (unitId: string) => call(`/api/customers/${props.personId}/interests/${unitId}/delete`, {});

const columns = [
  { key: 'vehicle', label: 'Car' }, { key: 'list_price', label: 'Price', align: 'end' as const }, { key: 'status', label: 'Status' },
  { key: 'actions', label: '', align: 'end' as const },
];
</script>

<template>
  <DsCard title="Interested in">
    <div class="vstack gap-4">
      <DsTable :columns="columns" :rows="cars" row-key="id" empty="No cars yet.">
        <template #cell-vehicle="{ row }">
          <RouterLink :to="{ name: 'inventory-unit', params: { id: row.id } }">{{ vehicleName(row) }}</RouterLink>
          <span class="id fg-3"> #{{ row.stock_number }}</span>
        </template>
        <template #cell-list_price="{ row }">{{ row.list_price ? formatMoney(row.list_price, true) : '—' }}</template>
        <template #cell-status="{ row }">
          <DsBadge v-if="row.deal_status && !row.their_deal" theme="warning">{{ row.status === 'sold' ? 'Sold to someone else' : 'On a deal with someone else' }}</DsBadge>
          <DsBadge v-else-if="row.their_deal" theme="success">{{ row.status === 'sold' ? 'They bought it' : 'Their deal' }}</DsBadge>
          <DsBadge v-else>{{ STATUS_LABELS[row.status] ?? row.status }}</DsBadge>
        </template>
        <template #cell-actions="{ row }">
          <DsButton variant="text" theme="secondary" size="sm" :disabled="busy" :aria-label="`Remove ${vehicleName(row)}`" @click="remove(row.id)">Remove</DsButton>
        </template>
      </DsTable>

      <form v-if="adding" class="d-flex flex-wrap align-items-end gap-2" @submit.prevent="add">
        <div class="flex-grow-1" style="max-width: 32rem"><DsSelect v-model="pick" label="Car" placeholder="Pick a car in stock" :options="options" /></div>
        <DsButton type="submit" size="sm" :disabled="!pick" :loading="busy">Add</DsButton>
        <DsButton variant="text" theme="secondary" size="sm" @click="adding = false">Cancel</DsButton>
      </form>
      <div v-else><DsButton variant="outline" size="sm" icon="add" @click="startAdding">Add a car</DsButton></div>
      <DsAlert v-if="error">{{ error }}</DsAlert>
    </div>
  </DsCard>
</template>
