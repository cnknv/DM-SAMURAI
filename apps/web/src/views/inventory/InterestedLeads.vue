<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- A car's "Interested leads": the people interested in it, plus adding someone (an existing person, or a new lead). -->
<script setup lang="ts">
import { ref, watch } from 'vue';
import { useRouter } from 'vue-router';
import { api } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatDate, formatMoment } from '../../format';
import { dealershipId } from '../../session';
import { LEAD_STATUS, showPhone, type CustomerListRow } from '../customers/customer';

const props = defineProps<{ unitId: string }>();
const router = useRouter();
interface Row { id: string; display_name: string; phone: string | null; email: string | null; is_customer: boolean;
  lead_status: string; appointment_at: string | null; added_at: string; deal_status: string | null; [k: string]: unknown }
const rows = ref<Row[]>([]);
const error = ref('');
const adding = ref(false);
const search = ref('');
const matches = ref<CustomerListRow[]>([]);
const busy = ref(false);

async function load() {
  try {
    rows.value = (await api<{ rows: Row[] }>(`/api/inventory/${props.unitId}/interested`, { dealershipId: dealershipId.value })).rows;
  } catch {
    error.value = "Couldn't load the interested leads.";
  }
}
watch(() => props.unitId, load, { immediate: true });

let timer: ReturnType<typeof setTimeout> | undefined;
watch(search, (q) => {
  clearTimeout(timer);
  if (q.trim().length < 2) {
    matches.value = [];
    return;
  }
  timer = setTimeout(async () => {
    const res = await api<{ rows: CustomerListRow[] }>(`/api/customers?pageSize=8&q=${encodeURIComponent(q.trim())}`, { dealershipId: dealershipId.value });
    matches.value = res.rows;
  }, 250);
});

async function add(personId: string) {
  busy.value = true;
  error.value = '';
  try {
    await api(`/api/customers/${personId}/interests`, { dealershipId: dealershipId.value, body: { inventoryUnitId: props.unitId } });
    adding.value = false;
    search.value = '';
    await load();
  } catch {
    error.value = "Couldn't add them. Try again.";
  } finally {
    busy.value = false;
  }
}

async function remove(personId: string) {
  error.value = '';
  try {
    await api(`/api/customers/${personId}/interests/${props.unitId}/delete`, { dealershipId: dealershipId.value, body: {} });
    await load();
  } catch {
    error.value = "Couldn't remove them. Try again.";
  }
}

const columns = [
  { key: 'display_name', label: 'Name' }, { key: 'phone', label: 'Phone' }, { key: 'lead_status', label: 'Status' },
  { key: 'appointment_at', label: 'Visit' }, { key: 'added_at', label: 'Added' }, { key: 'actions', label: '', align: 'end' as const },
];
</script>

<template>
  <DsCard title="Interested leads">
    <div class="vstack gap-4">
      <DsTable :columns="columns" :rows="rows" row-key="id" empty="Nobody yet.">
        <template #cell-display_name="{ row }">
          <RouterLink :to="{ name: row.is_customer ? 'customer' : 'lead', params: { id: row.id } }">{{ row.display_name }}</RouterLink>
        </template>
        <template #cell-phone="{ row }"><span class="text-nowrap">{{ showPhone(row.phone) }}</span></template>
        <template #cell-lead_status="{ row }">
          <DsBadge v-if="row.deal_status" theme="success">{{ row.deal_status === 'finalized' ? 'Bought it' : 'On the deal' }}</DsBadge>
          <DsBadge v-else :theme="row.is_customer ? 'success' : 'info'">{{ row.is_customer ? 'Customer' : LEAD_STATUS[row.lead_status] ?? row.lead_status }}</DsBadge>
        </template>
        <template #cell-appointment_at="{ row }"><span class="text-nowrap">{{ row.lead_status === 'appointment' ? formatMoment(row.appointment_at) : '' }}</span></template>
        <template #cell-added_at="{ row }">{{ formatDate(row.added_at.slice(0, 10)) }}</template>
        <template #cell-actions="{ row }">
          <DsButton variant="text" theme="secondary" size="sm" :aria-label="`Remove ${row.display_name}`" @click="remove(row.id)">Remove</DsButton>
        </template>
      </DsTable>

      <div v-if="adding" class="vstack gap-2">
        <div style="max-width: 360px"><DsSearch v-model="search" label="Find the person" placeholder="Name, phone or email" /></div>
        <ul v-if="matches.length" class="list-unstyled vstack gap-1 mb-0">
          <li v-for="m in matches" :key="m.id">
            <DsButton variant="text" theme="secondary" :disabled="busy" @click="add(m.id)">
              {{ m.display_name }} <span class="fg-3 fw-normal">{{ [showPhone(m.phone), m.email].filter(Boolean).join(' · ') }}</span>
            </DsButton>
          </li>
        </ul>
        <p v-else-if="search.trim().length >= 2" class="small fg-3 mb-0">Nobody matches.</p>
      </div>
      <DsAlert v-if="error">{{ error }}</DsAlert>
      <div class="d-flex flex-wrap gap-2">
        <DsButton v-if="!adding" variant="outline" size="sm" icon="add" @click="adding = true">Add a lead</DsButton>
        <DsButton v-else variant="text" theme="secondary" size="sm" @click="adding = false; search = ''">Cancel</DsButton>
        <DsButton variant="text" size="sm" @click="router.push({ name: 'lead-add', query: { unit: unitId } })">New lead for this car</DsButton>
      </div>
    </div>
  </DsCard>
</template>
