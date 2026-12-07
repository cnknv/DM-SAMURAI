<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Integrations: send one real test message through comm.send() and the worker, and show what happened to it. -->
<script setup lang="ts">
import { onBeforeUnmount, reactive } from 'vue';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsInput from '../../components/ds/DsInput.vue';
import { dealershipId } from '../../session';

const props = defineProps<{ channel: 'sms' | 'email' }>();
interface Outcome { id: string; status: string; blockedReason: string | null }
interface Status { status: string; blockedReason: string | null; error: string | null }

const what = props.channel === 'sms' ? 'texting' : 'email';
const REASONS: Record<string, string> = {
  not_configured: props.channel === 'sms'
    ? 'Not sent: turn on texting, save the Twilio settings and add a sending number first.'
    : 'Not sent: turn on email and save its settings first.',
  suppressed: 'Not sent: this address is on the do-not-contact list (it opted out or bounced).',
};
const t = reactive({ to: '', error: '', busy: false, result: null as null | { theme: 'success' | 'danger' | 'info' | 'warning'; text: string } });
let timer: ReturnType<typeof setTimeout> | undefined;
onBeforeUnmount(() => clearTimeout(timer));

function show(s: Status) {
  if (s.status === 'blocked') t.result = { theme: 'warning', text: REASONS[s.blockedReason ?? ''] ?? `Not sent (${s.blockedReason}).` };
  else if (['sent', 'delivered', 'opened', 'clicked'].includes(s.status)) {
    t.result = { theme: 'success', text: `Sent. It should arrive in a moment: ${what} works.` };
  } else if (s.status === 'failed') t.result = { theme: 'danger', text: `Not sent: ${s.error ?? 'the provider refused it.'}` };
  else if (s.error) t.result = { theme: 'warning', text: `Couldn't send yet: ${s.error} Trying again in a few minutes.` };
  else return false; // still queued or sending
  return true;
}

async function sendTest() {
  clearTimeout(timer);
  t.busy = true; t.error = ''; t.result = null;
  try {
    const out = await api<Outcome>(`/api/admin/integrations/${props.channel}/send-test`, { dealershipId: dealershipId.value, body: { to: t.to } });
    if (show({ ...out, error: null })) return;
    t.result = { theme: 'info', text: 'Queued. Sending…' };
    // the worker picks queued messages up every few seconds
    let tries = 0;
    const poll = async () => {
      const s = await api<Status>(`/api/admin/integrations/messages/${out.id}`, { dealershipId: dealershipId.value }).catch(() => null);
      if (s && show(s)) return;
      if (++tries < 15) timer = setTimeout(poll, 2000);
      else t.result = { theme: 'warning', text: "Still waiting to send. Is the worker running? (docker compose ps worker)" };
    };
    timer = setTimeout(poll, 2000);
  } catch (err) {
    t.error = err instanceof ApiError && err.issues.length ? err.issues[0]!.message : "Couldn't send. Try again.";
  } finally {
    t.busy = false;
  }
}
</script>

<template>
  <form class="vstack gap-3" @submit.prevent="sendTest">
    <div class="d-flex flex-wrap align-items-end gap-2">
      <DsInput v-model="t.to" class="flex-grow-1" style="max-width: 22rem"
        :label="channel === 'sms' ? 'Send a test text to' : 'Send a test email to'"
        :type="channel === 'sms' ? 'text' : 'email'" :inputmode="channel === 'sms' ? 'tel' : 'email'"
        :placeholder="channel === 'sms' ? '(512) 555-0100' : 'you@example.com'" :error="t.error" />
      <DsButton type="submit" variant="outline" theme="secondary" :icon="channel" :loading="t.busy">Send test</DsButton>
    </div>
    <DsAlert v-if="t.result" :theme="t.result.theme">{{ t.result.text }}</DsAlert>
  </form>
</template>
