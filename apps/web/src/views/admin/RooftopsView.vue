<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Admin → Rooftops (owners): every rooftop in the dealer group, and adding one. -->
<script setup lang="ts">
import { formatPhone } from '@dmsamurai/shared/phone';
import { US_STATES, US_TIME_ZONES } from '@dmsamurai/shared/us';
import { reactive, ref } from 'vue';
import { useRouter } from 'vue-router';
import { api, ApiError, type Issue } from '../../api';
import { formatDate } from '../../format';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, loadMe } from '../../session';

interface Rooftop {
  id: string; name: string; city: string | null; state: string; phone: string | null;
  dealer_license_no: string | null; dealer_license_expires: string | null; timezone: string; is_active: boolean;
  [key: string]: unknown;
}

const router = useRouter();
const columns = [
  { key: 'name', label: 'Rooftop' },
  { key: 'place', label: 'Location' },
  { key: 'phone', label: 'Phone' },
  { key: 'licence', label: 'Dealer license' },
  { key: 'actions', label: '', align: 'end' as const },
];
const rows = ref<Rooftop[]>([]);
const error = ref('');

async function load() {
  try {
    rows.value = await api<Rooftop[]>('/api/admin/rooftops', { dealershipId: dealershipId.value });
  } catch (err) {
    error.value = err instanceof ApiError && err.code === 'owners_only' ? 'Only owners can see rooftops.' : 'Could not load rooftops.';
  }
}
load();

async function open(id: string) {
  dealershipId.value = id;
  await router.push({ name: 'rooftop' });
}

// ---- add a rooftop: just what deals need on day one; the rest is on its Rooftop page ----
const adding = ref(false);
const busy = ref(false);
const errors = ref<Record<string, string>>({});
const blank = () => ({ name: '', state: '', timezone: 'America/Chicago', defaultDocFee: '0', salesTaxRate: '0' });
const f = reactive(blank());

async function add() {
  errors.value = {};
  busy.value = true;
  try {
    const { id } = await api<{ id: string }>('/api/admin/rooftops', { body: f, dealershipId: dealershipId.value });
    await loadMe();             // the switcher now lists it
    Object.assign(f, blank());
    adding.value = false;
    await open(id);             // straight to its settings: address, phone, license
  } catch (err) {
    if (err instanceof ApiError && err.issues) errors.value = Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]));
    else error.value = 'Could not add the rooftop. Try again.';
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <AppShell>
    <div class="vstack gap-6">
      <div class="d-flex flex-wrap align-items-end justify-content-between gap-3">
        <div>
          <h1 class="h2 mb-1">Rooftops</h1>
          <p class="fg-3 mb-0">Every location in your dealer group. Pick one in the header to work there.</p>
        </div>
        <DsButton v-if="!adding" icon="add" @click="adding = true">Add rooftop</DsButton>
      </div>

      <DsAlert v-if="error">{{ error }}</DsAlert>

      <DsCard v-if="adding" title="Add rooftop">
        <form class="vstack gap-4" @submit.prevent="add">
          <div class="grid gap-4 md:grid-cols-3">
            <DsInput v-model="f.name" class="md:col-span-2" label="Name" :maxlength="100" :error="errors.name" required />
            <DsSelect v-model="f.state" label="State" :options="US_STATES" placeholder="Choose" :error="errors.state" required />
          </div>
          <div class="grid gap-4 md:grid-cols-3">
            <DsSelect v-model="f.timezone" label="Time zone" :options="US_TIME_ZONES" :error="errors.timezone" />
            <DsMoney v-model="f.defaultDocFee" label="Doc fee" :error="errors.defaultDocFee" />
            <DsInput v-model="f.salesTaxRate" label="Sales tax %" inputmode="decimal" :error="errors.salesTaxRate" />
          </div>
          <p class="small fg-3 mb-0">You become its owner. Invite its staff from Users once you've switched to it.</p>
          <div class="d-flex gap-2">
            <DsButton type="submit" :disabled="busy">Add rooftop</DsButton>
            <DsButton variant="text" theme="secondary" @click="adding = false">Cancel</DsButton>
          </div>
        </form>
      </DsCard>

      <DsTable :columns="columns" :rows="rows" row-key="id" empty="No rooftops.">
        <template #cell-name="{ row }">
          {{ row.name }}
          <DsBadge v-if="row.id === dealershipId" theme="info" class="ms-2">Current</DsBadge>
          <DsBadge v-if="!row.is_active" theme="secondary" class="ms-2">Inactive</DsBadge>
        </template>
        <template #cell-place="{ row }">{{ [row.city, row.state].filter(Boolean).join(', ') }}</template>
        <template #cell-phone="{ row }">{{ row.phone ? formatPhone(row.phone) : '' }}</template>
        <template #cell-licence="{ row }">
          {{ row.dealer_license_no ?? '' }}
          <span v-if="row.dealer_license_expires" class="small fg-3"> · expires {{ formatDate(row.dealer_license_expires) }}</span>
        </template>
        <template #cell-actions="{ row }">
          <DsButton size="sm" variant="text" @click="open(row.id)">{{ row.id === dealershipId ? 'Settings' : 'Switch & edit' }}</DsButton>
        </template>
      </DsTable>
    </div>
  </AppShell>
</template>
