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
import { dealershipId, me } from '../session';

interface Dealership { id: string; name: string; timezone: string; roles: string[] }
interface Monthly { months: { month: string; sold: number; frontGross: string | null }[]; showCost: boolean }

const router = useRouter();
const dealership = ref<Dealership | null>(null);
const problem = ref('');
const loading = ref(false);
const sales = ref<Monthly | null>(null);

watch(dealershipId, async (id) => {
  dealership.value = null;
  problem.value = '';
  if (!id) return;
  loading.value = true;
  try {
    dealership.value = await api<Dealership>('/api/dealership', { dealershipId: id });
    sales.value = null;
    sales.value = await api<Monthly>('/api/deals/monthly', { dealershipId: id }).catch(() => null);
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
const chartLabel = computed(() => `Cars sold per month, last 12 months: ${(sales.value?.months ?? []).map((m) => `${monthLabel(m.month)} ${m.sold}`).join(', ')}`);
</script>

<template>
  <AppShell>
    <div class="vstack gap-4" style="max-width: 56rem">
      <h1 class="h2 mb-2">Hello, {{ me?.user.name }}</h1>

      <DsAlert v-if="!me?.dealerships.length" theme="warning">
        Your account isn't linked to a dealership yet. Ask the owner to give you a role.
      </DsAlert>

      <template v-else>
        <DsAlert v-if="problem === 'two_factor_required'" theme="warning">
          Your role here needs two-factor sign-in before you can open this dealership's data.
          <div class="mt-3"><DsButton @click="router.push({ name: 'two-factor' })">Set up two-factor</DsButton></div>
        </DsAlert>
        <DsAlert v-else-if="problem">Couldn't open this dealership ({{ problem }}).</DsAlert>

        <p v-if="loading" class="fg-3">Loading…</p>

        <DsCard v-if="sales" :title="`Sales, last 12 months: ${totalSold} cars`">
          <DsChart :data="chartData" :options="chartOptions" :label="chartLabel" />
        </DsCard>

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
