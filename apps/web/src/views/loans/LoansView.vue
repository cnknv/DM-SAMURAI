<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Loans (BHPH): the most past due first. "Follow up today" is the collector's work list (a promise due, a broken
     promise, or past due and not called lately); "Past due" is the whole queue. "Mine" narrows either to my loans. -->
<script setup lang="ts">
import { ref, watch, computed } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatDate, formatMoment, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { vehicleName } from '../inventory/inventory';
import { showPhone } from '../customers/customer';
import { dpdTone, FOLLOW_UP, followUpTone, FREQUENCY, LOAN_STATUS, PROMISE_STATUS, promiseTone } from './loan';

interface Row {
  id: string; account_number: string; status: string; payment_amount: string; payment_frequency: string; next_due_date: string | null;
  days_past_due: number; principal_balance: string; fees_due: string; borrower_name: string; model_year: number; make: string; model: string;
  borrower_phone: string | null; past_due_amount: string; last_contact_at: string | null; promise: { amount: string; date: string; status: string } | null;
  follow_up: string | null; collector: string | null;
  [key: string]: unknown;
}
const FILTERS = {
  follow_up: 'Follow up today', past_due: 'Past due', active: 'Active', repossessed: 'Repossessed', charged_off: 'Charged off', paid_off: 'Paid off', closed: 'Closed', all: 'All',
} as const;
const QUEUES = ['follow_up', 'past_due'];
const ALL_COLUMNS = [
  { key: 'account_number', label: 'Loan' }, { key: 'borrower_name', label: 'Customer' }, { key: 'vehicle', label: 'Vehicle' },
  { key: 'payment', label: 'Payment', align: 'end' as const }, { key: 'next_due_date', label: 'Next due' }, { key: 'dpd', label: 'Days past due' },
  { key: 'principal_balance', label: 'Balance', align: 'end' as const },
];
const QUEUE_COLUMNS = [
  { key: 'account_number', label: 'Loan' }, { key: 'borrower_name', label: 'Customer' }, { key: 'borrower_phone', label: 'Phone' },
  { key: 'dpd', label: 'Days past due' }, { key: 'past_due_amount', label: 'To be current', align: 'end' as const },
  { key: 'last_contact_at', label: 'Last contact' }, { key: 'promise', label: 'Promise' }, { key: 'collector', label: 'Collector' },
];
const WORK_COLUMNS = [{ key: 'follow_up', label: 'Why' }, ...QUEUE_COLUMNS];

const route = useRoute();
const router = useRouter();
const status = computed(() => (typeof route.query.status === 'string' ? route.query.status : 'active'));
const search = ref(typeof route.query.q === 'string' ? route.query.q : '');
const mine = computed(() => route.query.mine === '1');
const columns = computed(() => (status.value === 'follow_up' ? WORK_COLUMNS : QUEUES.includes(status.value) ? QUEUE_COLUMNS : ALL_COLUMNS));
const rows = ref<Row[]>([]);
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
  if (mine.value) params.set('mine', '1');
  try {
    rows.value = await api<Row[]>(`/api/loans?${params}`, { dealershipId: dealershipId.value });
  } catch {
    error.value = "Couldn't load loans. Try again.";
  } finally {
    loading.value = false;
  }
}
watch(() => [route.query, dealershipId.value], load, { immediate: true });
</script>

<template>
  <AppShell>
    <h1 class="h2 mb-6">Loans</h1>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-4">
      <div class="d-flex flex-wrap gap-2" role="group" aria-label="Filter by status">
        <DsChip v-for="(text, key) in FILTERS" :key="key" :active="status === key" @click="router.replace({ query: { ...route.query, status: key === 'active' ? undefined : key } })">
          {{ text }}
        </DsChip>
        <DsChip :active="mine" @click="router.replace({ query: { ...route.query, mine: mine ? undefined : '1' } })">Mine</DsChip>
      </div>
      <DsSearch v-model="search" label="Search loans" placeholder="Loan #, customer, VIN" style="max-width: 320px" />
    </div>
    <DsAlert v-if="error">{{ error }}</DsAlert>
    <DsTable v-else :columns="columns" :rows="rows" row-key="id" :empty="loading ? 'Loading…' : status === 'follow_up' ? 'Nothing to follow up today.' : 'No loans here. A loan opens when a buy-here-pay-here deal is finalized.'">
      <template #cell-follow_up="{ row }"><DsBadge v-if="row.follow_up" v-bind="followUpTone(row.follow_up)">{{ FOLLOW_UP[row.follow_up] }}</DsBadge></template>
      <template #cell-collector="{ row }"><span class="text-nowrap">{{ row.collector ?? '' }}</span></template>
      <template #cell-account_number="{ row }"><RouterLink class="id" :to="{ name: 'loan', params: { id: row.id } }">{{ row.account_number }}</RouterLink></template>
      <template #cell-vehicle="{ row }"><span class="text-nowrap">{{ vehicleName(row) }}</span></template>
      <template #cell-payment="{ row }"><span class="text-nowrap">{{ formatMoney(row.payment_amount) }} <span class="fg-3 small">{{ FREQUENCY[row.payment_frequency] }}</span></span></template>
      <template #cell-next_due_date="{ row }">{{ formatDate(row.next_due_date) }}</template>
      <template #cell-dpd="{ row }">
        <DsBadge v-if="row.status === 'active'" v-bind="dpdTone(row.days_past_due, row.status)">{{ row.days_past_due ? `${row.days_past_due} days` : 'Current' }}</DsBadge>
        <DsBadge v-else v-bind="dpdTone(0, row.status)">{{ LOAN_STATUS[row.status] ?? row.status }}</DsBadge>
      </template>
      <template #cell-principal_balance="{ row }">{{ formatMoney(row.principal_balance) }}</template>
      <template #cell-borrower_phone="{ row }"><a v-if="row.borrower_phone" class="text-nowrap" :href="`tel:${row.borrower_phone}`">{{ showPhone(row.borrower_phone) }}</a></template>
      <template #cell-past_due_amount="{ row }">{{ formatMoney(row.past_due_amount) }}</template>
      <template #cell-last_contact_at="{ row }"><span class="text-nowrap">{{ row.last_contact_at ? formatMoment(row.last_contact_at) : 'Never' }}</span></template>
      <template #cell-promise="{ row }">
        <span v-if="row.promise" class="text-nowrap">
          {{ formatMoney(row.promise.amount) }} by {{ formatDate(row.promise.date) }}
          <DsBadge v-bind="promiseTone(row.promise.status)" class="ms-1">{{ PROMISE_STATUS[row.promise.status] }}</DsBadge>
        </span>
      </template>
    </DsTable>
  </AppShell>
</template>
