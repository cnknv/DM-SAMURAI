<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Reports by date range: car sales and gross, the shop (sales and technician hours), and the loan portfolio. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsKpi from '../../components/ds/DsKpi.vue';
import DsTable from '../../components/ds/DsTable.vue';
import DsTabs from '../../components/ds/DsTabs.vue';
import { formatDate, formatInt, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, hasService, sellsCars } from '../../session';
import { DEAL_TYPES } from '../deals/deal';
import { PAY_TYPE } from '../service/service';

interface Sales {
  totals: { deals: number; price: string; front: string; back: string };
  deals: { id: string; date: string; dealNumber: string; stockNumber: string; vehicle: string; buyer: string; dealType: string;
    salesperson: string | null; price: string; frontGross: string; backGross: string }[];
}
interface Service {
  types: { roType: string; ros: number; labor: string; parts: string; other: string; tax: string; total: string }[];
  technicians: { name: string; jobs: number; hours: string }[];
  payTypes: { payType: string; jobs: number; labor: string; hours: string }[];
}
interface Loans {
  portfolio: { active: number; principal: string; interest: string; fees: string; over30: number };
  buckets: { key: string; n: number; balance: string }[];
  collected: { payments: number; principal: string; interest: string; fees: string };
  newLoans: { count: number; principal: string };
  chargeOffs: { count: number; amount: string };
}

// presets use the browser's calendar; a range can be typed for anything else
const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const now = new Date();
const PRESETS = {
  this_month: ['This month', iso(new Date(now.getFullYear(), now.getMonth(), 1)), iso(now)],
  last_month: ['Last month', iso(new Date(now.getFullYear(), now.getMonth() - 1, 1)), iso(new Date(now.getFullYear(), now.getMonth(), 0))],
  this_year: ['This year', iso(new Date(now.getFullYear(), 0, 1)), iso(now)],
  last_year: ['Last year', iso(new Date(now.getFullYear() - 1, 0, 1)), iso(new Date(now.getFullYear() - 1, 11, 31))],
} as const;
const from = ref<string>(PRESETS.this_month[1]);
const to = ref<string>(PRESETS.this_month[2]);
const preset = computed(() => Object.entries(PRESETS).find(([, p]) => p[1] === from.value && p[2] === to.value)?.[0]);
function pick(key: keyof typeof PRESETS) { [, from.value, to.value] = PRESETS[key]; }

const tabs = computed(() => ({
  ...(sellsCars.value ? { sales: 'Car sales' } : {}),
  ...(hasService.value ? { service: 'Service' } : {}),
  ...(sellsCars.value ? { loans: 'Loans' } : {}),
}) as Record<'sales' | 'service' | 'loans', string>);
const tab = ref<'sales' | 'service' | 'loans'>(sellsCars.value ? 'sales' : 'service');

const sales = ref<Sales | null>(null);
const service = ref<Service | null>(null);
const loans = ref<Loans | null>(null);
const problem = ref('');
const loading = ref(false);

watch([dealershipId, from, to, tab], async () => {
  problem.value = '';
  if (!dealershipId.value || !from.value || !to.value) return;
  if (from.value > to.value) { problem.value = 'The start date is after the end date.'; return; }
  loading.value = true;
  const q = `?from=${from.value}&to=${to.value}`;
  try {
    if (tab.value === 'sales') sales.value = await api<Sales>(`/api/reports/sales${q}`, { dealershipId: dealershipId.value });
    if (tab.value === 'service') service.value = await api<Service>(`/api/reports/service${q}`, { dealershipId: dealershipId.value });
    if (tab.value === 'loans') loans.value = await api<Loans>(`/api/reports/loans${q}`, { dealershipId: dealershipId.value });
  } catch (err) {
    problem.value = err instanceof ApiError && err.code === 'not_allowed' ? 'Reports are for owners, managers and the office.' : "Couldn't load the report.";
  } finally {
    loading.value = false;
  }
}, { immediate: true });

const RO_TYPE: Record<string, string> = { customer: 'Customer', internal: 'Internal (lot cars)', warranty: 'Warranty' };
const BUCKET_NAMES: Record<string, string> = { current: 'Current', '1_30': '1–30 days', '31_60': '31–60 days', '61_90': '61–90 days', '90_plus': 'Over 90 days' };
const SALES_COLUMNS = [
  { key: 'date', label: 'Date' }, { key: 'dealNumber', label: 'Deal' }, { key: 'stockNumber', label: 'Stock #' },
  { key: 'vehicle', label: 'Vehicle' }, { key: 'buyer', label: 'Buyer' }, { key: 'dealType', label: 'Type' },
  { key: 'salesperson', label: 'Salesperson' }, { key: 'price', label: 'Price', align: 'end' as const },
  { key: 'frontGross', label: 'Front gross', align: 'end' as const }, { key: 'backGross', label: 'Back gross', align: 'end' as const },
];
// per salesperson, from the deal rows (counts only; gross totals come from the API)
const bySalesperson = computed(() => {
  const m = new Map<string, number>();
  for (const d of sales.value?.deals ?? []) m.set(d.salesperson ?? 'No salesperson', (m.get(d.salesperson ?? 'No salesperson') ?? 0) + 1);
  return [...m].map(([name, n]) => ({ name, n })).sort((a, b) => b.n - a.n);
});
const roTotal = (k: 'ros') => (service.value?.types ?? []).reduce((n, t) => n + t[k], 0);
</script>

<template>
  <AppShell>
    <div class="vstack gap-4" style="max-width: 80rem">
      <h1 class="h2 mb-0">Reports</h1>

      <div class="d-flex flex-wrap align-items-end gap-4">
        <div class="d-flex flex-wrap gap-2" role="group" aria-label="Date range">
          <DsChip v-for="(p, key) in PRESETS" :key="key" :active="preset === key" @click="pick(key)">{{ p[0] }}</DsChip>
        </div>
        <div class="d-flex gap-3">
          <DsDate v-model="from" label="From" :max="to" />
          <DsDate v-model="to" label="To" :min="from" />
        </div>
      </div>

      <DsTabs v-model="tab" :tabs="tabs" label="Report">
        <DsAlert v-if="problem">{{ problem }}</DsAlert>
        <p v-else-if="loading" class="fg-3">Loading…</p>

        <div v-else-if="tab === 'sales' && sales" class="vstack gap-4">
          <div class="row g-4">
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Cars sold" :value="formatInt(sales.totals.deals)" /></div>
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Sales" :value="formatMoney(sales.totals.price, true)" /></div>
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Front gross" :value="formatMoney(sales.totals.front, true)" /></div>
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Back gross" :value="formatMoney(sales.totals.back, true)" /></div>
          </div>
          <DsCard title="Cars sold by salesperson" cut>
            <DsTable :columns="[{ key: 'name', label: 'Salesperson' }, { key: 'n', label: 'Cars sold', align: 'end' }]"
              :rows="bySalesperson" row-key="name" empty="No cars sold in these dates." />
          </DsCard>
          <DsCard :title="`Deals finalized ${formatDate(from)} – ${formatDate(to)}`" cut class="one-line">
            <DsTable :columns="SALES_COLUMNS" :rows="sales.deals" row-key="id" empty="No cars sold in these dates.">
              <template #cell-date="{ row }">{{ formatDate(row.date) }}</template>
              <template #cell-dealNumber="{ row }"><RouterLink :to="{ name: 'deal', params: { id: row.id } }">{{ row.dealNumber }}</RouterLink></template>
              <template #cell-dealType="{ row }">{{ DEAL_TYPES[row.dealType] ?? row.dealType }}</template>
              <template #cell-price="{ row }">{{ formatMoney(row.price) }}</template>
              <template #cell-frontGross="{ row }">{{ formatMoney(row.frontGross) }}</template>
              <template #cell-backGross="{ row }">{{ formatMoney(row.backGross) }}</template>
            </DsTable>
          </DsCard>
        </div>

        <div v-else-if="tab === 'service' && service" class="vstack gap-4">
          <DsCard title="Repair orders invoiced" cut>
            <DsTable :columns="[{ key: 'roType', label: 'Type' }, { key: 'ros', label: 'ROs', align: 'end' }, { key: 'labor', label: 'Labor', align: 'end' },
              { key: 'parts', label: 'Parts', align: 'end' }, { key: 'other', label: 'Sublet and fees', align: 'end' }, { key: 'tax', label: 'Tax', align: 'end' },
              { key: 'total', label: 'Total', align: 'end' }]" :rows="service.types" row-key="roType" empty="No repair orders invoiced in these dates.">
              <template #cell-roType="{ row }">{{ RO_TYPE[row.roType] ?? row.roType }}</template>
              <template #cell-labor="{ row }">{{ formatMoney(row.labor) }}</template>
              <template #cell-parts="{ row }">{{ formatMoney(row.parts) }}</template>
              <template #cell-other="{ row }">{{ formatMoney(row.other) }}</template>
              <template #cell-tax="{ row }">{{ formatMoney(row.tax) }}</template>
              <template #cell-total="{ row }">{{ formatMoney(row.total) }}</template>
            </DsTable>
            <p v-if="service.types.length" class="small fg-3 mb-0 p-3">{{ formatInt(roTotal('ros')) }} repair orders. Internal ROs are lot-car recon, at the shop's internal rate.</p>
          </DsCard>
          <div class="row g-4">
            <div class="col-12 lg:col-6">
              <DsCard title="Technicians" cut class="h-100">
                <DsTable :columns="[{ key: 'name', label: 'Technician' }, { key: 'jobs', label: 'Jobs', align: 'end' }, { key: 'hours', label: 'Flagged hours', align: 'end' }]"
                  :rows="service.technicians" row-key="name" empty="No technician hours in these dates." />
              </DsCard>
            </div>
            <div class="col-12 lg:col-6">
              <DsCard title="Labor by pay type" cut class="h-100">
                <DsTable :columns="[{ key: 'payType', label: 'Pay type' }, { key: 'jobs', label: 'Jobs', align: 'end' }, { key: 'hours', label: 'Flagged hours', align: 'end' },
                  { key: 'labor', label: 'Labor sale', align: 'end' }]" :rows="service.payTypes" row-key="payType" empty="No finished jobs in these dates.">
                  <template #cell-payType="{ row }">{{ PAY_TYPE[row.payType as keyof typeof PAY_TYPE] ?? row.payType }}</template>
                  <template #cell-labor="{ row }">{{ formatMoney(row.labor) }}</template>
                </DsTable>
              </DsCard>
            </div>
          </div>
        </div>

        <div v-else-if="tab === 'loans' && loans" class="vstack gap-4">
          <h2 class="h5 mb-0">Collected {{ formatDate(from) }} – {{ formatDate(to) }}</h2>
          <div class="row g-4">
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Payments" :value="formatInt(loans.collected.payments)" /></div>
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Principal" :value="formatMoney(loans.collected.principal, true)" /></div>
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Interest" :value="formatMoney(loans.collected.interest, true)" /></div>
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Fees" :value="formatMoney(loans.collected.fees, true)" /></div>
            <div class="col-12 sm:col-6 xl:col-3">
              <DsKpi label="New loans" :value="formatInt(loans.newLoans.count)"><small>{{ formatMoney(loans.newLoans.principal, true) }} financed</small></DsKpi>
            </div>
            <div class="col-12 sm:col-6 xl:col-3">
              <DsKpi label="Charged off" :value="formatInt(loans.chargeOffs.count)"><small>{{ formatMoney(loans.chargeOffs.amount, true) }}</small></DsKpi>
            </div>
          </div>
          <h2 class="h5 mb-0 mt-3">Portfolio today</h2>
          <div class="row g-4">
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Active loans" :value="formatInt(loans.portfolio.active)" /></div>
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Principal owed" :value="formatMoney(loans.portfolio.principal, true)" /></div>
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Interest due" :value="formatMoney(loans.portfolio.interest, true)">
              <small>fees {{ formatMoney(loans.portfolio.fees, true) }}</small></DsKpi></div>
            <div class="col-12 sm:col-6 xl:col-3"><DsKpi label="Over 30 days late" :value="formatInt(loans.portfolio.over30)" /></div>
          </div>
          <DsCard title="By days past due" cut>
            <DsTable :columns="[{ key: 'key', label: 'Days past due' }, { key: 'n', label: 'Loans', align: 'end' }, { key: 'balance', label: 'Principal owed', align: 'end' }]"
              :rows="loans.buckets" row-key="key">
              <template #cell-key="{ row }">{{ BUCKET_NAMES[row.key] }}</template>
              <template #cell-balance="{ row }">{{ formatMoney(row.balance) }}</template>
            </DsTable>
          </DsCard>
        </div>
      </DsTabs>
    </div>
  </AppShell>
</template>

<style scoped>
/* a wide list: keep each cell on one line and let the table scroll sideways */
.one-line :deep(td) { white-space: nowrap; }
</style>
