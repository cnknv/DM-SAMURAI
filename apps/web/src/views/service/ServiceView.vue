<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Service: the repair orders, newest first. Filters live in the URL, so Back returns to the same view. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsModal from '../../components/ds/DsModal.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatMoment, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, myRoles } from '../../session';
import { toneBadge } from '../inventory/inventory';
import { RO_STATUS, RO_TONE, type ServiceOptions } from './service';

interface Row {
  id: string; ro_number: string; ro_type: string; status: string; opened_at: string; promised_at: string | null; grand_total: string | null;
  customer_name: string | null; stock_number: string | null; vehicle: string; awaiting_approval: number; technicians: string | null;
  [key: string]: unknown;
}
const FILTERS = { mine: 'My jobs', active: 'Active', estimate: 'Estimates', open: 'In the shop', completed: 'Work done', invoiced: 'Unpaid', claims: 'Claims unpaid', closed: 'Closed', all: 'All' } as const;
const COLUMNS = [
  { key: 'ro_number', label: 'RO' }, { key: 'who', label: 'Customer' }, { key: 'vehicle', label: 'Vehicle' }, { key: 'technicians', label: 'Technician' },
  { key: 'status', label: 'Status' }, { key: 'promised_at', label: 'Promised' }, { key: 'grand_total', label: 'Invoice', align: 'end' as const },
];

const route = useRoute();
const router = useRouter();
const canWrite = computed(() => myRoles.value.some((r) => ['owner', 'manager', 'admin', 'office', 'service_advisor'].includes(r)));
const isTech = computed(() => myRoles.value.includes('technician'));
// technicians land on their own jobs; "My jobs" is only for them
const defaultStatus = computed(() => (isTech.value && !canWrite.value ? 'mine' : 'active'));
const status = computed(() => (typeof route.query.status === 'string' ? route.query.status : defaultStatus.value));
const filters = computed(() => Object.fromEntries(Object.entries(FILTERS).filter(([k]) => k !== 'mine' || isTech.value)));

interface Job {
  id: string; line_code: string; complaint: string | null; status: string; sold_hours: string | null; notes_done: boolean; ro_id: string; ro_number: string;
  ro_type: string; ro_status: string; promised_at: string | null; stock_number: string | null; vehicle: string; customer_name: string | null;
  [key: string]: unknown;
}
const JOB_COLUMNS = [
  { key: 'ro_number', label: 'RO' }, { key: 'job', label: 'Job' }, { key: 'vehicle', label: 'Vehicle' }, { key: 'who', label: 'Customer' },
  { key: 'status', label: 'Status' }, { key: 'notes', label: 'Cause & correction' }, { key: 'promised_at', label: 'Promised' },
];
const jobs = ref<Job[]>([]);
const page = computed(() => Math.max(1, Number(route.query.page) || 1));
const search = ref(typeof route.query.q === 'string' ? route.query.q : '');
const data = ref<{ rows: Row[]; total: number; pageSize: number } | null>(null);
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
  const params = new URLSearchParams({ status: status.value, page: String(page.value) });
  if (typeof route.query.q === 'string') params.set('q', route.query.q);
  try {
    if (status.value === 'mine') jobs.value = (await api<{ rows: Job[] }>('/api/service/my-jobs', { dealershipId: dealershipId.value })).rows;
    else data.value = await api(`/api/service/ros?${params}`, { dealershipId: dealershipId.value });
  } catch {
    error.value = "Couldn't load repair orders. Try again.";
  } finally {
    loading.value = false;
  }
}
watch(() => [route.query, dealershipId.value], load, { immediate: true });
const lastPage = computed(() => (data.value ? Math.max(1, Math.ceil(data.value.total / data.value.pageSize)) : 1));

// the shop's labor rates (owners and managers)
const options = ref<ServiceOptions | null>(null);
const ratesOpen = ref(false);
const rates = ref({ customer: '', internal: '' });
const rateErrors = ref<Record<string, string>>({});
watch(dealershipId, async (id) => {
  if (!id) return;
  options.value = await api<ServiceOptions>('/api/service/options', { dealershipId: id }).catch(() => null);
}, { immediate: true });
function openRates() {
  rates.value = { customer: options.value?.rates.customer ?? '', internal: options.value?.rates.internal ?? '' };
  rateErrors.value = {};
  ratesOpen.value = true;
}
async function saveRates() {
  try {
    options.value!.rates = await api('/api/service/rates', { dealershipId: dealershipId.value, body: rates.value });
    ratesOpen.value = false;
  } catch (err) {
    rateErrors.value = err instanceof ApiError ? Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message])) : { customer: "Couldn't save. Try again." };
  }
}
</script>

<template>
  <AppShell>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-6">
      <h1 class="h2 mb-0">Service</h1>
      <div class="d-flex flex-wrap gap-2">
        <DsButton v-if="options?.canSetRates" variant="outline" @click="openRates">
          Labor rates<template v-if="options.rates.customer"> · {{ formatMoney(options.rates.customer) }}/h</template>
        </DsButton>
        <DsButton v-if="canWrite" icon="add" @click="router.push({ name: 'service-add' })">New repair order</DsButton>
      </div>
    </div>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-4">
      <div class="d-flex flex-wrap gap-2" role="group" aria-label="Filter by status">
        <DsChip v-for="(text, key) in filters" :key="key" :active="status === key" @click="setQuery({ status: key === defaultStatus ? undefined : key })">{{ text }}</DsChip>
      </div>
      <DsSearch v-if="status !== 'mine'" v-model="search" label="Search repair orders" placeholder="RO #, customer, VIN, stock #" style="max-width: 320px" />
    </div>
    <DsAlert v-if="error">{{ error }}</DsAlert>
    <DsTable v-else-if="status === 'mine'" :columns="JOB_COLUMNS" :rows="jobs" row-key="id" :empty="loading ? 'Loading…' : 'No jobs for you right now. Jobs show here when an advisor assigns them to you.'">
      <template #cell-ro_number="{ row }"><RouterLink class="id" :to="{ name: 'service-ro', params: { id: row.ro_id } }">{{ row.ro_number }}</RouterLink></template>
      <template #cell-job="{ row }"><strong>{{ row.line_code }}.</strong> {{ row.complaint }}<span v-if="Number(row.sold_hours)" class="small fg-3"> · {{ row.sold_hours }} h</span></template>
      <template #cell-vehicle="{ row }"><span class="text-nowrap">{{ row.vehicle }}</span></template>
      <template #cell-who="{ row }">
        <span v-if="row.ro_type === 'internal'" class="text-nowrap">Lot car <span class="id">#{{ row.stock_number }}</span></span>
        <span v-else>{{ row.customer_name }}</span>
      </template>
      <template #cell-status="{ row }">
        <DsBadge v-bind="toneBadge(row.status === 'approved' ? 'success' : 'info')">{{ row.status === 'approved' ? 'Approved: do it' : 'Waiting for approval' }}</DsBadge>
      </template>
      <template #cell-notes="{ row }"><span :class="row.notes_done ? 'fg-3' : 'fg-danger'">{{ row.notes_done ? 'Written' : 'Not yet' }}</span></template>
      <template #cell-promised_at="{ row }"><span class="text-nowrap">{{ row.promised_at ? formatMoment(row.promised_at) : '' }}</span></template>
    </DsTable>
    <DsTable v-else :columns="COLUMNS" :rows="data?.rows ?? []" row-key="id" :empty="loading ? 'Loading…' : 'No repair orders here.'">
      <template #cell-ro_number="{ row }"><RouterLink class="id" :to="{ name: 'service-ro', params: { id: row.id } }">{{ row.ro_number }}</RouterLink></template>
      <template #cell-who="{ row }">
        <span v-if="row.ro_type === 'internal'" class="text-nowrap">Lot car <span class="id">#{{ row.stock_number }}</span></span>
        <span v-else>{{ row.customer_name }}</span>
      </template>
      <template #cell-vehicle="{ row }"><span class="text-nowrap">{{ row.vehicle }}</span></template>
      <template #cell-status="{ row }">
        <DsBadge v-bind="toneBadge(RO_TONE[row.status] ?? 'neutral')">{{ RO_STATUS[row.status] ?? row.status }}</DsBadge>
        <div v-if="row.awaiting_approval && ['estimate', 'open'].includes(row.status)" class="small fg-3">{{ row.awaiting_approval }} waiting for approval</div>
      </template>
      <template #cell-promised_at="{ row }"><span class="text-nowrap">{{ row.promised_at ? formatMoment(row.promised_at) : '' }}</span></template>
      <template #cell-grand_total="{ row }">{{ row.grand_total ? formatMoney(row.grand_total) : '' }}</template>
    </DsTable>
    <nav v-if="status !== 'mine' && data && data.total > data.pageSize" class="d-flex justify-content-end align-items-center gap-2 mt-4" aria-label="Pages">
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page <= 1" @click="setQuery({ page: String(page - 1) })">‹ Previous</DsButton>
      <span class="small fg-3">Page {{ page }} of {{ lastPage }}</span>
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page >= lastPage" @click="setQuery({ page: String(page + 1) })">Next ›</DsButton>
    </nav>

    <DsModal v-model="ratesOpen" title="Labor rates" size="sm">
      <form id="rates-form" class="vstack gap-3" @submit.prevent="saveRates">
        <DsMoney v-model="rates.customer" label="Customer rate, per hour" :error="rateErrors.customer" required />
        <DsMoney v-model="rates.internal" label="Internal rate, per hour" hint="What an hour of recon on a lot car adds to its cost." :error="rateErrors.internal" required />
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" data-bs-dismiss="dialog">Cancel</DsButton>
        <DsButton type="submit" form="rates-form">Save</DsButton>
      </template>
    </DsModal>
  </AppShell>
</template>
