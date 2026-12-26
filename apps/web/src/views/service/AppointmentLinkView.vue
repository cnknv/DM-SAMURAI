<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Public: a customer's own appointment, from the link in their text or email (/appointment/<token>). They can see
     it, move it to another free time, or cancel it. The link is signed; it shows only what they need. -->
<script setup lang="ts">
import { formatPhone } from '@dmsamurai/shared/phone';
import { ref, watch } from 'vue';
import { useRoute } from 'vue-router';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsDate from '../../components/ds/DsDate.vue';
import PublicLayout from '../../layouts/PublicLayout.vue';
import { addDays, todayLocal, whenLabel, type Slot } from './appointments';
import SlotPicker from './SlotPicker.vue';

interface View {
  startsAt: string; status: string; vehicle: string; concern: string | null; canChange: boolean;
  dealership: { name: string; phone: string | null; address: string }; bookingOpen: boolean; bookingId: string;
}
const STATUS: Record<string, string> = {
  scheduled: "You're booked", confirmed: "You're booked", arrived: "You're checked in", converted: "We're working on your car",
  cancelled: 'This appointment is cancelled', no_show: 'We missed you',
};
const route = useRoute();
const token = String(route.params.token);
const v = ref<View | null>(null);
const missing = ref(false);
const note = ref(route.query.booked ? 'Booked. We sent you a text with this link; keep it to change or cancel.' : '');
const error = ref('');
const moving = ref(false);
const confirmCancel = ref(false);
const day = ref('');
const slots = ref<Slot[]>([]);
const loading = ref(false);
const pick = ref('');
const busy = ref(false);

api<View>(`/api/public/appointments/${token}`).then((r) => {
  v.value = r;
  document.title = `Your appointment · ${r.dealership.name}`;
}).catch(() => (missing.value = true));

watch(day, async (d) => {
  pick.value = '';
  if (!d) return;
  loading.value = true;
  try {
    slots.value = (await api<{ slots: Slot[] }>(`/api/public/appointments/${token}/slots?date=${d}`)).slots;
  } catch {
    slots.value = [];
  } finally {
    loading.value = false;
  }
});
function startMove() {
  moving.value = true;
  confirmCancel.value = false;
  day.value = v.value!.startsAt.slice(0, 10) < todayLocal() ? todayLocal() : v.value!.startsAt.slice(0, 10);
}
async function act(path: 'reschedule' | 'cancel') {
  error.value = '';
  busy.value = true;
  try {
    v.value = await api<View>(`/api/public/appointments/${token}/${path}`, { body: path === 'reschedule' ? { startsAt: pick.value } : {} });
    note.value = path === 'reschedule' ? 'Moved. We sent you a text with the new time.' : 'Cancelled. We sent you a text to confirm.';
    moving.value = false;
    confirmCancel.value = false;
  } catch (err) {
    error.value = err instanceof ApiError && err.code === 'slot_taken' ? 'Someone just took that time. Pick another one.'
      : err instanceof ApiError && err.code === 'cannot_change' ? 'This appointment can no longer be changed online. Please call us.'
        : "That didn't go through. Try again, or call us.";
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <PublicLayout :name="v?.dealership.name" :phone="v?.dealership.phone ? formatPhone(v.dealership.phone) : null" :address="v?.dealership.address">
    <div v-if="missing" class="vstack gap-2">
      <h1 class="h3 mb-0">We can't find that appointment</h1>
      <p class="fg-3 mb-0">Check the link in your text or email, or call the shop.</p>
    </div>
    <div v-else-if="v" class="vstack gap-4">
      <DsAlert v-if="note" theme="success">{{ note }}</DsAlert>
      <div>
        <h1 class="h3 mb-1">{{ STATUS[v.status] ?? 'Your appointment' }}</h1>
        <p class="lead mb-0">{{ whenLabel(v.startsAt) }}</p>
      </div>
      <DsCard>
        <dl class="row mb-0">
          <dt class="col-4">Car</dt><dd class="col-8">{{ v.vehicle || '—' }}</dd>
          <dt class="col-4">What it needs</dt><dd class="col-8 mb-0" style="white-space: pre-wrap">{{ v.concern }}</dd>
        </dl>
      </DsCard>

      <template v-if="v.canChange">
        <div v-if="!moving && !confirmCancel" class="d-flex flex-wrap gap-2">
          <DsButton @click="startMove">Change the time</DsButton>
          <DsButton variant="outline" theme="danger" @click="confirmCancel = true">Cancel the appointment</DsButton>
        </div>
        <DsCard v-if="moving" title="Pick a new time">
          <div class="vstack gap-3">
            <div style="max-width: 14rem"><DsDate v-model="day" label="Day" :min="todayLocal()" :max="addDays(todayLocal(), 60)" /></div>
            <SlotPicker v-model="pick" :slots="slots" :loading="loading" />
            <div class="d-flex flex-wrap gap-2">
              <DsButton :disabled="!pick" :loading="busy" @click="act('reschedule')">{{ pick ? `Move to ${whenLabel(pick)}` : 'Move' }}</DsButton>
              <DsButton variant="text" theme="secondary" @click="moving = false">Keep the time I have</DsButton>
            </div>
          </div>
        </DsCard>
        <DsCard v-if="confirmCancel" title="Cancel this appointment?">
          <div class="d-flex flex-wrap gap-2">
            <DsButton theme="danger" :loading="busy" @click="act('cancel')">Yes, cancel it</DsButton>
            <DsButton variant="text" theme="secondary" @click="confirmCancel = false">No, keep it</DsButton>
          </div>
        </DsCard>
      </template>
      <p v-else-if="['cancelled', 'no_show'].includes(v.status)" class="mb-0">
        <RouterLink v-if="v.bookingOpen" :to="{ name: 'book', params: { dealershipId: v.bookingId } }">Book a new appointment</RouterLink>
        <template v-else>Call us to book a new one.</template>
      </p>
      <p v-else class="small fg-3 mb-0">Questions? Call us{{ v.dealership.phone ? ` at ${formatPhone(v.dealership.phone)}` : '' }}.</p>
      <DsAlert v-if="error">{{ error }}</DsAlert>
    </div>
    <p v-else class="fg-3">Loading…</p>
  </PublicLayout>
</template>
