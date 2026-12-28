<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- One car's titles (the one from whoever sold it to us, and once sold the buyer's) and its temp tag.
     On the car's page and the deal's page. Hidden for roles that don't work deals (the API answers 403). -->
<script setup lang="ts">
import { addDays, daysBetween } from '@dmsamurai/shared/dates';
import { US_STATES } from '@dmsamurai/shared/us';
import { computed, reactive, ref, watch } from 'vue';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsModal from '../../components/ds/DsModal.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import { formatDate } from '../../format';
import { dealershipId } from '../../session';
import { toneBadge } from '../inventory/inventory';
import { INBOUND_STATUS, OUTBOUND_STATUS, tagLeft, TITLE_TONE } from './titles';

const props = defineProps<{ unitId: string }>();

interface Title {
  id: string; direction: 'inbound' | 'outbound'; status: string; title_state: string | null; title_number: string | null;
  lienholder: string | null; problem_note: string | null; tracking_number: string | null;
  received_at: string | null; sent_at: string | null; completed_at: string | null;
}
interface Tag { id: string; tag_number: string; issued_on: string; expires_on: string; state_reference: string | null; voided_at: string | null; void_reason: string | null }
interface Data {
  today: string; tempTagDays: number; canEdit: boolean; canIssueTag: boolean; canVoidTag: boolean;
  inbound: Title | null; outbound: Title | null; deal: { id: string; deal_number: string } | null; tags: Tag[];
}
const data = ref<Data | null>(null);
const hidden = ref(false);
const error = ref('');

async function load() {
  if (!dealershipId.value) return;
  error.value = '';
  try {
    data.value = await api<Data>(`/api/titles/unit/${props.unitId}`, { dealershipId: dealershipId.value });
  } catch (err) {
    if (err instanceof ApiError && err.status === 403) hidden.value = true;
    else error.value = "Couldn't load the title.";
  }
}
watch(() => [props.unitId, dealershipId.value], load, { immediate: true });

const live = computed(() => data.value?.tags.find((t) => !t.voided_at) ?? null);
const voided = computed(() => data.value?.tags.filter((t) => t.voided_at) ?? []);
const left = computed(() => (live.value && data.value ? tagLeft(daysBetween(data.value.today, live.value.expires_on)) : null));
const states = Object.fromEntries(Object.keys(US_STATES).map((s) => [s, s]));
const toErrors = (err: unknown): Record<string, string> => (err instanceof ApiError && err.issues.length
  ? Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]))
  : { form: err instanceof ApiError && err.code === 'not_sold' ? 'The car has to be sold (contract signed) first.'
    : err instanceof ApiError && err.code === 'live_tag_exists' ? 'This sale already has a temp tag. Void it first to issue a replacement.'
      : "Couldn't save. Try again." });

// ---- edit a title ----
const edit = reactive({
  open: false, direction: 'inbound' as 'inbound' | 'outbound', errors: {} as Record<string, string>, busy: false,
  f: { status: 'pending', titleState: '', titleNumber: '', lienholder: '', problemNote: '', trackingNumber: '' },
});
function openEdit(direction: 'inbound' | 'outbound') {
  const t = data.value?.[direction];
  Object.assign(edit, { open: true, direction, errors: {} });
  edit.f = {
    status: t?.status ?? 'pending', titleState: t?.title_state ?? '', titleNumber: t?.title_number ?? '',
    lienholder: t?.lienholder ?? '', problemNote: t?.problem_note ?? '', trackingNumber: t?.tracking_number ?? '',
  };
}
async function saveTitle() {
  edit.busy = true;
  edit.errors = {};
  try {
    await api(`/api/titles/unit/${props.unitId}`, { dealershipId: dealershipId.value, body: { direction: edit.direction, ...edit.f } });
    edit.open = false;
    await load();
  } catch (err) {
    edit.errors = toErrors(err);
  } finally {
    edit.busy = false;
  }
}

// ---- issue / void a temp tag ----
const issue = reactive({ open: false, errors: {} as Record<string, string>, busy: false, f: { tagNumber: '', issuedOn: '', expiresOn: '', stateReference: '' } });
function openIssue() {
  const d = data.value!;
  Object.assign(issue, { open: true, errors: {} });
  issue.f = { tagNumber: '', issuedOn: d.today, expiresOn: addDays(d.today, d.tempTagDays), stateReference: '' };
}
// moving the issue day moves the expiry with it
watch(() => issue.f.issuedOn, (day, was) => {
  if (data.value && day && was && issue.f.expiresOn === addDays(was, data.value.tempTagDays)) issue.f.expiresOn = addDays(day, data.value.tempTagDays);
});
async function issueTag() {
  issue.busy = true;
  issue.errors = {};
  try {
    await api(`/api/deals/${data.value!.deal!.id}/temp-tags`, { dealershipId: dealershipId.value, body: { ...issue.f, expiresOn: issue.f.expiresOn || null } });
    issue.open = false;
    await load();
  } catch (err) {
    issue.errors = toErrors(err);
  } finally {
    issue.busy = false;
  }
}
const voiding = reactive({ open: false, reason: '', error: '', busy: false });
async function voidTag() {
  voiding.busy = true;
  voiding.error = '';
  try {
    await api(`/api/temp-tags/${live.value!.id}/void`, { dealershipId: dealershipId.value, body: { reason: voiding.reason } });
    voiding.open = false;
    await load();
  } catch (err) {
    voiding.error = err instanceof ApiError && err.issues.length ? err.issues[0]!.message : "Couldn't void the tag.";
  } finally {
    voiding.busy = false;
  }
}
const statusOptions = computed(() => (edit.direction === 'inbound' ? INBOUND_STATUS : OUTBOUND_STATUS));
const label = (t: Title | null, dir: 'inbound' | 'outbound') =>
  (dir === 'inbound' ? INBOUND_STATUS : OUTBOUND_STATUS)[(t?.status ?? 'pending') as keyof typeof INBOUND_STATUS & keyof typeof OUTBOUND_STATUS] ?? t?.status;
</script>

<template>
  <DsCard v-if="!hidden" title="Title & temp tag">
    <p v-if="error" class="fg-danger mb-0">{{ error }}</p>
    <p v-else-if="!data" class="fg-3 mb-0">Loading…</p>
    <div v-else class="vstack gap-4">
      <section v-for="dir in (data.deal ? ['inbound', 'outbound'] as const : ['inbound'] as const)" :key="dir" class="vstack gap-1">
        <div class="d-flex align-items-center gap-2">
          <h3 class="h6 mb-0">{{ dir === 'inbound' ? 'Our title' : "Buyer's title" }}</h3>
          <DsBadge v-bind="toneBadge(TITLE_TONE[data[dir]?.status ?? 'pending'] ?? 'neutral')">{{ label(data[dir], dir) }}</DsBadge>
          <DsButton v-if="data.canEdit" class="ms-auto" size="sm" variant="text" icon="edit" @click="openEdit(dir)">Update</DsButton>
        </div>
        <p class="small fg-3 mb-0">{{ dir === 'inbound' ? 'From whoever sold the car to us.' : 'Sent to the DMV in the buyer\'s name.' }}</p>
        <dl v-if="data[dir]" class="small mb-0 vstack gap-1 mt-1">
          <div v-if="data[dir]!.title_number" class="d-flex gap-2"><dt class="fw-normal fg-3">Title #</dt><dd class="mb-0">{{ data[dir]!.title_state }} {{ data[dir]!.title_number }}</dd></div>
          <div v-if="data[dir]!.lienholder" class="d-flex gap-2"><dt class="fw-normal fg-3">Lienholder</dt><dd class="mb-0">{{ data[dir]!.lienholder }}</dd></div>
          <div v-if="data[dir]!.received_at" class="d-flex gap-2"><dt class="fw-normal fg-3">Received</dt><dd class="mb-0">{{ formatDate(data[dir]!.received_at) }}</dd></div>
          <div v-if="data[dir]!.sent_at" class="d-flex gap-2"><dt class="fw-normal fg-3">Sent</dt><dd class="mb-0">{{ formatDate(data[dir]!.sent_at) }}</dd></div>
          <div v-if="data[dir]!.completed_at" class="d-flex gap-2"><dt class="fw-normal fg-3">Done</dt><dd class="mb-0">{{ formatDate(data[dir]!.completed_at) }}</dd></div>
          <div v-if="data[dir]!.tracking_number" class="d-flex gap-2"><dt class="fw-normal fg-3">Tracking #</dt><dd class="mb-0">{{ data[dir]!.tracking_number }}</dd></div>
          <div v-if="data[dir]!.problem_note" class="fg-danger">{{ data[dir]!.problem_note }}</div>
        </dl>
      </section>

      <section v-if="data.deal" class="vstack gap-1">
        <div class="d-flex align-items-center gap-2">
          <h3 class="h6 mb-0">Temp tag</h3>
          <DsBadge v-if="left" v-bind="toneBadge(left.tone)">{{ left.text }}</DsBadge>
          <DsButton v-if="!live && data.canIssueTag" class="ms-auto" size="sm" variant="text" icon="add" @click="openIssue">Issue tag</DsButton>
          <DsButton v-else-if="live && data.canVoidTag" class="ms-auto" size="sm" variant="text" theme="danger"
                    @click="Object.assign(voiding, { open: true, reason: '', error: '' })">Void</DsButton>
        </div>
        <p v-if="live" class="mb-0"><span class="id">{{ live.tag_number }}</span>
          <span class="small fg-3"> · {{ formatDate(live.issued_on) }} to {{ formatDate(live.expires_on) }}</span>
          <span v-if="live.state_reference" class="small fg-3"> · state ref {{ live.state_reference }}</span></p>
        <p v-else class="small fg-3 mb-0">No temp tag on this sale.</p>
        <p v-for="t in voided" :key="t.id" class="small fg-3 mb-0"><s>{{ t.tag_number }}</s> voided: {{ t.void_reason }}</p>
      </section>
    </div>

    <DsModal v-model="edit.open" :title="edit.direction === 'inbound' ? 'Our title' : 'Buyer\'s title'">
      <form id="title-form" class="vstack gap-3" @submit.prevent="saveTitle">
        <DsAlert v-if="edit.errors.form">{{ edit.errors.form }}</DsAlert>
        <DsSelect v-model="edit.f.status" label="Where it is" :options="statusOptions" :error="edit.errors.status" />
        <DsInput v-if="edit.f.status === 'problem'" v-model="edit.f.problemNote" label="What's wrong" :maxlength="500" :error="edit.errors.problemNote" required />
        <div class="row g-3">
          <div class="col-12 md:col-4"><DsSelect v-model="edit.f.titleState" label="State" :options="states" placeholder="—" :error="edit.errors.titleState" /></div>
          <div class="col-12 md:col-8"><DsInput v-model="edit.f.titleNumber" label="Title #" :maxlength="30" :error="edit.errors.titleNumber" /></div>
        </div>
        <DsInput v-model="edit.f.lienholder" label="Lienholder" :maxlength="100"
                 :hint="edit.direction === 'inbound' ? 'A lien still on it: the seller\'s lender' : 'Who goes on the new title as lienholder: you (in-house loan) or the lender'" />
        <DsInput v-if="edit.direction === 'outbound'" v-model="edit.f.trackingNumber" label="Tracking #" :maxlength="60" hint="If you mailed it" />
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" data-bs-dismiss="dialog">Cancel</DsButton>
        <DsButton type="submit" form="title-form" :loading="edit.busy">Save</DsButton>
      </template>
    </DsModal>

    <DsModal v-model="issue.open" title="Issue temp tag">
      <form id="tag-form" class="vstack gap-3" @submit.prevent="issueTag">
        <DsAlert v-if="issue.errors.form">{{ issue.errors.form }}</DsAlert>
        <DsInput v-model="issue.f.tagNumber" label="Tag #" :maxlength="20" hint="The number on the tag (or from your state's e-tag site)" :error="issue.errors.tagNumber" required />
        <div class="row g-3">
          <div class="col-12 md:col-6"><DsDate v-model="issue.f.issuedOn" label="Issued" :error="issue.errors.issuedOn" required /></div>
          <div class="col-12 md:col-6"><DsDate v-model="issue.f.expiresOn" label="Expires" :hint="`${data?.tempTagDays} days (Rooftop settings)`" :error="issue.errors.expiresOn" required /></div>
        </div>
        <DsInput v-model="issue.f.stateReference" label="State reference #" :maxlength="60" hint="Optional: the confirmation # from the state system" />
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" data-bs-dismiss="dialog">Cancel</DsButton>
        <DsButton type="submit" form="tag-form" :loading="issue.busy">Issue</DsButton>
      </template>
    </DsModal>

    <DsModal v-model="voiding.open" :title="`Void tag ${live?.tag_number ?? ''}`" size="sm">
      <form id="void-form" class="vstack gap-3" @submit.prevent="voidTag">
        <DsAlert v-if="voiding.error">{{ voiding.error }}</DsAlert>
        <DsInput v-model="voiding.reason" label="Why" :maxlength="200" hint="Lost, damaged, misprinted, deal unwound…" required />
      </form>
      <template #footer>
        <DsButton variant="text" theme="secondary" data-bs-dismiss="dialog">Cancel</DsButton>
        <DsButton type="submit" form="void-form" theme="danger" :loading="voiding.busy">Void tag</DsButton>
      </template>
    </DsModal>
  </DsCard>
</template>
