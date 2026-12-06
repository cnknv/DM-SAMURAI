<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Customers: search by name, phone, email or customer #. -->
<script setup lang="ts">
import { ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatDate } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { showPhone, type CustomerListRow } from './customer';

const route = useRoute();
const router = useRouter();
const search = ref(typeof route.query.q === 'string' ? route.query.q : '');
const data = ref<{ rows: CustomerListRow[]; total: number } | null>(null);
const error = ref('');
const loading = ref(false);

let timer: ReturnType<typeof setTimeout> | undefined;
watch(search, (q) => {
  clearTimeout(timer);
  timer = setTimeout(() => void router.replace({ query: { q: q.trim() || undefined } }), 250);
});

async function load() {
  if (!dealershipId.value) return;
  loading.value = true;
  error.value = '';
  const q = typeof route.query.q === 'string' ? `?q=${encodeURIComponent(route.query.q)}` : '';
  try {
    data.value = await api(`/api/customers${q}`, { dealershipId: dealershipId.value });
  } catch {
    error.value = "Couldn't load customers. Try again.";
  } finally {
    loading.value = false;
  }
}
watch(() => [route.query.q, dealershipId.value], load, { immediate: true });

const columns = [
  { key: 'customer_number', label: '#' },
  { key: 'display_name', label: 'Name' },
  { key: 'phone', label: 'Phone' },
  { key: 'email', label: 'Email' },
  { key: 'city', label: 'City' },
  { key: 'cars_bought', label: 'Cars bought', align: 'end' as const },
  { key: 'created_at', label: 'Added' },
];
</script>

<template>
  <AppShell>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-6">
      <h1 class="h2 mb-0">Customers</h1>
      <DsButton @click="router.push({ name: 'customer-add' })">Add customer</DsButton>
    </div>
    <div class="mb-4" style="max-width: 360px">
      <DsSearch v-model="search" label="Search customers" placeholder="Name, phone, email or customer #" />
    </div>
    <DsAlert v-if="error">{{ error }}</DsAlert>
    <DsTable v-else :columns="columns" :rows="data?.rows ?? []" row-key="id" :empty="loading ? 'Loading…' : search ? 'No customers match.' : 'No customers yet.'">
      <template #cell-customer_number="{ row }"><span class="id">{{ row.customer_number }}</span></template>
      <template #cell-display_name="{ row }">
        <RouterLink :to="{ name: 'customer', params: { id: row.id } }">{{ row.display_name }}</RouterLink>
        <span v-if="row.do_not_contact" class="small fg-3"> · do not contact</span>
      </template>
      <template #cell-phone="{ row }"><span class="text-nowrap">{{ showPhone(row.phone) }}</span></template>
      <template #cell-created_at="{ row }">{{ formatDate(row.created_at.slice(0, 10)) }}</template>
    </DsTable>
    <p v-if="data && data.total > data.rows.length" class="small fg-3 mt-3">Showing the newest {{ data.rows.length }} of {{ data.total }}. Search to find others.</p>
  </AppShell>
</template>
