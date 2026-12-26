<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Book an appointment, or change one: the customer and car (new only), a free time (or any time: staff know the
     shop), how long, the technician, and what the customer says. Lives inside a DsModal; emits saved when done. -->
<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import { dealershipId } from '../../session';
import CustomerFields from '../customers/CustomerFields.vue';
import { customerBody, customerErrors, emptyCustomer, showPhone, type CustomerListRow } from '../customers/customer';
import { LENGTHS, TRANSPORT, todayLocal, whenLabel, type Appointment, type Slot } from './appointments';
import SlotPicker from './SlotPicker.vue';

const props = defineProps<{ appointment?: Appointment | null; start?: { startsAt: string; hours: string; technicianId?: string | null } | null;
  technicians: { id: string; name: string }[] }>();
const emit = defineEmits<{ saved: [id: string]; cancel: [] }>();
const editing = computed(() => !!props.appointment);
const a = props.appointment;

const f = reactive({
  date: (a?.starts_at ?? props.start?.startsAt ?? todayLocal()).slice(0, 10),
  startsAt: a?.starts_at ?? props.start?.startsAt ?? '',
  hours: a?.estimated_hours ? String(Number(a.estimated_hours)) : props.start?.hours ?? '1',
  technicianId: a ? a.technician_id ?? 'none' : props.start?.technicianId ?? 'auto',
  transport: a?.transport ?? '',
  concern: a?.concern ?? '',
  vehicleDescription: a?.vehicle_description ?? '',
  notify: true,
});
const otherTime = ref(false);
const errors = ref<Record<string, string>>({});
const error = ref('');
const busy = ref(false);
const lengths = computed(() => (LENGTHS[f.hours] ? LENGTHS : { ...LENGTHS, [f.hours]: `${f.hours} hours` }));

// customer (new appointments): find them, or add them
const addNew = ref(false);
const search = ref('');
const matches = ref<CustomerListRow[]>([]);
const customer = ref<CustomerListRow | null>(null);
const newCustomer = ref(emptyCustomer());
let timer: ReturnType<typeof setTimeout> | undefined;
watch(search, (q) => {
  clearTimeout(timer);
  if (q.trim().length < 2) return void (matches.value = []);
  timer = setTimeout(async () => {
    matches.value = (await api<{ rows: CustomerListRow[] }>(`/api/customers?pageSize=8&q=${encodeURIComponent(q.trim())}`, { dealershipId: dealershipId.value })).rows;
  }, 250);
});
const cars = ref<{ id: string; name: string; vin: string }[]>([]);
const vehicleId = ref('');
watch(customer, async (c) => {
  cars.value = [];
  vehicleId.value = '';
  if (!c) return;
  cars.value = (await api<{ rows: typeof cars.value }>(`/api/service/vehicles?customerId=${c.id}`, { dealershipId: dealershipId.value })).rows;
  vehicleId.value = cars.value[0]?.id ?? 'other';
});
const carOptions = computed(() => ({ ...Object.fromEntries(cars.value.map((c) => [c.id, `${c.name} · ${c.vin.slice(-8)}`])), other: 'Another car (describe it)' }));
const describeCar = computed(() => (editing.value ? !a?.vehicle_id : addNew.value || vehicleId.value === 'other' || !vehicleId.value));

// free times for the day and length; moving an appointment doesn't count it against itself
const slots = ref<Slot[]>([]);
const closed = ref(false);
const loadingSlots = ref(false);
watch(() => [f.date, f.hours], async () => {
  if (!f.date) return;
  loadingSlots.value = true;
  try {
    const skip = a ? `&skip=${a.id}` : '';
    const r = await api<{ open: boolean; slots: Slot[] }>(`/api/service/availability?date=${f.date}&hours=${f.hours}${skip}`, { dealershipId: dealershipId.value });
    slots.value = r.slots;
    closed.value = !r.open;
  } finally {
    loadingSlots.value = false;
  }
}, { immediate: true });
// a time picked on another day doesn't carry over
watch(() => f.date, (d) => { if (!f.startsAt.startsWith(d)) f.startsAt = ''; });
const picked = computed(() => slots.value.find((s) => s.startsAt === f.startsAt));
const techOptions = computed(() => {
  const free = new Set(picked.value?.technicians?.map((t) => t.id) ?? []);
  const label = (t: { id: string; name: string }) => (picked.value && !free.has(t.id) ? `${t.name} (busy or off then)` : t.name);
  return { ...(editing.value ? {} : { auto: 'The first one free' }), none: 'No one yet', ...Object.fromEntries(props.technicians.map((t) => [t.id, label(t)])) };
});

const MESSAGES: Record<string, string> = { appointment_converted: 'The repair order is open, so this appointment can no longer change.', not_allowed: "Your role can't book appointments." };
async function save() {
  errors.value = {};
  error.value = '';
  if (!f.startsAt) return void (error.value = 'Pick a time.');
  if (!editing.value && !addNew.value && !customer.value) return void (error.value = 'Pick the customer, or add them.');
  busy.value = true;
  try {
    const common = {
      startsAt: f.startsAt, estimatedHours: f.hours, concern: f.concern, transport: f.transport || null, notify: f.notify,
      ...(f.technicianId !== 'auto' && { technicianId: f.technicianId === 'none' ? null : f.technicianId }),
      ...(describeCar.value && { vehicleDescription: f.vehicleDescription }),
    };
    if (editing.value) {
      await api(`/api/service/appointments/${a!.id}`, { dealershipId: dealershipId.value, body: common });
      emit('saved', a!.id);
    } else {
      const r = await api<{ id: string }>('/api/service/appointments', {
        dealershipId: dealershipId.value,
        body: {
          ...common,
          ...(addNew.value ? { newCustomer: customerBody(newCustomer.value) } : { customerId: customer.value!.id }),
          ...(!describeCar.value && { vehicleId: vehicleId.value }),
        },
      });
      emit('saved', r.id);
    }
  } catch (err) {
    errors.value = customerErrors(err);
    if (err instanceof ApiError && err.code === 'invalid_input') {
      for (const i of err.issues as Issue[]) if (!i.path.startsWith('newCustomer')) errors.value[i.path] = i.message;
    }
    error.value = Object.keys(errors.value).length ? 'Check the highlighted fields.' : (err instanceof ApiError && MESSAGES[err.code]) || "Couldn't save the appointment. Try again.";
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <form class="vstack gap-4" @submit.prevent="save">
    <template v-if="!editing">
      <section class="vstack gap-3">
        <template v-if="!addNew">
          <div v-if="customer" class="d-flex flex-wrap align-items-center gap-3">
            <strong>{{ customer.display_name }}</strong>
            <span class="fg-3">{{ [showPhone(customer.phone), customer.email].filter(Boolean).join(' · ') }}</span>
            <DsButton variant="text" theme="secondary" size="sm" @click="customer = null">Change</DsButton>
          </div>
          <template v-else>
            <DsSearch v-model="search" label="Find the customer" placeholder="Name, phone or email" />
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
        <DsSelect v-if="customer && !addNew" v-model="vehicleId" label="Car" :options="carOptions" :error="errors.vehicleId" />
      </section>
    </template>
    <div v-else class="small"><strong>{{ a!.customer_name }}</strong> <span class="fg-3">{{ a!.vehicle }}</span></div>

    <DsInput v-if="(customer || addNew || editing) && describeCar" v-model="f.vehicleDescription" label="The car" placeholder="2016 Honda Civic, silver"
      hint="Add the VIN when you open the repair order." :maxlength="100" :error="errors.vehicleDescription" required />

    <section class="vstack gap-3">
      <div class="grid grid-cols-1 gap-3 md:grid-cols-2">
        <DsDate v-model="f.date" label="Day" required />
        <DsSelect v-model="f.hours" label="How long" :options="lengths" :error="errors.estimatedHours" />
      </div>
      <SlotPicker v-if="!otherTime" v-model="f.startsAt" :slots="slots" :loading="loadingSlots" :closed="closed" show-techs />
      <DsInput v-else v-model="f.startsAt" type="datetime-local" label="Time" hint="Any time, even when no one shows as free." :error="errors.startsAt" required />
      <div class="small">
        <span v-if="editing && f.startsAt" class="fg-3 me-2">{{ whenLabel(f.startsAt) }}.</span>
        <DsButton variant="link" size="sm" @click="otherTime = !otherTime">{{ otherTime ? 'Pick from the free times' : 'Another time' }}</DsButton>
      </div>
    </section>

    <div class="grid grid-cols-1 gap-3 md:grid-cols-2">
      <DsSelect v-model="f.technicianId" label="Technician" :options="techOptions" :error="errors.technicianId" />
      <DsSelect v-model="f.transport" label="Getting here" placeholder="Not asked" :options="TRANSPORT" />
    </div>
    <DsInput v-model="f.concern" label="What the customer says" :rows="3" :maxlength="1000" placeholder="Oil change, and a squeak from the front brakes" :error="errors.concern" required />
    <DsCheckbox v-model="f.notify" :label="editing ? 'Text or email them if the time changes' : 'Text or email them a confirmation'"
      hint="With their link to change or cancel. Goes out on the channels turned on under Integrations." />

    <DsAlert v-if="error">{{ error }}</DsAlert>
    <div class="d-flex gap-2">
      <DsButton type="submit" :loading="busy">{{ editing ? 'Save changes' : 'Book appointment' }}</DsButton>
      <DsButton variant="text" theme="secondary" @click="emit('cancel')">Cancel</DsButton>
    </div>
  </form>
</template>
