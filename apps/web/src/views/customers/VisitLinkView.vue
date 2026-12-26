<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Public: a lead's showroom visit, from the link in their text or email (/visit/<token>). They can see it, move it
     to another time, or cancel it. The link is signed; it shows only the time and the rooftop. -->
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
import { addDays, todayLocal, whenLabel, type Slot } from '../service/appointments';
import SlotPicker from '../service/SlotPicker.vue';

interface View {
  startsAt: string | null; status: string; canChange: boolean;
  dealership: { name: string; phone: string | null; address: string };
}
const route = useRoute();
const token = String(route.params.token);
const v = ref<View | null>(null);
const missing = ref(false);
const note = ref('');
const error = ref('');
const moving = ref(false);
const confirmCancel = ref(false);
const day = ref('');
const slots = ref<Slot[]>([]);
const loading = ref(false);
const pick = ref('');
const busy = ref(false);

api<View>(`/api/public/visits/${token}`).then((r) => {
  v.value = r;
  document.title = `Your visit · ${r.dealership.name}`;
}).catch(() => (missing.value = true));

watch(day, async (d) => {
  pick.value = '';
  if (!d) return;
  loading.value = true;
  try {
    slots.value = (await api<{ slots: Slot[] }>(`/api/public/visits/${token}/slots?date=${d}`)).slots;
  } catch {
    slots.value = [];
  } finally {
    loading.value = false;
  }
});
function startMove() {
  moving.value = true;
  confirmCancel.value = false;
  const at = v.value!.startsAt?.slice(0, 10) ?? '';
  day.value = at < todayLocal() ? todayLocal() : at;
}
async function act(path: 'reschedule' | 'cancel') {
  error.value = '';
  busy.value = true;
  try {
    v.value = await api<View>(`/api/public/visits/${token}/${path}`, { body: path === 'reschedule' ? { startsAt: pick.value } : {} });
    note.value = path === 'reschedule' ? 'Moved. We sent you a text with the new time.' : "Cancelled. We'll be in touch; call us any time to set a new one.";
    moving.value = false;
    confirmCancel.value = false;
  } catch (err) {
    error.value = err instanceof ApiError && err.code === 'slot_taken' ? "That time isn't available. Pick another one."
      : err instanceof ApiError && err.code === 'cannot_change' ? 'This visit can no longer be changed online. Please call us.'
        : "That didn't go through. Try again, or call us.";
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <PublicLayout :name="v?.dealership.name" :phone="v?.dealership.phone ? formatPhone(v.dealership.phone) : null" :address="v?.dealership.address">
    <div v-if="missing" class="vstack gap-2">
      <h1 class="h3 mb-0">We can't find that visit</h1>
      <p class="fg-3 mb-0">Check the link in your text or email, or call us.</p>
    </div>
    <div v-else-if="v" class="vstack gap-4">
      <DsAlert v-if="note" theme="success">{{ note }}</DsAlert>
      <div>
        <h1 class="h3 mb-1">{{ v.canChange ? "You're all set" : v.startsAt ? 'Your visit' : 'No visit scheduled' }}</h1>
        <p v-if="v.startsAt" class="lead mb-0">{{ whenLabel(v.startsAt) }}</p>
      </div>

      <template v-if="v.canChange">
        <div v-if="!moving && !confirmCancel" class="d-flex flex-wrap gap-2">
          <DsButton @click="startMove">Change the time</DsButton>
          <DsButton variant="outline" theme="danger" @click="confirmCancel = true">Cancel the visit</DsButton>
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
        <DsCard v-if="confirmCancel" title="Cancel this visit?">
          <div class="d-flex flex-wrap gap-2">
            <DsButton theme="danger" :loading="busy" @click="act('cancel')">Yes, cancel it</DsButton>
            <DsButton variant="text" theme="secondary" @click="confirmCancel = false">No, keep it</DsButton>
          </div>
        </DsCard>
      </template>
      <p v-else class="small fg-3 mb-0">Questions, or want a new time? Call us{{ v.dealership.phone ? ` at ${formatPhone(v.dealership.phone)}` : '' }}.</p>
      <DsAlert v-if="error">{{ error }}</DsAlert>
    </div>
    <p v-else class="fg-3">Loading…</p>
  </PublicLayout>
</template>
