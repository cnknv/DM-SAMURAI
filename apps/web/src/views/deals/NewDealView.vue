<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Start a deal on a car (/deals/new?unit=…): pick the buyer, or add them, and how they're paying. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import { formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import CustomerFields from '../customers/CustomerFields.vue';
import { customerBody, customerErrors, emptyCustomer, showPhone, type CustomerListRow } from '../customers/customer';
import { vehicleName, type InventoryRow } from '../inventory/inventory';

const route = useRoute();
const router = useRouter();
const unitId = computed(() => (typeof route.query.unit === 'string' ? route.query.unit : ''));
const unit = ref<InventoryRow | null>(null);
const dealType = ref('cash');
const mode = ref<'find' | 'new'>('find');
const search = ref('');
const matches = ref<CustomerListRow[]>([]);
const buyer = ref<CustomerListRow | null>(null);
const newBuyer = ref(emptyCustomer());
const errors = ref<Record<string, string>>({});
const error = ref('');
const busy = ref(false);

watch(unitId, async (id) => {
  unit.value = null;
  if (!id) return;
  try {
    unit.value = (await api<{ unit: InventoryRow }>(`/api/inventory/${id}`, { dealershipId: dealershipId.value })).unit;
  } catch {
    error.value = "Couldn't load the car.";
  }
}, { immediate: true });

let timer: ReturnType<typeof setTimeout> | undefined;
watch(search, (q) => {
  clearTimeout(timer);
  if (q.trim().length < 2) {
    matches.value = [];
    return;
  }
  timer = setTimeout(async () => {
    const res = await api<{ rows: CustomerListRow[] }>(`/api/customers?pageSize=8&q=${encodeURIComponent(q.trim())}`, { dealershipId: dealershipId.value });
    matches.value = res.rows;
  }, 250);
});

const MESSAGES: Record<string, string> = {
  unit_on_deal: 'This car is already on a deal.',
  unit_not_priced: 'Give the car a list price first.',
  unit_not_sellable: "This car can't be sold right now (in transit, or already sold).",
  not_allowed: "Your role can't start deals.",
};
async function start() {
  errors.value = {};
  error.value = '';
  if (mode.value === 'find' && !buyer.value) {
    error.value = 'Pick the buyer, or add a new customer.';
    return;
  }
  busy.value = true;
  try {
    const res = await api<{ id: string }>('/api/deals', {
      dealershipId: dealershipId.value,
      body: {
        inventoryUnitId: unitId.value, dealType: dealType.value,
        ...(mode.value === 'find' ? { buyerId: buyer.value!.id } : { newBuyer: customerBody(newBuyer.value) }),
      },
    });
    await router.push({ name: 'deal', params: { id: res.id } });
  } catch (err) {
    errors.value = customerErrors(err);
    error.value = Object.keys(errors.value).length ? "Check the buyer's details."
      : (err instanceof ApiError && MESSAGES[err.code]) || "Couldn't start the deal. Try again.";
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <AppShell>
    <div class="mb-4">
      <RouterLink v-if="unitId" :to="{ name: 'inventory-unit', params: { id: unitId } }" class="small">← Back to the car</RouterLink>
    </div>
    <h1 class="h2 mb-1">Sell this car</h1>
    <p v-if="unit" class="fg-3 mb-6">
      {{ vehicleName(unit) }} · <span class="id">#{{ unit.stock_number }}</span> · {{ unit.list_price ? formatMoney(unit.list_price, true) : 'not priced' }}
    </p>
    <DsAlert v-if="!unitId">Open a car in Inventory and choose "Sell this car".</DsAlert>

    <form v-else class="vstack gap-4" style="max-width: 56rem" @submit.prevent="start">
      <DsCard title="Buyer">
        <div class="vstack gap-4">
          <div class="d-flex gap-2" role="group" aria-label="Buyer">
            <DsButton :variant="mode === 'find' ? 'subtle' : 'text'" theme="secondary" size="sm" @click="mode = 'find'">Existing customer</DsButton>
            <DsButton :variant="mode === 'new' ? 'subtle' : 'text'" theme="secondary" size="sm" @click="mode = 'new'">New customer</DsButton>
          </div>

          <template v-if="mode === 'find'">
            <div v-if="buyer" class="d-flex flex-wrap align-items-center gap-3">
              <strong>{{ buyer.display_name }}</strong>
              <span class="fg-3">{{ [showPhone(buyer.phone), buyer.email, buyer.city].filter(Boolean).join(' · ') }}</span>
              <DsButton variant="text" theme="secondary" size="sm" @click="buyer = null">Change</DsButton>
            </div>
            <template v-else>
              <div style="max-width: 360px">
                <DsSearch v-model="search" label="Find the customer" placeholder="Name, phone or email" />
              </div>
              <ul v-if="matches.length" class="list-unstyled vstack gap-1 mb-0">
                <li v-for="m in matches" :key="m.id">
                  <DsButton variant="text" theme="secondary" @click="buyer = m">
                    {{ m.display_name }} <span class="fg-3 fw-normal">{{ [showPhone(m.phone), m.email, m.city].filter(Boolean).join(' · ') }}</span>
                  </DsButton>
                </li>
              </ul>
              <p v-else-if="search.trim().length >= 2" class="small fg-3 mb-0">
                No match. <DsButton variant="link" size="sm" @click="mode = 'new'">Add them as a new customer</DsButton>
              </p>
            </template>
          </template>
          <CustomerFields v-else v-model="newBuyer" :errors="errors" compact />
        </div>
      </DsCard>

      <DsCard title="Payment">
        <div class="grid gap-4 md:grid-cols-3">
          <DsSelect v-model="dealType" label="How are they paying?" :options="{ cash: 'Cash (paid in full)', outside_finance: 'Financed by a bank or lender' }" />
        </div>
      </DsCard>

      <DsAlert v-if="error">{{ error }}</DsAlert>
      <div class="d-flex gap-2">
        <DsButton type="submit" :loading="busy">Start deal</DsButton>
        <DsButton variant="text" theme="secondary" @click="router.back()">Cancel</DsButton>
      </div>
    </form>
  </AppShell>
</template>
