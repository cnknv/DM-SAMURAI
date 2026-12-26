<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Rooftop → Service hours: when the shop is open, when each technician works, and online booking. Appointments
     can be booked when a technician who works that time is free. Saved on its own, apart from the rooftop form. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsTabs from '../../components/ds/DsTabs.vue';
import { dealershipId } from '../../session';
import { WEEKDAYS } from '../service/appointments';

interface Day { open: boolean; from: string; to: string }
interface Schedule {
  hours: { weekday: number; opens: string; closes: string }[];
  technicians: { id: string; name: string; hours: { weekday: number; starts: string; ends: string }[] }[];
  onlineBooking: boolean; bookingUrl: string; canEdit: boolean;
}
const week = (rows: { weekday: number; from: string; to: string }[]): Day[] =>
  WEEKDAYS.map((_, i) => {
    const r = rows.find((x) => x.weekday === i + 1);
    return r ? { open: true, from: r.from, to: r.to } : { open: false, from: '08:00', to: '17:00' };
  });

const shop = ref<Day[]>([]);
const techs = ref<{ id: string; name: string; days: Day[] }[]>([]);
const tech = ref('');
const online = ref(false);
const bookingUrl = ref('');
const canEdit = ref(false);
const loaded = ref(false);
const error = ref('');
const errors = ref<Record<string, string>>({});
const saved = ref(false);
const busy = ref(false);
const copied = ref(false);
const techTabs = computed(() => Object.fromEntries(techs.value.map((t) => [t.id, t.name])));
const current = computed(() => techs.value.find((t) => t.id === tech.value));

async function load() {
  loaded.value = false;
  try {
    const s = await api<Schedule>('/api/service/schedule', { dealershipId: dealershipId.value });
    shop.value = week(s.hours.map((h) => ({ weekday: h.weekday, from: h.opens, to: h.closes })));
    techs.value = s.technicians.map((t) => ({ id: t.id, name: t.name, days: week(t.hours.map((h) => ({ weekday: h.weekday, from: h.starts, to: h.ends }))) }));
    tech.value = techs.value[0]?.id ?? '';
    online.value = s.onlineBooking;
    bookingUrl.value = s.bookingUrl;
    canEdit.value = s.canEdit;
    loaded.value = true;
  } catch {
    error.value = "Couldn't load the service hours.";
  }
}
watch(dealershipId, load, { immediate: true });

/** a technician works the shop's hours */
function sameAsShop() {
  if (current.value) current.value.days = shop.value.map((d) => ({ ...d }));
}

const days = (d: Day[]) => d.map((x, i) => ({ ...x, weekday: i + 1 })).filter((x) => x.open);
async function save() {
  error.value = '';
  errors.value = {};
  saved.value = false;
  busy.value = true;
  try {
    await api('/api/service/schedule', {
      dealershipId: dealershipId.value,
      body: {
        hours: days(shop.value).map((d) => ({ weekday: d.weekday, opens: d.from, closes: d.to })),
        technicians: techs.value.map((t) => ({ id: t.id, hours: days(t.days).map((d) => ({ weekday: d.weekday, starts: d.from, ends: d.to })) })),
        onlineBooking: online.value,
      },
    });
    saved.value = true;
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') {
      errors.value = Object.fromEntries((err.issues as Issue[]).map((i) => [i.path, i.message]));
      error.value = 'Check the times: each day has to end after it starts.';
    } else {
      error.value = err instanceof ApiError && err.status === 403 ? 'Only owners and managers can change service hours.' : 'Saving failed. Try again.';
    }
  } finally {
    busy.value = false;
  }
}
async function copy() {
  await navigator.clipboard.writeText(bookingUrl.value);
  copied.value = true;
  setTimeout(() => (copied.value = false), 2000);
}
</script>

<template>
  <DsCard title="Service hours and appointments">
    <p v-if="!loaded && !error" class="fg-3 mb-0">Loading…</p>
    <div v-else-if="loaded" class="vstack gap-5">
      <section>
        <h3 class="h6">When the shop is open</h3>
        <div v-for="(d, i) in shop" :key="i" class="d-flex flex-wrap align-items-end gap-3 mb-2">
          <div style="width: 9rem"><DsCheckbox v-model="d.open" :label="WEEKDAYS[i]!" :disabled="!canEdit" /></div>
          <template v-if="d.open">
            <div style="width: 9rem"><DsInput v-model="d.from" type="time" :label="`${WEEKDAYS[i]} opens`" hide-label :readonly="!canEdit" required /></div>
            <span class="pb-2 fg-3">to</span>
            <div style="width: 9rem"><DsInput v-model="d.to" type="time" :label="`${WEEKDAYS[i]} closes`" hide-label :readonly="!canEdit" required /></div>
          </template>
          <span v-else class="pb-2 fg-3 small">Closed</span>
        </div>
      </section>

      <section>
        <h3 class="h6">When each technician works</h3>
        <p v-if="!techs.length" class="small fg-3 mb-0">
          No technicians yet. Give someone the Technician role under Admin → Users; until then no time shows as free.
        </p>
        <DsTabs v-else v-model="tech" :tabs="techTabs" label="Technicians">
          <div v-if="current" class="pt-3">
            <DsButton v-if="canEdit" variant="text" size="sm" class="mb-2" @click="sameAsShop">Same as the shop's hours</DsButton>
            <div v-for="(d, i) in current.days" :key="i" class="d-flex flex-wrap align-items-end gap-3 mb-2">
              <div style="width: 9rem"><DsCheckbox v-model="d.open" :label="WEEKDAYS[i]!" :disabled="!canEdit" /></div>
              <template v-if="d.open">
                <div style="width: 9rem"><DsInput v-model="d.from" type="time" :label="`${current.name} starts ${WEEKDAYS[i]}`" hide-label :readonly="!canEdit" required /></div>
                <span class="pb-2 fg-3">to</span>
                <div style="width: 9rem"><DsInput v-model="d.to" type="time" :label="`${current.name} ends ${WEEKDAYS[i]}`" hide-label :readonly="!canEdit" required /></div>
              </template>
              <span v-else class="pb-2 fg-3 small">Off</span>
            </div>
          </div>
        </DsTabs>
      </section>

      <section class="vstack gap-2">
        <h3 class="h6 mb-0">Online booking</h3>
        <DsCheckbox v-model="online" switch :disabled="!canEdit" label="Customers can book online"
          hint="A page where anyone can pick a free time. Put the link on your website. Customers always get their own link to change or cancel." />
        <div v-if="online" class="d-flex flex-wrap align-items-center gap-2">
          <code class="small">{{ bookingUrl }}</code>
          <DsButton variant="text" size="sm" icon="copy" @click="copy">{{ copied ? 'Copied' : 'Copy link' }}</DsButton>
        </div>
      </section>

      <div v-if="canEdit" class="d-flex align-items-center gap-3">
        <DsButton :loading="busy" @click="save">Save service hours</DsButton>
        <span v-if="saved" class="small fg-success">Saved.</span>
      </div>
      <p v-else class="small fg-3 mb-0">Only owners and managers can change these.</p>
    </div>
    <DsAlert v-if="error" class="mt-3">{{ error }}</DsAlert>
  </DsCard>
</template>
