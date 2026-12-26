<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- New repair order: a customer's car (pick or add the customer, then the car), or a lot car (internal recon). ?unit=… preselects a lot car;
     ?appointment=… fills in the appointment's customer, car and concern, and marks the appointment done when the RO opens. -->
<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTabs from '../../components/ds/DsTabs.vue';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, sellsCars } from '../../session';
import CustomerFields from '../customers/CustomerFields.vue';
import { customerBody, customerErrors, emptyCustomer, showPhone, type CustomerListRow } from '../customers/customer';
import { vehicleName, type InventoryRow } from '../inventory/inventory';
import type { Appointment } from './appointments';

const route = useRoute();
const router = useRouter();
const ALL_TYPES = { customer: "Customer's car", internal: 'Lot car (recon)' } as const;
// a shop that doesn't sell cars has no lot cars
const TYPES = computed(() => (sellsCars.value ? ALL_TYPES : { customer: ALL_TYPES.customer }) as Record<keyof typeof ALL_TYPES, string>);
const roType = ref<keyof typeof ALL_TYPES>(typeof route.query.unit === 'string' ? 'internal' : 'customer');
const errors = ref<Record<string, string>>({});
const error = ref('');
const busy = ref(false);
const f = reactive({ mileageIn: '', promisedAt: '', concern: '' });

// customer: search everyone (a buyer's car comes back for service), or add them
const addNew = ref(false);
const search = ref('');
const matches = ref<CustomerListRow[]>([]);
const customer = ref<CustomerListRow | null>(null);
const newCustomer = ref(emptyCustomer());
let timer: ReturnType<typeof setTimeout> | undefined;
watch(search, (q) => {
  clearTimeout(timer);
  if (q.trim().length < 2) {
    matches.value = [];
    return;
  }
  timer = setTimeout(async () => {
    matches.value = (await api<{ rows: CustomerListRow[] }>(`/api/customers?pageSize=8&q=${encodeURIComponent(q.trim())}`, { dealershipId: dealershipId.value })).rows;
  }, 250);
});

// their cars, or a new one by VIN
const cars = ref<{ id: string; vin: string; name: string; last_mileage: number | null }[]>([]);
const vehicleId = ref('');
const car = reactive({ vin: '', modelYear: '', make: '', model: '' });
const vinNote = ref('');
watch(customer, async (c) => {
  cars.value = [];
  vehicleId.value = '';
  if (!c) return;
  cars.value = (await api<{ rows: typeof cars.value }>(`/api/service/vehicles?customerId=${c.id}`, { dealershipId: dealershipId.value })).rows;
  vehicleId.value = (appt.value?.vehicle_id && cars.value.some((x) => x.id === appt.value!.vehicle_id) ? appt.value.vehicle_id : cars.value[0]?.id) ?? 'new';
});

// opened from an appointment
const appt = ref<Appointment | null>(null);
if (typeof route.query.appointment === 'string') {
  api<Appointment>(`/api/service/appointments/${route.query.appointment}`, { dealershipId: dealershipId.value }).then((a) => {
    appt.value = a;
    f.concern = a.concern ?? '';
    customer.value = { id: a.customer_id, display_name: a.customer_name, phone: a.phone, email: a.email } as CustomerListRow;
  }).catch(() => (error.value = "Couldn't load the appointment."));
}
const carOptions = computed(() => ({ ...Object.fromEntries(cars.value.map((c) => [c.id, `${c.name} · ${c.vin.slice(-8)}`])), new: 'Another car (enter its VIN)' }));
const needsCar = computed(() => addNew.value || vehicleId.value === 'new' || !vehicleId.value);
watch(() => car.vin.trim().toUpperCase(), async (vin) => {
  if (vin.length !== 17) return;
  vinNote.value = 'Looking up this VIN…';
  try {
    const d = await api<{ modelYear?: number; make?: string; model?: string }>(`/api/vin/${vin}`);
    Object.assign(car, { modelYear: d.modelYear ? String(d.modelYear) : car.modelYear, make: d.make ?? car.make, model: d.model ?? car.model });
    vinNote.value = 'Filled in from the VIN.';
  } catch {
    vinNote.value = '';
  }
});

// lot cars (the API refuses sold ones)
const units = ref<Record<string, string>>({});
const unitId = ref(typeof route.query.unit === 'string' ? route.query.unit : '');
watch(roType, async (t) => {
  if (t !== 'internal' || Object.keys(units.value).length) return;
  // shortcut: the first 100 cars in stock; add a search when lots outgrow that
  const res = await api<{ rows: InventoryRow[] }>('/api/inventory?pageSize=100', { dealershipId: dealershipId.value });
  units.value = Object.fromEntries(res.rows.map((u) => [u.id, `#${u.stock_number} · ${vehicleName(u)}`]));
}, { immediate: true });

const MESSAGES: Record<string, string> = { appointment_not_open: 'That appointment was already cancelled or turned into a repair order.', unit_sold: 'That car is sold: write a customer repair order instead.', not_allowed: "Your role can't write repair orders." };
async function start() {
  errors.value = {};
  error.value = '';
  if (roType.value === 'customer' && !addNew.value && !customer.value) {
    error.value = 'Pick the customer, or add them.';
    return;
  }
  busy.value = true;
  try {
    const body = {
      roType: roType.value, concern: f.concern, appointmentId: roType.value === 'customer' ? appt.value?.id ?? null : null, mileageIn: f.mileageIn ? Number(f.mileageIn) : null, promisedAt: f.promisedAt || null,
      ...(roType.value === 'internal' ? { inventoryUnitId: unitId.value || null } : {
        ...(addNew.value ? { newCustomer: customerBody(newCustomer.value) } : { customerId: customer.value!.id }),
        ...(needsCar.value ? { vehicle: { vin: car.vin, modelYear: Number(car.modelYear), make: car.make, model: car.model } } : { vehicleId: vehicleId.value }),
      }),
    };
    const res = await api<{ id: string }>('/api/service/ros', { dealershipId: dealershipId.value, body });
    await router.push({ name: 'service-ro', params: { id: res.id } });
  } catch (err) {
    errors.value = customerErrors(err);
    if (err instanceof ApiError && err.code === 'invalid_input') {
      for (const i of err.issues as Issue[]) if (!i.path.startsWith('newCustomer')) errors.value[i.path] = i.message;
    }
    error.value = Object.keys(errors.value).length ? 'Check the highlighted fields.' : (err instanceof ApiError && MESSAGES[err.code]) || "Couldn't open the repair order. Try again.";
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <AppShell>
    <div class="mb-4"><RouterLink :to="{ name: 'service' }" class="small">← Service</RouterLink></div>
    <h1 class="h2 mb-6">New repair order</h1>
    <form class="vstack gap-4" style="max-width: 56rem" @submit.prevent="start">
      <DsTabs v-model="roType" :tabs="TYPES" label="Whose car">
        <DsCard v-if="roType === 'customer'" title="Customer and car">
          <div class="vstack gap-4">
            <template v-if="!addNew">
              <div v-if="customer" class="d-flex flex-wrap align-items-center gap-3">
                <strong>{{ customer.display_name }}</strong>
                <span class="fg-3">{{ [showPhone(customer.phone), customer.email].filter(Boolean).join(' · ') }}</span>
                <DsButton variant="text" theme="secondary" size="sm" @click="customer = null">Change</DsButton>
              </div>
              <template v-else>
                <div style="max-width: 360px"><DsSearch v-model="search" label="Find the customer" placeholder="Name, phone or email" /></div>
                <ul v-if="matches.length" class="list-unstyled vstack gap-1 mb-0">
                  <li v-for="m in matches" :key="m.id">
                    <DsButton variant="text" theme="secondary" @click="customer = m">
                      {{ m.display_name }} <span class="fg-3 fw-normal">{{ [showPhone(m.phone), m.email].filter(Boolean).join(' · ') }}</span>
                    </DsButton>
                  </li>
                </ul>
                <p class="small fg-3 mb-0">
                  <template v-if="search.trim().length >= 2 && !matches.length">Nobody matches. </template>
                  <DsButton variant="link" size="sm" @click="addNew = true">Add a new customer</DsButton>
                </p>
              </template>
            </template>
            <template v-else>
              <CustomerFields v-model="newCustomer" :errors="errors" compact />
              <div><DsButton variant="link" size="sm" @click="addNew = false">Find an existing customer instead</DsButton></div>
            </template>

            <div v-if="customer && !addNew" style="max-width: 28rem">
              <DsSelect v-model="vehicleId" label="Car" :options="carOptions" :error="errors.vehicleId" />
            </div>
            <p v-if="appt && !appt.vehicle_id && appt.vehicle_description" class="small mb-0">From the appointment: <strong>{{ appt.vehicle_description }}</strong>. Add its VIN.</p>
            <div v-if="(customer || addNew) && needsCar" class="row g-3">
              <div class="col-12 lg:col-5"><DsInput v-model="car.vin" label="VIN" :maxlength="17" :error="errors['vehicle.vin']" :hint="vinNote || undefined" required /></div>
              <div class="col-12 lg:col-2"><DsInput v-model="car.modelYear" label="Year" inputmode="numeric" :maxlength="4" :error="errors['vehicle.modelYear']" required /></div>
              <div class="col-12 lg:col-2"><DsInput v-model="car.make" label="Make" :maxlength="50" :error="errors['vehicle.make']" required /></div>
              <div class="col-12 lg:col-3"><DsInput v-model="car.model" label="Model" :maxlength="50" :error="errors['vehicle.model']" required /></div>
            </div>
          </div>
        </DsCard>
        <DsCard v-else title="Lot car">
          <div style="max-width: 28rem">
            <DsSelect v-model="unitId" label="Car" placeholder="Pick the car" :options="units" :error="errors.inventoryUnitId" required />
          </div>
          <p class="small fg-3 mt-2 mb-0">The work's cost (labor at your internal rate, parts at cost) is added to the car's cost when the RO is posted.</p>
        </DsCard>
      </DsTabs>

      <DsCard title="The visit">
        <div class="row g-3">
          <div class="col-12">
            <DsInput v-model="f.concern" :label="roType === 'internal' ? 'Work to do' : 'What the customer says'" :rows="3" :maxlength="1000"
              :placeholder="roType === 'internal' ? 'Safety inspection, brakes, detail' : 'Grinding noise from the front when braking'" :error="errors.concern" required />
          </div>
          <div class="col-12 lg:col-4"><DsInput v-model="f.mileageIn" label="Mileage in" inputmode="numeric" :maxlength="7" :error="errors.mileageIn" /></div>
          <div v-if="roType === 'customer'" class="col-12 lg:col-5"><DsInput v-model="f.promisedAt" type="datetime-local" label="Promised for" :error="errors.promisedAt" /></div>
        </div>
      </DsCard>

      <DsAlert v-if="error">{{ error }}</DsAlert>
      <div class="d-flex gap-2">
        <DsButton type="submit" :loading="busy">Open repair order</DsButton>
        <DsButton variant="text" theme="secondary" @click="router.back()">Cancel</DsButton>
      </div>
    </form>
  </AppShell>
</template>
