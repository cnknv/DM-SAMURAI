<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- One customer: details (editable) and their deals. /customers/new adds one. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatDate, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { DEAL_STATUS, DEAL_TYPES, dealTone } from '../deals/deal';
import { vehicleName } from '../inventory/inventory';
import CustomerFields from './CustomerFields.vue';
import { customerBody, customerErrors, emptyCustomer } from './customer';

interface Detail {
  customer: { id: string; customer_number: string; customer_type: string; first_name: string | null; middle_name: string | null;
    last_name: string | null; suffix: string | null; business_name: string | null; preferred_language: string | null; do_not_contact: boolean };
  phone: string | null; phoneType: string; email: string | null;
  address: { line1: string; line2: string | null; city: string; state: string | null; postal_code: string | null; county: string | null } | null;
  deals: { id: string; deal_number: string; deal_type: string; status: string; contract_date: string | null; stock_number: string;
    model_year: number; make: string; model: string; trim: string | null; selling_price: string; [k: string]: unknown }[];
}

const route = useRoute();
const router = useRouter();
const isNew = computed(() => route.name === 'customer-add');
const detail = ref<Detail | null>(null);
const form = ref(emptyCustomer());
const errors = ref<Record<string, string>>({});
const error = ref('');
const saved = ref(false);
const busy = ref(false);

async function load() {
  saved.value = false;
  errors.value = {};
  error.value = '';
  if (isNew.value) {
    detail.value = null;
    form.value = emptyCustomer();
    return;
  }
  try {
    const d = await api<Detail>(`/api/customers/${route.params.id}`, { dealershipId: dealershipId.value });
    detail.value = d;
    const c = d.customer;
    const a = d.address;
    form.value = {
      customerType: c.customer_type, firstName: c.first_name ?? '', middleName: c.middle_name ?? '', lastName: c.last_name ?? '',
      suffix: c.suffix ?? '', businessName: c.business_name ?? '', phone: d.phone ?? '', phoneType: d.phoneType, email: d.email ?? '',
      line1: a?.line1 ?? '', line2: a?.line2 ?? '', city: a?.city ?? '', state: a?.state ?? '', postalCode: a?.postal_code ?? '',
      county: a?.county ?? '', preferredLanguage: c.preferred_language ?? 'en', doNotContact: c.do_not_contact,
    };
  } catch {
    error.value = "Couldn't load this customer.";
  }
}
watch(() => [route.params.id, route.name, dealershipId.value], load, { immediate: true });

async function save() {
  errors.value = {};
  error.value = '';
  saved.value = false;
  busy.value = true;
  try {
    if (isNew.value) {
      const res = await api<{ id: string }>('/api/customers', { dealershipId: dealershipId.value, body: customerBody(form.value) });
      await router.replace({ name: 'customer', params: { id: res.id } });
    } else {
      await api(`/api/customers/${route.params.id}`, { dealershipId: dealershipId.value, body: customerBody(form.value) });
      await load();
      saved.value = true;
    }
  } catch (err) {
    errors.value = customerErrors(err);
    error.value = Object.keys(errors.value).length ? 'Check the highlighted fields.' : 'Saving failed. Try again.';
  } finally {
    busy.value = false;
  }
}

const dealColumns = [
  { key: 'deal_number', label: 'Deal' }, { key: 'vehicle', label: 'Vehicle' }, { key: 'deal_type', label: 'Type' },
  { key: 'status', label: 'Status' }, { key: 'contract_date', label: 'Date' }, { key: 'selling_price', label: 'Price', align: 'end' as const },
];
const title = computed(() => (isNew.value ? 'Add customer' : form.value.customerType === 'business'
  ? form.value.businessName : `${form.value.firstName} ${form.value.lastName}`.trim()));
</script>

<template>
  <AppShell>
    <div class="mb-4"><RouterLink :to="{ name: 'customers' }" class="small">← Customers</RouterLink></div>
    <div class="d-flex flex-wrap align-items-center gap-3 mb-6">
      <h1 class="h2 mb-0">{{ title }}</h1>
      <span v-if="detail" class="id fg-3">{{ detail.customer.customer_number }}</span>
    </div>

    <div class="vstack gap-4" style="max-width: 64rem">
      <form @submit.prevent="save">
        <DsCard title="Details">
          <div class="vstack gap-4">
            <CustomerFields v-model="form" :errors="errors" />
            <DsAlert v-if="error">{{ error }}</DsAlert>
            <DsAlert v-if="saved" theme="success">Saved.</DsAlert>
            <div class="d-flex gap-2">
              <DsButton type="submit" :loading="busy">{{ isNew ? 'Add customer' : 'Save' }}</DsButton>
              <DsButton v-if="isNew" variant="text" theme="secondary" @click="router.push({ name: 'customers' })">Cancel</DsButton>
            </div>
          </div>
        </DsCard>
      </form>

      <DsCard v-if="detail" title="Deals">
        <DsTable :columns="dealColumns" :rows="detail.deals" row-key="id" empty="No deals yet.">
          <template #cell-deal_number="{ row }"><RouterLink class="id" :to="{ name: 'deal', params: { id: row.id } }">{{ row.deal_number }}</RouterLink></template>
          <template #cell-vehicle="{ row }">{{ vehicleName(row) }} <span class="id fg-3">#{{ row.stock_number }}</span></template>
          <template #cell-deal_type="{ row }">{{ DEAL_TYPES[row.deal_type] ?? row.deal_type }}</template>
          <template #cell-status="{ row }"><DsBadge v-bind="dealTone(row.status)">{{ DEAL_STATUS[row.status] ?? row.status }}</DsBadge></template>
          <template #cell-contract_date="{ row }">{{ formatDate(row.contract_date) }}</template>
          <template #cell-selling_price="{ row }">{{ formatMoney(row.selling_price, true) }}</template>
        </DsTable>
      </DsCard>
    </div>
  </AppShell>
</template>
