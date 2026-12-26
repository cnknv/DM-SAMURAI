<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Public: book a service appointment online at /book/<rooftop id>, when the rooftop has turned online booking on.
     Pick a day and a free time, say who you are and what the car needs; then you land on your own appointment page. -->
<script setup lang="ts">
import { formatPhone } from '@dmsamurai/shared/phone';
import { reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import PublicLayout from '../../layouts/PublicLayout.vue';
import { addDays, todayLocal, whenLabel, type Slot } from './appointments';
import SlotPicker from './SlotPicker.vue';

interface Rooftop { name: string; phone: string | null; address_line1: string | null; city: string | null; state: string | null; postal_code: string | null }
const route = useRoute();
const router = useRouter();
const id = String(route.params.dealershipId);
const shop = ref<Rooftop | null>(null);
const missing = ref(false);
const day = ref(todayLocal());
const slots = ref<Slot[]>([]);
const loading = ref(false);
const f = reactive({ startsAt: '', firstName: '', lastName: '', phone: '', email: '', vehicle: '', concern: '' });
const errors = ref<Record<string, string>>({});
const error = ref('');
const busy = ref(false);

api<Rooftop>(`/api/public/book/${id}`).then((r) => {
  shop.value = r;
  document.title = `Book service · ${r.name}`;
}).catch(() => (missing.value = true));

watch(day, async (d) => {
  f.startsAt = '';
  if (!d) return;
  loading.value = true;
  try {
    slots.value = (await api<{ slots: Slot[] }>(`/api/public/book/${id}/slots?date=${d}`)).slots;
  } catch {
    slots.value = [];
  } finally {
    loading.value = false;
  }
}, { immediate: true });

const MESSAGES: Record<string, string> = {
  slot_taken: 'Someone just took that time. Pick another one.',
  too_many_bookings: 'We have several bookings from you already. Please call us to book more.',
};
async function book() {
  errors.value = {};
  error.value = '';
  if (!f.startsAt) return void (error.value = 'Pick a time.');
  busy.value = true;
  try {
    const r = await api<{ token: string }>(`/api/public/book/${id}`, { body: f });
    await router.replace({ name: 'appointment-link', params: { token: r.token }, query: { booked: '1' } });
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') {
      errors.value = Object.fromEntries((err.issues as Issue[]).map((i) => [i.path, i.message]));
      error.value = 'Check the highlighted fields.';
    } else {
      error.value = (err instanceof ApiError && MESSAGES[err.code]) || "That didn't go through. Try again, or call us.";
    }
    if (err instanceof ApiError && err.code === 'slot_taken') {
      const d = day.value;
      day.value = '';
      day.value = d; // reload the free times
    }
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <PublicLayout :name="shop?.name" :phone="shop?.phone ? formatPhone(shop.phone) : null"
    :address="shop ? [shop.address_line1, shop.city, [shop.state, shop.postal_code].filter(Boolean).join(' ')].filter(Boolean).join(', ') : null">
    <div v-if="missing" class="vstack gap-2">
      <h1 class="h3 mb-0">Online booking isn't available</h1>
      <p class="fg-3 mb-0">This shop doesn't take appointments online. Please call them to book.</p>
    </div>
    <form v-else-if="shop" class="vstack gap-5" @submit.prevent="book">
      <div>
        <h1 class="h3 mb-1">Book a service appointment</h1>
        <p class="fg-3 mb-0">Pick a day and a time, then tell us about your car.</p>
      </div>
      <section class="vstack gap-3">
        <div style="max-width: 14rem"><DsDate v-model="day" label="Day" :min="todayLocal()" :max="addDays(todayLocal(), 60)" required /></div>
        <SlotPicker v-model="f.startsAt" :slots="slots" :loading="loading" />
      </section>
      <section class="vstack gap-3">
        <div class="grid grid-cols-1 gap-3 md:grid-cols-2">
          <DsInput v-model="f.firstName" label="First name" autocomplete="given-name" :maxlength="50" :error="errors.firstName" required />
          <DsInput v-model="f.lastName" label="Last name" autocomplete="family-name" :maxlength="50" :error="errors.lastName" required />
          <DsInput v-model="f.phone" label="Mobile phone" autocomplete="tel" inputmode="tel" :maxlength="30" :error="errors.phone" required />
          <DsInput v-model="f.email" label="Email (optional)" type="email" autocomplete="email" :maxlength="200" :error="errors.email" />
        </div>
        <DsInput v-model="f.vehicle" label="Your car" placeholder="2016 Honda Civic" :maxlength="100" :error="errors.vehicle" required />
        <DsInput v-model="f.concern" label="What does it need?" :rows="3" :maxlength="1000" placeholder="Oil change, and the brakes squeak" :error="errors.concern" required />
      </section>
      <p class="small fg-3 mb-0">We'll text you about this appointment, with a link to change or cancel it. Reply STOP to opt out.</p>
      <DsAlert v-if="error">{{ error }}</DsAlert>
      <div class="d-flex flex-wrap align-items-center gap-3">
        <DsButton type="submit" :loading="busy">Book{{ f.startsAt ? ` for ${whenLabel(f.startsAt)}` : '' }}</DsButton>
      </div>
    </form>
    <p v-else class="fg-3">Loading…</p>
  </PublicLayout>
</template>
