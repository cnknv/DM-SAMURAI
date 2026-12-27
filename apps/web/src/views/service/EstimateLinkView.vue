<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Public: the customer's repair estimate, from the link in their text or email (/estimate/<token>). They approve or
     decline each job waiting for approval and type their name; the shop sees it on the repair order. Prices only: no
     costs, no technician notes. Mobile-first: most people open it on their phone. -->
<script setup lang="ts">
import { formatPhone } from '@dmsamurai/shared/phone';
import { computed, reactive, ref } from 'vue';
import { useRoute } from 'vue-router';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsInput from '../../components/ds/DsInput.vue';
import { formatMoney } from '../../format';
import PublicLayout from '../../layouts/PublicLayout.vue';

interface Job { id: string; lineCode: string; status: 'recommended' | 'approved' | 'declined' | 'completed'; complaint: string; price: string }
interface View {
  dealership: { name: string; phone: string | null }; roNumber: string; status: string; vehicle: string; customer: string;
  authorizedAt: string | null; authorizedBy: string | null; jobs: Job[]; approved: string; total: string; taxNote: boolean; canApprove: boolean;
}
const DONE: Record<string, string> = { approved: 'Approved', declined: 'Declined', completed: 'Done' };
const route = useRoute();
const token = String(route.params.token);
const v = ref<View | null>(null);
const missing = ref(false);
const answer = reactive<Record<string, 'approve' | 'decline'>>({});
const name = ref('');
const error = ref('');
const nameError = ref('');
const note = ref('');
const busy = ref(false);

const waiting = computed(() => v.value?.jobs.filter((j) => j.status === 'recommended') ?? []);
const answered = computed(() => waiting.value.every((j) => answer[j.id]));

api<View>(`/api/public/estimates/${token}`).then((r) => {
  v.value = r;
  document.title = `Your estimate · ${r.dealership.name}`;
}).catch(() => (missing.value = true));

async function send() {
  error.value = nameError.value = '';
  if (!answered.value) return void (error.value = 'Approve or decline each job first.');
  busy.value = true;
  try {
    const ids = (a: 'approve' | 'decline') => waiting.value.filter((j) => answer[j.id] === a).map((j) => j.id);
    v.value = await api<View>(`/api/public/estimates/${token}/approve`, { body: { approve: ids('approve'), decline: ids('decline'), name: name.value } });
    note.value = ids('approve').length ? "Thanks. We've got your approval and will get to work." : "Thanks. We won't do that work; we'll call you about picking up your car.";
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') nameError.value = err.issues.find((i) => i.path === 'name')?.message ?? '';
    error.value = err instanceof ApiError && err.code === 'cannot_change' ? 'This estimate changed or was already answered. Please call us.'
      : nameError.value ? '' : "That didn't go through. Try again, or call us.";
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <PublicLayout :name="v?.dealership.name" :phone="v?.dealership.phone ? formatPhone(v.dealership.phone) : null">
    <div v-if="missing" class="vstack gap-2">
      <h1 class="h3 mb-0">We can't find that estimate</h1>
      <p class="fg-3 mb-0">Check the link in your text or email, or call the shop.</p>
    </div>
    <div v-else-if="v" class="vstack gap-4">
      <DsAlert v-if="note" theme="success">{{ note }}</DsAlert>
      <div>
        <h1 class="h3 mb-1">Your estimate</h1>
        <p class="mb-0 fg-3">{{ v.vehicle }} · repair order {{ v.roNumber }}</p>
      </div>

      <DsCard v-for="j in v.jobs" :key="j.id">
        <div class="vstack gap-3">
          <div class="d-flex justify-content-between gap-3 align-items-start">
            <div>
              <div class="small fg-3">Job {{ j.lineCode }}</div>
              <div class="fw-semibold" style="white-space: pre-wrap">{{ j.complaint || 'Work recommended by the shop' }}</div>
            </div>
            <div class="text-end">
              <div class="fw-semibold">{{ formatMoney(j.price) }}</div>
              <DsBadge v-if="DONE[j.status]" :theme="j.status === 'declined' ? 'secondary' : 'success'">{{ DONE[j.status] }}</DsBadge>
            </div>
          </div>
          <div v-if="v.canApprove && j.status === 'recommended'" class="d-flex gap-2" role="group" :aria-label="`Job ${j.lineCode}`">
            <DsButton class="flex-fill" :variant="answer[j.id] === 'approve' ? 'solid' : 'outline'" :aria-pressed="answer[j.id] === 'approve'"
              :icon="answer[j.id] === 'approve' ? 'finalize' : undefined" @click="answer[j.id] = 'approve'">
              {{ answer[j.id] === 'approve' ? 'Approving' : 'Approve' }}</DsButton>
            <DsButton class="flex-fill" theme="danger" :variant="answer[j.id] === 'decline' ? 'solid' : 'outline'" :aria-pressed="answer[j.id] === 'decline'"
              :icon="answer[j.id] === 'decline' ? 'cancel' : undefined" @click="answer[j.id] = 'decline'">
              {{ answer[j.id] === 'decline' ? 'Declining' : 'Decline' }}</DsButton>
          </div>
        </div>
      </DsCard>

      <DsCard>
        <dl class="row mb-0">
          <template v-if="v.canApprove">
            <dt class="col-7">If you approve everything</dt><dd class="col-5 text-end">{{ formatMoney(v.total) }}</dd>
          </template>
          <dt class="col-7">Approved so far</dt><dd class="col-5 text-end mb-0">{{ formatMoney(v.approved) }}</dd>
        </dl>
        <p class="small fg-3 mb-0 mt-2">{{ v.taxNote ? 'Totals include sales tax.' : 'Prices before any sales tax.' }} Labor and parts may change if we find more; we'll ask you first.</p>
        <p v-if="v.authorizedBy && !v.canApprove" class="small fg-3 mb-0 mt-2">Approved by {{ v.authorizedBy }}.</p>
      </DsCard>

      <form v-if="v.canApprove" class="vstack gap-3" @submit.prevent="send">
        <DsInput v-model="name" label="Your full name" autocomplete="name" :error="nameError" required
          hint="Typing your name is your signature for the work you approve." />
        <DsAlert v-if="error" class="mb-0">{{ error }}</DsAlert>
        <div><DsButton type="submit" size="lg" :loading="busy" :disabled="!answered">Send my answer</DsButton></div>
      </form>
      <p v-else-if="!note" class="mb-0">Nothing is waiting for your approval. Questions? Call us.</p>
    </div>
  </PublicLayout>
</template>
