<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Suppliers: parts sellers, repair and body shops (sublet work) and individuals you buy from or pay.
     One list for the whole dealer group; the Parts, Receive and sublet pickers use it too. -->
<script setup lang="ts">
import { formatPhone } from '@dmsamurai/shared/phone';
import { computed, reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsModal from '../../components/ds/DsModal.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { toneBadge } from '../inventory/inventory';

interface SupplierRow {
  id: string; vendor_number: string; name: string; vendor_type: string | null; phone: string | null; email: string | null; address: string | null;
  payment_terms: string | null; is_1099: boolean; notes: string | null; parts: number; sublets: number;
  [key: string]: unknown;
}
// the ones service uses first; the rest come from buying cars (Inventory) and stay editable here
const TYPES: Record<string, string> = {
  parts: 'Parts seller', mechanic: 'Repair shop', body_shop: 'Body shop', detail: 'Detailer', individual: 'Individual (a person)',
  wholesaler: 'Wholesaler', auction: 'Auction', transport: 'Transport', title_service: 'Title service', gps: 'GPS / tracking',
  insurance: 'Insurance / service contracts', repo_agent: 'Repo agent', marketing: 'Marketing', other: 'Other',
};
const FILTERS = { all: 'All', parts: 'Parts sellers', shops: 'Shops', individuals: 'Individuals' } as const;
const COLUMNS = [
  { key: 'vendor_number', label: 'Supplier #' }, { key: 'name', label: 'Name' }, { key: 'contact', label: 'Contact' },
  { key: 'payment_terms', label: 'Terms' }, { key: 'used', label: 'Used for' }, { key: 'actions', label: '' },
];

const route = useRoute();
const router = useRouter();
const filter = computed(() => (typeof route.query.type === 'string' ? route.query.type : 'all'));
const page = computed(() => Math.max(1, Number(route.query.page) || 1));
const search = ref(typeof route.query.q === 'string' ? route.query.q : '');
const data = ref<{ rows: SupplierRow[]; total: number; pageSize: number; canWrite: boolean } | null>(null);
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
  const params = new URLSearchParams({ type: filter.value, page: String(page.value) });
  if (typeof route.query.q === 'string') params.set('q', route.query.q);
  try {
    data.value = await api(`/api/service/suppliers?${params}`, { dealershipId: dealershipId.value });
  } catch {
    error.value = "Couldn't load suppliers. Try again.";
  } finally {
    loading.value = false;
  }
}
watch(() => [route.query, dealershipId.value], load, { immediate: true });
const lastPage = computed(() => (data.value ? Math.max(1, Math.ceil(data.value.total / data.value.pageSize)) : 1));
const used = (r: SupplierRow) => [r.parts ? `${r.parts} ${r.parts === 1 ? 'part' : 'parts'}` : '', r.sublets ? `${r.sublets} sublet ${r.sublets === 1 ? 'job' : 'jobs'}` : '']
  .filter(Boolean).join(' · ');

const blank = () => ({ name: '', vendorType: 'parts', phone: '', email: '', address: '', paymentTerms: '', is1099: false, notes: '' });
const form = reactive({ open: false, id: null as string | null, number: '', f: blank(), errors: {} as Record<string, string> });
function openSupplier(r?: SupplierRow) {
  form.id = r?.id ?? null;
  form.number = r?.vendor_number ?? '';
  form.f = r
    ? { name: r.name, vendorType: r.vendor_type ?? 'other', phone: r.phone ? formatPhone(r.phone) : '', email: r.email ?? '', address: r.address ?? '',
        paymentTerms: r.payment_terms ?? '', is1099: r.is_1099, notes: r.notes ?? '' }
    : blank();
  form.errors = {};
  form.open = true;
}
async function save() {
  try {
    await api(form.id ? `/api/service/suppliers/${form.id}` : '/api/service/suppliers', { dealershipId: dealershipId.value, body: form.f });
    form.open = false;
    await load();
  } catch (err) {
    form.errors = err instanceof ApiError && err.issues.length
      ? Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]))
      : { form: err instanceof ApiError && err.code === 'not_allowed' ? "Your role can't change suppliers." : "Couldn't save. Try again." };
  }
}
</script>

<template>
  <AppShell>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-6">
      <h1 class="h2 mb-0">Suppliers</h1>
      <DsButton v-if="data?.canWrite" icon="add" @click="openSupplier()">Add supplier</DsButton>
    </div>
    <div class="d-flex flex-wrap justify-content-between align-items-center gap-3 mb-4">
      <div class="d-flex flex-wrap gap-2" role="group" aria-label="Filter suppliers">
        <DsChip v-for="(text, key) in FILTERS" :key="key" :active="filter === key" @click="setQuery({ type: key === 'all' ? undefined : key })">{{ text }}</DsChip>
      </div>
      <DsSearch v-model="search" label="Search suppliers" placeholder="Name, supplier #, phone, email" style="max-width: 320px" />
    </div>
    <DsAlert v-if="error">{{ error }}</DsAlert>
    <DsTable v-else :columns="COLUMNS" :rows="data?.rows ?? []" row-key="id"
      :empty="loading ? 'Loading…' : 'No suppliers here yet. Add the parts stores, shops and people you buy from. Receiving parts or adding sublet work can also add them.'">
      <template #cell-vendor_number="{ row }"><span class="id text-nowrap">{{ row.vendor_number }}</span></template>
      <template #cell-name="{ row }">
        {{ row.name }}
        <div class="d-flex flex-wrap gap-1 mt-1">
          <DsBadge v-bind="toneBadge('neutral')">{{ TYPES[row.vendor_type ?? 'other'] ?? row.vendor_type }}</DsBadge>
          <DsBadge v-if="row.is_1099" v-bind="toneBadge('info')">1099</DsBadge>
        </div>
      </template>
      <template #cell-contact="{ row }">
        <div v-if="row.phone" class="text-nowrap"><a :href="`tel:${row.phone}`">{{ formatPhone(row.phone) }}</a></div>
        <div v-if="row.email"><a :href="`mailto:${row.email}`">{{ row.email }}</a></div>
        <div v-if="row.address" class="small fg-3">{{ row.address }}</div>
      </template>
      <template #cell-used="{ row }"><span class="small fg-3">{{ used(row) }}</span></template>
      <template #cell-actions="{ row }">
        <div v-if="data?.canWrite" class="d-flex justify-content-end"><DsButton variant="text" size="sm" @click="openSupplier(row)">Edit</DsButton></div>
      </template>
    </DsTable>
    <nav v-if="data && data.total > data.pageSize" class="d-flex justify-content-end align-items-center gap-2 mt-4" aria-label="Pages">
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page <= 1" @click="setQuery({ page: String(page - 1) })">‹ Previous</DsButton>
      <span class="small fg-3">Page {{ page }} of {{ lastPage }}</span>
      <DsButton variant="outline" theme="secondary" size="sm" :disabled="page >= lastPage" @click="setQuery({ page: String(page + 1) })">Next ›</DsButton>
    </nav>

    <DsModal v-model="form.open" :title="form.id ? `Edit ${form.number}` : 'Add supplier'" size="lg">
      <form id="supplier-form" class="vstack gap-3" @submit.prevent="save">
        <DsAlert v-if="form.errors.form">{{ form.errors.form }}</DsAlert>
        <div class="row g-3">
          <div class="col-12 lg:col-7">
            <DsInput v-model="form.f.name" :label="form.f.vendorType === 'individual' ? 'Full name' : 'Business name'" :maxlength="100" :error="form.errors.name" required />
          </div>
          <div class="col-12 lg:col-5"><DsSelect v-model="form.f.vendorType" label="Kind" :options="TYPES" :error="form.errors.vendorType" /></div>
          <div class="col-12 lg:col-6"><DsInput v-model="form.f.phone" label="Phone" inputmode="tel" :maxlength="30" :error="form.errors.phone" /></div>
          <div class="col-12 lg:col-6"><DsInput v-model="form.f.email" label="Email" type="email" :maxlength="200" :error="form.errors.email" /></div>
          <div class="col-12"><DsInput v-model="form.f.address" label="Address" :maxlength="300" /></div>
          <div class="col-12 lg:col-6"><DsInput v-model="form.f.paymentTerms" label="Payment terms" :maxlength="50" hint="Optional: Net 30, COD, card on file…" /></div>
          <div class="col-12 lg:col-6 d-flex align-items-center">
            <DsCheckbox v-model="form.f.is1099" label="Gets a 1099" hint="People and unincorporated shops you pay $600 or more in a year." />
          </div>
          <div class="col-12"><DsInput v-model="form.f.notes" label="Notes" :rows="3" :maxlength="1000" hint="Account #, who to ask for, what they're good for…" /></div>
        </div>
        <p class="small fg-3 mb-0">Suppliers are shared by every rooftop in your group.</p>
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" data-bs-dismiss="dialog">Cancel</DsButton>
        <DsButton type="submit" form="supplier-form">Save</DsButton>
      </template>
    </DsModal>
  </AppShell>
</template>
