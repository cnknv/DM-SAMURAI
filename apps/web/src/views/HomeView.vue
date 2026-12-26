<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRouter } from 'vue-router';
import { api, ApiError } from '../api';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsCard from '../components/ds/DsCard.vue';
import DsChart from '../components/ds/DsChart.vue';
import AppShell from '../layouts/AppShell.vue';
import { dealershipId, me, sellsCars } from '../session';
import { LEAD_SOURCES, LEAD_STATUS } from './customers/customer';
import { DEAL_STATUS } from './deals/deal';

interface Dealership { id: string; name: string; timezone: string; roles: string[] }
interface Monthly { months: { month: string; sold: number; frontGross: string | null }[]; showCost: boolean }

const router = useRouter();
const dealership = ref<Dealership | null>(null);
const problem = ref('');
const loading = ref(false);
const sales = ref<Monthly | null>(null);
interface Slice { key: string; n: number }
const pipeline = ref<{ days: number; leadStatus: Slice[]; leadSource: Slice[]; dealStatus: Slice[] } | null>(null);

watch(dealershipId, async (id) => {
  dealership.value = null;
  problem.value = '';
  if (!id) return;
  loading.value = true;
  try {
    dealership.value = await api<Dealership>('/api/dealership', { dealershipId: id });
    sales.value = null;
    pipeline.value = null;
    // a repair shop doesn't sell cars: no sales charts
    if (sellsCars.value) [sales.value, pipeline.value] = await Promise.all([
      api<Monthly>('/api/deals/monthly', { dealershipId: id }).catch(() => null),
      api<NonNullable<typeof pipeline.value>>('/api/deals/pipeline', { dealershipId: id }).catch(() => null),
    ]);
  } catch (err) {
    problem.value = err instanceof ApiError ? err.code : 'request_failed';
  } finally {
    loading.value = false;
  }
}, { immediate: true });


const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const monthLabel = (m: string) => `${MONTHS[Number(m.slice(5, 7)) - 1]} ${m.slice(2, 4)}`;
const totalSold = computed(() => sales.value?.months.reduce((n, m) => n + m.sold, 0) ?? 0);
const chartData = computed(() => {
  const m = sales.value?.months ?? [];
  return {
    labels: m.map((x) => monthLabel(x.month)),
    datasets: [
      { type: 'bar' as const, label: 'Cars sold', data: m.map((x) => x.sold), backgroundColor: '#DB2228', yAxisID: 'y', order: 2 },
      // display only: the chart needs numbers; whole dollars are plenty for a trend line
      ...(sales.value?.showCost ? [{ type: 'line' as const, label: 'Front gross', data: m.map((x) => Math.round(Number(x.frontGross))),
        borderColor: '#959D9A', backgroundColor: '#959D9A', yAxisID: 'gross', order: 1, tension: 0.25 }] : []),
    ],
  };
});
const chartOptions = computed(() => ({
  plugins: { legend: { display: !!sales.value?.showCost } },
  scales: {
    x: { grid: { display: false } },
    y: { beginAtZero: true, ticks: { precision: 0 }, title: { display: true, text: 'Cars sold' } },
    ...(sales.value?.showCost ? { gross: { position: 'right' as const, beginAtZero: true, grid: { display: false },
      ticks: { callback: (v: string | number) => `$${Number(v).toLocaleString('en-US')}` } } } : {}),
  },
}));
// Pies: each category keeps one colour whatever the counts (categorical palette, fixed order)
const PALETTE = ['#257de0', '#f47230', '#00b894', '#f2a600', '#ee7fac', '#008a17', '#6a4ce2', '#ec4647'];
const CAR_SITES = ['cars_com', 'cargurus', 'autotrader'];
function pie(title: string, slices: Slice[], order: string[], names: Record<string, string>, group: (k: string) => string = (k) => k) {
  const counts = new Map<string, number>();
  for (const s of slices) counts.set(group(s.key), (counts.get(group(s.key)) ?? 0) + s.n);
  const keys = order.filter((k) => counts.get(k));
  const total = keys.reduce((n, k) => n + counts.get(k)!, 0);
  return {
    title: `${title}: ${total}`, total,
    data: { labels: keys.map((k) => `${names[k] ?? k} (${counts.get(k)})`),
      datasets: [{ data: keys.map((k) => counts.get(k)!), backgroundColor: keys.map((k) => PALETTE[order.indexOf(k)]!) }] },
    label: `${title}, last 90 days: ${keys.map((k) => `${names[k] ?? k} ${counts.get(k)}`).join(', ') || 'none'}`,
  };
}
const pies = computed(() => {
  const p = pipeline.value;
  if (!p) return [];
  return [
    pie('Leads by status', p.leadStatus, ['new', 'contacted', 'appointment', 'shown', 'sold', 'lost'], LEAD_STATUS),
    pie('Leads by source', p.leadSource, ['walk_in', 'phone', 'website', 'facebook', 'car_sites', 'referral', 'other'],
      { ...LEAD_SOURCES, car_sites: 'Car sites' }, (k) => (CAR_SITES.includes(k) ? 'car_sites' : k)),
    pie('Deals by status', p.dealStatus, ['quote', 'contracted', 'finalized', 'cancelled'],
      { ...DEAL_STATUS, cancelled: 'Cancelled / unwound' }, (k) => (k === 'unwound' ? 'cancelled' : k === 'funded' || k === 'pending' ? 'finalized' : k)),
  ];
});
const pieOptions = { plugins: { legend: { position: 'bottom' as const } } };
const chartLabel = computed(() => `Cars sold per month, last 12 months: ${(sales.value?.months ?? []).map((m) => `${monthLabel(m.month)} ${m.sold}`).join(', ')}`);
</script>

<template>
  <AppShell>
    <div class="vstack gap-4" style="max-width: 56rem">
      <h1 class="h2 mb-2">Hello, {{ me?.user.name }}</h1>

      <DsAlert v-if="!me?.dealerships.length" theme="warning">
        Your account isn't linked to a rooftop yet. Ask the owner to give you a role.
      </DsAlert>

      <template v-else>
        <DsAlert v-if="problem === 'two_factor_required'" theme="warning">
          Your role here needs two-factor sign-in before you can open this rooftop's data.
          <div class="mt-3"><DsButton @click="router.push({ name: 'two-factor' })">Set up two-factor</DsButton></div>
        </DsAlert>
        <DsAlert v-else-if="problem">Couldn't open this rooftop ({{ problem }}).</DsAlert>

        <p v-if="loading" class="fg-3">Loading…</p>

        <DsCard v-if="sales" :title="`Sales, last 12 months: ${totalSold} cars`">
          <DsChart :data="chartData" :options="chartOptions" :label="chartLabel" />
        </DsCard>

        <div v-if="pies.length" class="row g-4">
          <div v-for="p in pies" :key="p.title" class="col-12 md:col-4">
            <DsCard :title="p.title" class="h-100">
              <DsChart v-if="p.total" type="pie" :data="p.data" :options="pieOptions" :label="p.label" height="18rem" />
              <p v-else class="fg-3 mb-0">Nothing in the last 90 days.</p>
            </DsCard>
          </div>
        </div>

        <DsCard v-if="dealership">
          <dl class="d-flex flex-wrap column-gap-6 row-gap-2 small mb-0">
            <div class="d-flex gap-2"><dt class="fw-normal fg-3">Your role</dt><dd class="mb-0">{{ dealership.roles.join(', ') }}</dd></div>
            <div class="d-flex gap-2"><dt class="fw-normal fg-3">Time zone</dt><dd class="mb-0">{{ dealership.timezone }}</dd></div>
            <div class="d-flex gap-2"><dt class="fw-normal fg-3">Two-factor sign-in</dt><dd class="mb-0">{{ me.user.twoFactorEnabled ? 'On' : 'Off' }}</dd></div>
          </dl>
        </DsCard>
      </template>

    </div>
  </AppShell>
</template>
