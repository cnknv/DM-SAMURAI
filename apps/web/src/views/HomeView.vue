<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import type { ChartOptions, TooltipItem } from 'chart.js';
import { computed, ref, watch } from 'vue';
import { useRouter } from 'vue-router';
import { api, ApiError } from '../api';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsCard from '../components/ds/DsCard.vue';
import DsChart from '../components/ds/DsChart.vue';
import DsKpi from '../components/ds/DsKpi.vue';
import { formatDate, formatInt, formatMoney } from '../format';
import AppShell from '../layouts/AppShell.vue';
import { dealershipId, hasService, me, sellsCars } from '../session';
import { LEAD_SOURCES, LEAD_STATUS } from './customers/customer';
import { DEAL_STATUS } from './deals/deal';

interface Dealership { id: string; name: string; timezone: string; roles: string[] }
interface Monthly { months: { month: string; sold: number; frontGross: string | null }[]; showCost: boolean }
interface Slice { key: string; n: number }
type Pair<T> = { now: T; prev: T } | null;
interface Home {
  today: string; prevFrom: string; prevTo: string;
  kpis: { carsSold: Pair<number>; frontGross: Pair<string>; serviceSales: Pair<string>; collected: Pair<string>;
    pastDue: { count: number; balance: string } | null };
  service: { month: string; labor: string; parts: string; other: string; hours: string }[] | null;
  loans: { buckets: { key: string; n: number; balance: string }[]; months: { month: string; collected: string }[] } | null;
}

const router = useRouter();
const dealership = ref<Dealership | null>(null);
const problem = ref('');
const loading = ref(false);
const sales = ref<Monthly | null>(null);
const pipeline = ref<{ days: number; leadStatus: Slice[]; leadSource: Slice[]; dealStatus: Slice[] } | null>(null);
const home = ref<Home | null>(null);

watch(dealershipId, async (id) => {
  dealership.value = null;
  problem.value = '';
  if (!id) return;
  loading.value = true;
  try {
    dealership.value = await api<Dealership>('/api/dealership', { dealershipId: id });
    sales.value = null;
    pipeline.value = null;
    home.value = null;
    // a repair shop doesn't sell cars: no sales charts
    [home.value, sales.value, pipeline.value] = await Promise.all([
      api<Home>('/api/reports/home', { dealershipId: id }).catch(() => null),
      sellsCars.value ? api<Monthly>('/api/deals/monthly', { dealershipId: id }).catch(() => null) : null,
      sellsCars.value ? api<NonNullable<typeof pipeline.value>>('/api/deals/pipeline', { dealershipId: id }).catch(() => null) : null,
    ]);
  } catch (err) {
    problem.value = err instanceof ApiError ? err.code : 'request_failed';
  } finally {
    loading.value = false;
  }
}, { immediate: true });

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const monthLabel = (m: string) => `${MONTHS[Number(m.slice(5, 7)) - 1]} ${m.slice(2, 4)}`;
// display only: charts need numbers, and whole dollars are plenty for a bar
const dollars = (v: string | null | undefined) => Math.round(Number(v ?? 0));
const money0 = (n: number) => formatMoney(String(n), true);

// colours: one brand red for single-series charts; a fixed categorical order for stacked parts
const RED = '#DB2228';
const SERIES = ['#257de0', '#f47230', '#00b894'];
// days past due: neutral for current, then deeper red as loans fall further behind
const DPD = ['#959D9A', '#f2a600', '#f47230', '#ec4647', '#a3161b'];
const BAR = { borderRadius: 4, maxBarThickness: 28 };

const tooltipMoney = { callbacks: { label: (c: TooltipItem<'bar'>) =>
  `${c.dataset.label ? `${c.dataset.label}: ` : ''}${money0(c.parsed.y ?? 0)}` } };
const moneyAxis = { beginAtZero: true, ticks: { callback: (v: string | number) => money0(Number(v)) } };
const countAxis = { beginAtZero: true, ticks: { precision: 0 } };
const noLegend = { legend: { display: false } };

// ---------- headline numbers
const k = computed(() => home.value?.kpis);
const sinceLabel = computed(() => home.value ? `${formatDate(home.value.prevFrom)} – ${formatDate(home.value.prevTo)}` : '');

// ---------- sales
const months = computed(() => sales.value?.months ?? []);
const totalSold = computed(() => months.value.reduce((n, m) => n + m.sold, 0));
const soldChart = computed(() => ({
  labels: months.value.map((x) => monthLabel(x.month)),
  datasets: [{ label: 'Cars sold', data: months.value.map((x) => x.sold), backgroundColor: RED, ...BAR }],
}));
const grossChart = computed(() => ({
  labels: months.value.map((x) => monthLabel(x.month)),
  datasets: [{ label: 'Front gross', data: months.value.map((x) => dollars(x.frontGross)), backgroundColor: RED, ...BAR }],
}));
const soldOptions: ChartOptions<'bar'> = { plugins: noLegend, scales: { x: { grid: { display: false } }, y: countAxis } };
const grossOptions: ChartOptions<'bar'> = { plugins: { ...noLegend, tooltip: tooltipMoney }, scales: { x: { grid: { display: false } }, y: moneyAxis } };

// lead and deal counts: horizontal bars in a fixed order, so they're easy to compare
const CAR_SITES = ['cars_com', 'cargurus', 'autotrader'];
function hbar(title: string, slices: Slice[], order: string[], names: Record<string, string>, group: (k: string) => string = (k) => k) {
  const counts = new Map<string, number>();
  for (const s of slices) counts.set(group(s.key), (counts.get(group(s.key)) ?? 0) + s.n);
  const keys = order.filter((k) => counts.get(k));
  const total = keys.reduce((n, k) => n + counts.get(k)!, 0);
  return {
    title: `${title}: ${total}`, total, height: `${Math.max(8, keys.length * 2.25 + 3)}rem`,
    data: { labels: keys.map((k) => names[k] ?? k), datasets: [{ label: title, data: keys.map((k) => counts.get(k)!), backgroundColor: RED, ...BAR }] },
    label: `${title}, last 90 days: ${keys.map((k) => `${names[k] ?? k} ${counts.get(k)}`).join(', ') || 'none'}`,
  };
}
const funnels = computed(() => {
  const p = pipeline.value;
  if (!p) return [];
  return [
    hbar('Leads by status', p.leadStatus, ['new', 'contacted', 'appointment', 'shown', 'sold', 'lost'], LEAD_STATUS),
    hbar('Leads by source', p.leadSource, ['walk_in', 'phone', 'website', 'facebook', 'car_sites', 'referral', 'other'],
      { ...LEAD_SOURCES, car_sites: 'Car sites' }, (k) => (CAR_SITES.includes(k) ? 'car_sites' : k)),
    hbar('Deals by status', p.dealStatus, ['quote', 'contracted', 'finalized', 'cancelled'],
      { ...DEAL_STATUS, cancelled: 'Cancelled / unwound' }, (k) => (k === 'unwound' ? 'cancelled' : k === 'funded' || k === 'pending' ? 'finalized' : k)),
  ];
});
const hbarOptions: ChartOptions<'bar'> = { indexAxis: 'y' as const, plugins: noLegend, scales: { x: countAxis, y: { grid: { display: false } } } };

// ---------- service
const svc = computed(() => home.value?.service ?? null);
const serviceChart = computed(() => ({
  labels: (svc.value ?? []).map((m) => monthLabel(m.month)),
  datasets: (['labor', 'parts', 'other'] as const).map((key, i) => ({
    label: { labor: 'Labor', parts: 'Parts', other: 'Sublet and fees' }[key],
    data: (svc.value ?? []).map((m) => dollars(m[key])), backgroundColor: SERIES[i], maxBarThickness: 28,
  })),
}));
const serviceOptions: ChartOptions<'bar'> = {
  plugins: { legend: { position: 'bottom' as const }, tooltip: tooltipMoney },
  scales: { x: { stacked: true, grid: { display: false } }, y: { ...moneyAxis, stacked: true } },
};
const hoursChart = computed(() => ({
  labels: (svc.value ?? []).map((m) => monthLabel(m.month)),
  // hours: one decimal is all a bar can show
  datasets: [{ label: 'Flagged hours', data: (svc.value ?? []).map((m) => Math.round(Number(m.hours) * 10) / 10), backgroundColor: RED, ...BAR }],
}));
const hoursOptions: ChartOptions<'bar'> = { plugins: noLegend, scales: { x: { grid: { display: false } }, y: { beginAtZero: true } } };

// ---------- loans
const loans = computed(() => home.value?.loans ?? null);
const BUCKET_NAMES: Record<string, string> = { current: 'Current', '1_30': '1–30 days', '31_60': '31–60 days', '61_90': '61–90 days', '90_plus': 'Over 90 days' };
const agingChart = computed(() => ({
  labels: (loans.value?.buckets ?? []).map((b) => `${BUCKET_NAMES[b.key]} (${b.n})`),
  datasets: [{ label: 'Principal owed', data: (loans.value?.buckets ?? []).map((b) => dollars(b.balance)), backgroundColor: DPD, ...BAR }],
}));
const agingOptions: ChartOptions<'bar'> = {
  indexAxis: 'y' as const,
  plugins: { ...noLegend, tooltip: { callbacks: { label: (c: TooltipItem<'bar'>) => `Principal owed: ${money0(c.parsed.x ?? 0)}` } } },
  scales: { x: moneyAxis, y: { grid: { display: false } } },
};
const collectedChart = computed(() => ({
  labels: (loans.value?.months ?? []).map((m) => monthLabel(m.month)),
  datasets: [{ label: 'Collected', data: (loans.value?.months ?? []).map((m) => dollars(m.collected)), backgroundColor: RED, ...BAR }],
}));
const hasLoans = computed(() => !!loans.value && (loans.value.buckets.some((b) => b.n) || loans.value.months.some((m) => m.collected !== '0' && m.collected !== '0.00')));

// screen-reader text for each chart
const list = <T,>(rows: T[], f: (r: T) => string) => rows.map(f).join(', ') || 'none';
const labels = computed(() => ({
  sold: `Cars sold per month, last 12 months: ${list(months.value, (m) => `${monthLabel(m.month)} ${m.sold}`)}`,
  gross: `Front gross per month, last 12 months: ${list(months.value, (m) => `${monthLabel(m.month)} ${formatMoney(m.frontGross, true)}`)}`,
  service: `Customer service sales per month, last 12 months: ${list(svc.value ?? [], (m) => `${monthLabel(m.month)} labor ${formatMoney(m.labor, true)}, parts ${formatMoney(m.parts, true)}, other ${formatMoney(m.other, true)}`)}`,
  hours: `Technician flagged hours per month: ${list(svc.value ?? [], (m) => `${monthLabel(m.month)} ${m.hours}`)}`,
  aging: `Loan principal by days past due: ${list(loans.value?.buckets ?? [], (b) => `${BUCKET_NAMES[b.key]} ${b.n} loans ${formatMoney(b.balance, true)}`)}`,
  collected: `Loan payments collected per month: ${list(loans.value?.months ?? [], (m) => `${monthLabel(m.month)} ${formatMoney(m.collected, true)}`)}`,
}));
</script>

<template>
  <AppShell>
    <div class="vstack gap-4">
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

        <section v-if="k" aria-labelledby="month-heading">
          <h2 id="month-heading" class="h5 mb-3">This month so far <span class="fw-normal fg-3 small">compared with {{ sinceLabel }}</span></h2>
          <div class="row g-4">
            <div v-if="k.carsSold" class="col-12 sm:col-6 xl:col">
              <DsKpi label="Cars sold" :value="formatInt(k.carsSold.now)"><small>last month {{ formatInt(k.carsSold.prev) }}</small></DsKpi>
            </div>
            <div v-if="k.frontGross" class="col-12 sm:col-6 xl:col">
              <DsKpi label="Front gross" :value="formatMoney(k.frontGross.now, true)"><small>last month {{ formatMoney(k.frontGross.prev, true) }}</small></DsKpi>
            </div>
            <div v-if="k.serviceSales && hasService" class="col-12 sm:col-6 xl:col">
              <DsKpi label="Service sales" :value="formatMoney(k.serviceSales.now, true)"><small>last month {{ formatMoney(k.serviceSales.prev, true) }}</small></DsKpi>
            </div>
            <div v-if="k.collected" class="col-12 sm:col-6 xl:col">
              <DsKpi label="Loan payments" :value="formatMoney(k.collected.now, true)"><small>last month {{ formatMoney(k.collected.prev, true) }}</small></DsKpi>
            </div>
            <div v-if="k.pastDue" class="col-12 sm:col-6 xl:col">
              <DsKpi label="Loans past due" :value="formatInt(k.pastDue.count)"><small>{{ formatMoney(k.pastDue.balance, true) }} principal</small></DsKpi>
            </div>
          </div>
        </section>

        <div v-if="sales" class="row g-4">
          <div :class="sales.showCost ? 'col-12 lg:col-6' : 'col-12'">
            <DsCard :title="`Cars sold, last 12 months: ${totalSold}`" class="h-100">
              <DsChart :data="soldChart" :options="soldOptions" :label="labels.sold" />
            </DsCard>
          </div>
          <div v-if="sales.showCost" class="col-12 lg:col-6">
            <DsCard title="Front gross, last 12 months" class="h-100">
              <DsChart :data="grossChart" :options="grossOptions" :label="labels.gross" />
            </DsCard>
          </div>
        </div>

        <div v-if="funnels.length" class="row g-4">
          <div v-for="f in funnels" :key="f.title" class="col-12 lg:col-4">
            <DsCard :title="f.title" class="h-100">
              <DsChart v-if="f.total" :data="f.data" :options="hbarOptions" :label="f.label" :height="f.height" />
              <p v-else class="fg-3 mb-0">Nothing in the last 90 days.</p>
            </DsCard>
          </div>
        </div>

        <div v-if="svc && hasService" class="row g-4">
          <div class="col-12 lg:col-7">
            <DsCard title="Customer service sales, last 12 months" class="h-100">
              <DsChart :data="serviceChart" :options="serviceOptions" :label="labels.service" height="18rem" />
            </DsCard>
          </div>
          <div class="col-12 lg:col-5">
            <DsCard title="Technician flagged hours" class="h-100">
              <DsChart :data="hoursChart" :options="hoursOptions" :label="labels.hours" height="18rem" />
            </DsCard>
          </div>
        </div>

        <div v-if="loans && hasLoans" class="row g-4">
          <div class="col-12 lg:col-6">
            <DsCard title="Loans by days past due" class="h-100">
              <DsChart :data="agingChart" :options="agingOptions" :label="labels.aging" />
            </DsCard>
          </div>
          <div class="col-12 lg:col-6">
            <DsCard title="Loan payments collected" class="h-100">
              <DsChart :data="collectedChart" :options="grossOptions" :label="labels.collected" />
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
