<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Start a deal (/deals/new, or ?unit=… from a car's page): pick the car, the buyer (or add them), and how they're paying. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTabs from '../../components/ds/DsTabs.vue';
import { formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import CustomerFields from '../customers/CustomerFields.vue';
import { customerBody, customerErrors, emptyCustomer, LEAD_SOURCES, showPhone, type CustomerListRow } from '../customers/customer';
import { vehicleName, type InventoryRow } from '../inventory/inventory';

const route = useRoute();
const router = useRouter();
const unitId = computed(() => (typeof route.query.unit === 'string' ? route.query.unit : ''));
const unit = ref<InventoryRow | null>(null);
const dealType = ref('cash');
const mode = ref<keyof typeof MODES>('lead'); // pick a lead, pick an existing customer, or add a new lead
const search = ref('');
const matches = ref<CustomerListRow[]>([]);
const buyer = ref<CustomerListRow | null>(null);
const newBuyer = ref(emptyCustomer());
const source = ref('walk_in');
const errors = ref<Record<string, string>>({});
const error = ref('');
const busy = ref(false);

// cars that can go on a deal (the API enforces the same: sellable status and a list price); a car on a deal is pending_sale
const cars = ref<Record<string, string>>({});
const carId = ref('');
watch(carId, (id) => id && void router.replace({ query: { unit: id } }));
async function loadCars() {
  try {
    // shortcut: the first 100 cars in stock; add a search when lots outgrow that
    const res = await api<{ rows: InventoryRow[] }>('/api/inventory?pageSize=100', { dealershipId: dealershipId.value });
    cars.value = Object.fromEntries(res.rows.filter((u) => ['available', 'hold', 'in_recon'].includes(u.status) && u.list_price)
      .map((u) => [u.id, `${vehicleName(u)} · #${u.stock_number} · ${formatMoney(u.list_price, true)}`]));
  } catch {
    error.value = "Couldn't load the cars.";
  }
}

watch(unitId, async (id) => {
  unit.value = null;
  if (!id) {
    carId.value = '';
    await loadCars();
    return;
  }
  try {
    unit.value = (await api<{ unit: InventoryRow }>(`/api/inventory/${id}`, { dealershipId: dealershipId.value })).unit;
  } catch {
    error.value = "Couldn't load the car.";
  }
}, { immediate: true });

const MODES = { lead: 'Lead', customer: 'Existing customer', new: 'New lead' } as const;
watch(mode, () => { buyer.value = null; });

let timer: ReturnType<typeof setTimeout> | undefined;
watch([search, mode], ([q]) => {
  clearTimeout(timer);
  if (mode.value === 'new') return;
  if (q.trim().length < 2) {
    matches.value = [];
    return;
  }
  timer = setTimeout(async () => {
    const res = await api<{ rows: CustomerListRow[] }>(`/api/customers?kind=${mode.value}&pageSize=8&q=${encodeURIComponent(q.trim())}`, { dealershipId: dealershipId.value });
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
  if (mode.value !== 'new' && !buyer.value) {
    error.value = 'Pick the buyer, or add them as a new lead.';
    return;
  }
  busy.value = true;
  try {
    const res = await api<{ id: string }>('/api/deals', {
      dealershipId: dealershipId.value,
      body: {
        inventoryUnitId: unitId.value, dealType: dealType.value,
        ...(mode.value !== 'new' ? { buyerId: buyer.value!.id } : { newBuyer: customerBody(newBuyer.value), source: source.value }),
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
    <h1 class="h2 mb-1">{{ unitId ? 'Sell this car' : 'Start a deal' }}</h1>
    <p v-if="unit" class="fg-3 mb-6">
      {{ vehicleName(unit) }} · <span class="id">#{{ unit.stock_number }}</span> · {{ unit.list_price ? formatMoney(unit.list_price, true) : 'not priced' }}
    </p>
    <div v-if="!unitId" class="vstack gap-3 mt-4" style="max-width: 40rem">
      <DsSelect v-model="carId" label="Car" placeholder="Pick the car they're buying" :options="cars" />
      <p v-if="!Object.keys(cars).length" class="small fg-3 mb-0">No cars ready to sell: a car needs a list price, and it can't be in transit or already on a deal.</p>
      <DsAlert v-if="error">{{ error }}</DsAlert>
    </div>

    <form v-else class="vstack gap-4" style="max-width: 56rem" @submit.prevent="start">
      <DsCard title="Buyer">
        <DsTabs v-model="mode" :tabs="MODES" label="Buyer">
          <div class="vstack gap-4">
          <template v-if="mode !== 'new'">
            <div v-if="buyer" class="d-flex flex-wrap align-items-center gap-3">
              <strong>{{ buyer.display_name }}</strong>
              <span class="fg-3">{{ [showPhone(buyer.phone), buyer.email, buyer.city].filter(Boolean).join(' · ') }}</span>
              <DsButton variant="text" theme="secondary" size="sm" @click="buyer = null">Change</DsButton>
            </div>
            <template v-else>
              <div style="max-width: 360px">
                <DsSearch v-model="search" :label="mode === 'lead' ? 'Find the lead' : 'Find the customer'" placeholder="Name, phone or email" />
              </div>
              <ul v-if="matches.length" class="list-unstyled vstack gap-1 mb-0">
                <li v-for="m in matches" :key="m.id">
                  <DsButton variant="text" theme="secondary" @click="buyer = m">
                    {{ m.display_name }} <span class="fg-3 fw-normal">{{ [showPhone(m.phone), m.email, m.city].filter(Boolean).join(' · ') }}</span>
                  </DsButton>
                </li>
              </ul>
              <p v-else-if="search.trim().length >= 2" class="small fg-3 mb-0">
                No {{ mode === 'lead' ? 'lead' : 'customer' }} matches. <DsButton variant="link" size="sm" @click="mode = 'new'">Add them as a new lead</DsButton>
              </p>
            </template>
          </template>
          <template v-else>
            <CustomerFields v-model="newBuyer" :errors="errors" compact />
            <div style="max-width: 20rem"><DsSelect v-model="source" label="Where they came from" :options="LEAD_SOURCES" /></div>
          </template>
          </div>
        </DsTabs>
      </DsCard>

      <DsCard title="Payment">
        <div class="grid gap-4 md:grid-cols-3">
          <DsSelect v-model="dealType" label="How are they paying?" :options="{ cash: 'Cash (paid in full)', outside_finance: 'Financed by a bank or lender', bhph: 'Buy here pay here (we finance it)' }" />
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
