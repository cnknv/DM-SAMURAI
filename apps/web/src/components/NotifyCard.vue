<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- "Texts and emails" card: send a notice now on the ticked channels (Text / Email), each channel's result with why it
     wasn't sent and a link to fix it, and every message sent so far. Used on the loan page and the customer page (visits).
     The default slot goes at the top (the loan page puts the customer's text consent there). -->
<script setup lang="ts">
import { computed, onBeforeUnmount, reactive, ref, watch } from 'vue';
import type { RouteLocationRaw } from 'vue-router';
import { api, ApiError } from '../api';
import { formatMoment } from '../format';
import { dealershipId } from '../session';
import { MESSAGE_STATUS, messageTone, MISSING_VALUE, whyNotSent } from '../views/loans/loan';
import DsAlert from './ds/DsAlert.vue';
import DsBadge from './ds/DsBadge.vue';
import DsButton from './ds/DsButton.vue';
import DsCard from './ds/DsCard.vue';
import DsCheckbox from './ds/DsCheckbox.vue';
import DsTable from './ds/DsTable.vue';

export interface NotifyInfo {
  messages: { id: string; channel: string; purpose: string; to_address: string; status: string; blocked_reason: string | null;
    error_message: string | null; subject: string | null; body: string; queued_at: string; scheduled_for: string | null; sent_at: string | null;
    sent_by: string | null }[];
  reachable: { sms: boolean; email: boolean };
  doNotContact: boolean;
  channelsOn: { sms: boolean; email: boolean };
  rooftopPhone: boolean;
}
const props = defineProps<{
  info: NotifyInfo;
  sendUrl: string;                       // POST { notice, channels }
  messagesUrl: string;                   // GET { messages }: re-checked while some are still going out
  notices: Record<string, string>;       // notice → label (buttons and the message list)
  customerId: string;                    // for "Open customer"
  unavailable?: Record<string, string>;  // notice → why it can't be sent now (button disabled, reason shown)
  smsHint?: string;                      // e.g. "Reminders and past-due texts need their yes"
  errors?: Record<string, string>;       // extra API error codes → words
}>();
const emit = defineEmits<{ sent: [] }>();

// the message list re-checks itself every few seconds while something is waiting to go out, then stops
// (after 2 minutes too, e.g. if the worker is down: the Refresh button still works)
const messages = ref(props.info.messages);
const refreshing = ref(false);
const PENDING = ['queued', 'sending'];
let timer: ReturnType<typeof setTimeout> | undefined;
let checks = 0;
function scheduleCheck() {
  clearTimeout(timer);
  if (checks < 30 && messages.value.some((m) => PENDING.includes(m.status))) timer = setTimeout(() => void refresh(false), 4000);
}
async function refresh(byHand = true) {
  if (byHand) checks = 0;
  checks++;
  refreshing.value = byHand;
  try {
    messages.value = (await api<{ messages: NotifyInfo['messages'] }>(props.messagesUrl, { dealershipId: dealershipId.value })).messages;
  } catch { /* keep what's shown; the next check or Refresh tries again */ } finally {
    refreshing.value = false;
    scheduleCheck();
  }
}
watch(() => props.info.messages, (m) => { messages.value = m; checks = 0; scheduleCheck(); }, { immediate: true });
onBeforeUnmount(() => clearTimeout(timer));

type SendResult = { channel: string; status: string; blockedReason: string | null; scheduledFor: string | null };
const note = reactive({ busy: '', error: '', errorFix: '', notice: '', results: [] as SendResult[], pick: { sms: true, email: true } });

// where to fix a send problem: the rooftop, its integrations, or the customer
function fixLink(problem: string): { to: RouteLocationRaw; label: string } | null {
  if (['dealership.phone', 'dealership.name'].includes(problem)) return { to: { name: 'rooftop' }, label: 'Open Rooftop' };
  if (['not_configured', 'a2p_not_approved'].includes(problem)) return { to: { name: 'rooftop-integrations' }, label: 'Open Integrations' };
  if (['customer.first_name', 'no_address', 'do_not_contact'].includes(problem))
    return { to: { name: 'customer', params: { id: props.customerId } }, label: 'Open customer' };
  return null;
}
const ERRORS: Record<string, string> = {
  do_not_contact: 'This customer is marked "do not contact", so nothing was sent. Change it on their customer page if that\'s wrong.',
  bad_input: 'Tick Text, Email or both, then press a Send button.',
};
// a channel can be ticked when the customer has an address for it; the hint says why not, or what to expect
function channelHint(channel: 'sms' | 'email'): string {
  if (!props.info.reachable[channel]) return channel === 'sms' ? 'No mobile number on file' : 'No email address on file';
  if (!props.info.channelsOn[channel]) return channel === 'sms' ? "Texting isn't set up yet" : "Email isn't set up yet";
  return channel === 'sms' ? props.smsHint ?? '' : '';
}
async function sendNow(notice: string) {
  const channels = (['sms', 'email'] as const).filter((c) => note.pick[c] && props.info.reachable[c]);
  Object.assign(note, { error: '', errorFix: '', notice, results: [] });
  if (!channels.length) { note.error = ERRORS.bad_input!; return; }
  note.busy = notice;
  try {
    note.results = (await api<{ sent: SendResult[] }>(props.sendUrl, { dealershipId: dealershipId.value, body: { notice, channels } })).sent;
    emit('sent');
  } catch (err) {
    if (err instanceof ApiError) note.errorFix = err.code === 'template_incomplete' ? String(err.body.missing) : err.code;
    note.error = !(err instanceof ApiError) ? "Couldn't reach the server. Check your connection and try again."
      : err.code === 'template_incomplete'
        ? MISSING_VALUE[String(err.body.missing)] ?? `The message needs a value that's missing (${String(err.body.missing ?? 'unknown')}).`
        : props.errors?.[err.code] ?? ERRORS[err.code] ?? `Couldn't send (${err.code}). Try again; if it keeps happening, tell your administrator.`;
  } finally {
    note.busy = '';
  }
}
// why a button is off: once if every button is off for the same reason, else per notice
const unavailableLines = computed(() => {
  const u = Object.entries(props.unavailable ?? {});
  const reasons = new Set(u.map(([, why]) => why));
  return u.length === Object.keys(props.notices).length && reasons.size === 1 ? [...reasons] : u.map(([k, why]) => `${props.notices[k]}: ${why}`);
});
const resultLabel = (x: SendResult) => x.status === 'blocked' ? 'Not sent' : x.status === 'scheduled' ? 'Scheduled' : 'On its way';
const resultTone = (x: SendResult) => messageTone(x.status === 'blocked' ? 'blocked' : x.status === 'scheduled' ? 'scheduled' : 'sent');
const messageCols = [{ key: 'queued_at', label: 'When' }, { key: 'purpose', label: 'What' }, { key: 'to_address', label: 'To' }, { key: 'status', label: 'Status' }];
</script>

<template>
  <DsCard title="Texts and emails">
    <div class="vstack gap-4">
      <slot />
      <DsAlert v-if="info.doNotContact" theme="warning" class="mb-0">
        This customer is marked "do not contact": no texts or emails go out, automatic or by hand.
      </DsAlert>
      <DsAlert v-else-if="!info.rooftopPhone" theme="warning" class="mb-0">
        The rooftop has no phone number. Every text and email tells customers to call it, so nothing can be sent, by hand or
        automatically, until you add it under <RouterLink :to="{ name: 'rooftop' }">Rooftop</RouterLink>.
      </DsAlert>
      <fieldset v-else class="vstack gap-3">
        <legend class="fw-semibold mb-0">Send now</legend>
        <div class="d-flex flex-wrap gap-5">
          <DsCheckbox v-model="note.pick.sms" label="Text" :hint="channelHint('sms')" :disabled="!info.reachable.sms" />
          <DsCheckbox v-model="note.pick.email" label="Email" :hint="channelHint('email')" :disabled="!info.reachable.email" />
        </div>
        <div class="d-flex flex-wrap gap-2">
          <DsButton v-for="(label, k) in notices" :key="k" variant="outline" size="sm" :loading="note.busy === k"
            :disabled="!!note.busy || unavailable?.[k] !== undefined" @click="sendNow(k)">Send {{ label.toLowerCase() }}</DsButton>
        </div>
        <p v-for="line in unavailableLines" :key="line" class="small fg-3 mb-0">{{ line }}</p>
      </fieldset>
      <DsAlert v-if="note.error" class="mb-0">
        {{ note.error }}
        <RouterLink v-if="fixLink(note.errorFix)" :to="fixLink(note.errorFix)!.to" class="ms-1">{{ fixLink(note.errorFix)!.label }}</RouterLink>
      </DsAlert>
      <div v-if="note.results.length" class="vstack gap-2">
        <div class="small fw-semibold">{{ notices[note.notice] }}:</div>
        <div v-for="x in note.results" :key="x.channel" class="d-flex flex-wrap align-items-baseline gap-2">
          <span style="min-width: 3.5rem">{{ x.channel === 'sms' ? 'Text' : 'Email' }}</span>
          <DsBadge v-bind="resultTone(x)">{{ resultLabel(x) }}</DsBadge>
          <span class="small fg-3">
            <template v-if="x.status === 'blocked'">
              {{ whyNotSent(x.channel, x.blockedReason) }}
              <RouterLink v-if="fixLink(x.blockedReason ?? '')" :to="fixLink(x.blockedReason ?? '')!.to" class="ms-1">{{ fixLink(x.blockedReason ?? '')!.label }}</RouterLink>
            </template>
            <template v-else-if="x.status === 'scheduled' && x.scheduledFor">Held for quiet hours; goes out {{ formatMoment(x.scheduledFor) }}.</template>
            <template v-else>Goes out within a few seconds. Its delivery status shows in the list below.</template>
          </span>
        </div>
      </div>
      <div class="d-flex justify-content-end">
        <DsButton variant="text" size="sm" :loading="refreshing" @click="refresh()">Refresh</DsButton>
      </div>
      <DsTable :columns="messageCols" :rows="messages" row-key="id" empty="Nothing sent yet.">
        <template #cell-queued_at="{ row }"><span class="text-nowrap">{{ formatMoment(row.sent_at ?? row.queued_at) }}</span></template>
        <template #cell-purpose="{ row }">
          {{ row.channel === 'sms' ? 'Text' : 'Email' }}: {{ notices[row.purpose] ?? row.purpose }}
          <span class="fg-3 small">{{ row.sent_by ? '(sent by staff)' : '(automatic)' }}</span>
          <details class="small"><summary class="fg-3">Message</summary><div v-if="row.subject" class="fw-semibold">{{ row.subject }}</div><div style="white-space: pre-line">{{ row.body }}</div></details>
        </template>
        <template #cell-status="{ row }">
          <DsBadge v-bind="messageTone(row.status)">{{ MESSAGE_STATUS[row.status] ?? row.status }}</DsBadge>
          <div v-if="row.status === 'blocked'" class="small fg-3">{{ whyNotSent(row.channel, row.blocked_reason) }}</div>
          <div v-else-if="row.status === 'scheduled' && row.scheduled_for" class="small fg-3">After quiet hours: {{ formatMoment(row.scheduled_for) }}</div>
          <div v-else-if="row.error_message" class="small fg-3">{{ row.error_message }}</div>
        </template>
      </DsTable>
    </div>
  </DsCard>
</template>
