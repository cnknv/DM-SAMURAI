<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Customers (bought, or came in) and leads (everyone else): search by name, phone, email or customer #. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api } from '../../api';
import ImportCsvModal, { type ImportField } from '../../components/ImportCsvModal.vue';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatDate, formatMoment } from '../../format';
import { toE164 } from '@dmsamurai/shared/phone';
import { US_STATES } from '@dmsamurai/shared/us';
import { choice, isEmail, isOneOf, isYesNo, neededWith, yesNo } from '../../importing';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, sellsCars } from '../../session';
import { CUSTOMER_KINDS, LANGUAGES, LEAD_SOURCES, LEAD_STATUS, showPhone, type CustomerListRow } from './customer';

// "Add many": a CSV of leads, each saved like the Add lead form
const importOpen = ref(false);
const IMPORT_FIELDS: ImportField[] = [
  { key: 'firstName', label: 'First name', example: 'Maria', required: true },
  { key: 'lastName', label: 'Last name', example: 'Lopez', required: true },
  { key: 'phone', label: 'Phone', example: '512-555-0123', check: (v) => (!v || toE164(v) ? null : 'not a phone number') },
  { key: 'email', label: 'Email', example: 'maria@example.com', check: isEmail },
  { key: 'source', label: 'Source', example: 'Facebook', check: isOneOf(LEAD_SOURCES) },
  { key: 'wantsFinancing', label: 'Wants financing', example: 'Yes', check: isYesNo },
  { key: 'preferredLanguage', label: 'Language', example: 'English', check: isOneOf(LANGUAGES) },
  { key: 'line1', label: 'Street address', example: '1408 E 6th St', check: neededWith(['city', 'state', 'postalCode'], 'an address') },
  { key: 'city', label: 'City', example: 'Austin', check: neededWith(['line1', 'state', 'postalCode'], 'an address') },
  { key: 'state', label: 'State', example: 'TX',
    check: (v, r) => (v && !(v.toUpperCase() in US_STATES) ? 'a 2-letter state like TX' : neededWith(['line1', 'city', 'postalCode'], 'an address')(v, r)) },
  { key: 'postalCode', label: 'ZIP', example: '78702',
    check: (v, r) => (v && !/^\d{5}(-\d{4})?$/.test(v) ? 'a ZIP like 78702' : neededWith(['line1', 'city', 'state'], 'an address')(v, r)) },
];
const importLead = (r: Record<string, string>) => api('/api/leads', {
  dealershipId: dealershipId.value!,
  body: {
    customer: {
      firstName: r.firstName, lastName: r.lastName, phone: r.phone, email: r.email,
      preferredLanguage: choice(r.preferredLanguage!, LANGUAGES, 'en'),
      address: r.line1 || r.city || r.postalCode ? { line1: r.line1, city: r.city, state: r.state!.toUpperCase(), postalCode: r.postalCode } : null,
    },
    lead: { source: choice(r.source!, LEAD_SOURCES, 'other'), wantsFinancing: yesNo(r.wantsFinancing!) },
  },
});

const route = useRoute();
const router = useRouter();
const leads = computed(() => route.name === 'leads');
const search = ref(typeof route.query.q === 'string' ? route.query.q : '');
const data = ref<{ rows: CustomerListRow[]; total: number } | null>(null);
const error = ref('');
const loading = ref(false);

const kind = computed(() => (typeof route.query.kind === 'string' && route.query.kind in CUSTOMER_KINDS ? route.query.kind : ''));
const KIND_FILTERS: Record<string, string> = { '': 'All', ...CUSTOMER_KINDS };
let timer: ReturnType<typeof setTimeout> | undefined;
watch(search, (q) => {
  clearTimeout(timer);
  timer = setTimeout(() => void router.replace({ query: { ...route.query, q: q.trim() || undefined } }), 250);
});

async function load() {
  if (!dealershipId.value) return;
  loading.value = true;
  error.value = '';
  const q = typeof route.query.q === 'string' ? `&q=${encodeURIComponent(route.query.q)}` : '';
  try {
    const k = !leads.value && kind.value ? `&customerKind=${kind.value}` : '';
    data.value = await api(`/api/customers?kind=${leads.value ? 'lead' : 'customer'}${q}${k}`, { dealershipId: dealershipId.value });
  } catch {
    error.value = `Couldn't load ${leads.value ? 'leads' : 'customers'}. Try again.`;
  } finally {
    loading.value = false;
  }
}
watch(() => [route.name, route.query.q, route.query.kind, dealershipId.value], load, { immediate: true });

const columns = computed(() => (leads.value ? [
  { key: 'display_name', label: 'Name' },
  { key: 'phone', label: 'Phone' },
  { key: 'interested_in', label: 'Interested in' },
  { key: 'lead_source', label: 'Source' },
  { key: 'lead_status', label: 'Status' },
  { key: 'appointment_at', label: 'Visit' },
  { key: 'salesperson', label: 'Salesperson' },
  { key: 'created_at', label: 'Added' },
] : [
  { key: 'customer_number', label: '#' },
  { key: 'display_name', label: 'Name' },
  { key: 'customer_kind', label: 'Type' },
  { key: 'phone', label: 'Phone' },
  { key: 'email', label: 'Email' },
  { key: 'city', label: 'City' },
  { key: 'cars_bought', label: 'Cars bought', align: 'end' as const },
  { key: 'created_at', label: 'Added' },
]));
const noun = computed(() => (leads.value ? 'leads' : 'customers'));
</script>

<template>
  <AppShell>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-6">
      <h1 class="h2 mb-0">{{ leads ? 'Leads' : 'Customers' }}</h1>
      <div v-if="leads" class="d-flex flex-wrap gap-2">
        <DsButton variant="outline" icon="upload" @click="importOpen = true">Add multiple</DsButton>
        <DsButton v-if="sellsCars" icon="add" @click="router.push({ name: 'lead-add' })">Add lead</DsButton>
      </div>
    </div>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-4">
      <div v-if="!leads" class="d-flex flex-wrap gap-2" role="group" aria-label="Filter customers">
        <DsChip v-for="(text, key) in KIND_FILTERS" :key="key" :active="kind === key" @click="router.replace({ query: { ...route.query, kind: key || undefined } })">{{ text }}</DsChip>
      </div>
      <div style="max-width: 360px; width: 100%">
        <DsSearch v-model="search" :label="`Search ${noun}`" placeholder="Name, phone, email or customer #" />
      </div>
    </div>
    <DsAlert v-if="error">{{ error }}</DsAlert>
    <DsTable v-else :columns="columns" :rows="data?.rows ?? []" row-key="id" :empty="loading ? 'Loading…' : search ? `No ${noun} match.` : leads ? 'No leads right now.' : 'No customers yet: people become customers when they sign for a car or come in for a visit.'">
      <template #cell-customer_number="{ row }"><span class="id">{{ row.customer_number }}</span></template>
      <template #cell-display_name="{ row }">
        <RouterLink :to="{ name: leads ? 'lead' : 'customer', params: { id: row.id } }">{{ row.display_name }}</RouterLink>
        <span v-if="row.do_not_contact" class="small fg-3"> · do not contact</span>
      </template>
      <template #cell-customer_kind="{ row }">
        <DsBadge v-if="row.customer_kind" :theme="row.customer_kind === 'both' ? 'success' : row.customer_kind === 'service' ? 'info' : 'secondary'">{{ CUSTOMER_KINDS[row.customer_kind] }}</DsBadge>
      </template>
      <template #cell-phone="{ row }"><span class="text-nowrap">{{ showPhone(row.phone) }}</span></template>
      <template #cell-lead_source="{ row }">{{ LEAD_SOURCES[row.lead_source ?? ''] ?? row.lead_source }}</template>
      <template #cell-lead_status="{ row }"><DsBadge v-if="row.lead_status" :theme="row.lead_status === 'lost' ? 'secondary' : 'info'">{{ LEAD_STATUS[row.lead_status] ?? row.lead_status }}</DsBadge></template>
      <template #cell-appointment_at="{ row }"><span class="text-nowrap">{{ row.appointment_at && row.lead_status === 'appointment' ? formatMoment(row.appointment_at) : '' }}</span></template>
      <template #cell-created_at="{ row }">{{ formatDate(row.created_at.slice(0, 10)) }}</template>
    </DsTable>
    <p v-if="data && data.total > data.rows.length" class="small fg-3 mt-3">Showing the newest {{ data.rows.length }} of {{ data.total }}. Search to find others.</p>
    <ImportCsvModal v-if="leads" v-model="importOpen" title="Add multiple leads" noun="leads" file-name="leads-template" :fields="IMPORT_FIELDS" :save="importLead" @done="load">
      <ul class="ps-4 mb-0">
        <li>Source: {{ Object.values(LEAD_SOURCES).join(', ') }}. Blank = Other.</li>
        <li>Phone: any US format. Wants financing: Yes or No. Language: English or Spanish. Blank = English.</li>
        <li>Address is optional; if you fill it in, give the street, city, state (TX) and ZIP.</li>
        <li>Each row becomes a new lead assigned to you. People already in your list aren't matched: remove them from the file first.</li>
      </ul>
    </ImportCsvModal>
  </AppShell>
</template>
