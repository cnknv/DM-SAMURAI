<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Admin → Integrations (owners): email (SMTP or SendGrid), texting (Twilio) and the Facebook feed for the selected rooftop.
     Saved secrets never come back from the API: only their last 4 characters, as a hint. -->
<script setup lang="ts">
import { formatPhone } from '@dmsamurai/shared/phone';
import { computed, reactive, ref, watch } from 'vue';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsIcon from '../../components/ds/DsIcon.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatMoment } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, me, sellsCars } from '../../session';
import FacebookFeedCard from './FacebookFeedCard.vue';
import TestSend from './TestSend.vue';

interface Status { status: 'unverified' | 'active' | 'failed' | 'disabled'; lastVerifiedAt: string | null; lastError: string | null }
interface Sender {
  id: string; label: string; phone_e164: string; twilio_phone_sid: string | null; a2p_brand_status: string | null;
  a2p_campaign_status: string | null; a2p_use_case: string | null; is_active: boolean; [key: string]: unknown;
}
interface Data {
  email: {
    enabled: boolean; provider: 'smtp' | 'sendgrid';
    from: { name: string | null; email: string | null; replyTo: string | null; domainVerified: boolean } | null;
    smtp: ({ host: string; port: number; security: 'starttls' | 'tls' | 'none'; user: string; passwordHint: string | null } & Status) | null;
    sendgrid: ({ keyHint: string } & Status) | null;
    webhookPublicKey: string | null;
    serverDefaults: { smtp: boolean; sendgrid: boolean };
  };
  sms: {
    enabled: boolean; twilio: ({ accountSid: string; messagingServiceSid: string | null; tokenHint: string } & Status) | null;
    serverDefault: boolean; senders: Sender[]; defaultSenderId: string | null;
  };
  notifications: { auto: string[]; reminderDays: number; visitReminderHours: number; maintenanceMonths: number; pastDueDays: number[]; quietStart: string; quietEnd: string; rooftopPhone: boolean;
    channelsOn: { sms: boolean; email: boolean } };
}
interface TestResult { ok: boolean; error: string | null; warnings: string[]; usingServerDefault: boolean; accountName: string | null }

const SECURITY = { starttls: 'STARTTLS (usually port 587)', tls: 'TLS (usually port 465)', none: 'None (not recommended)' };
const A2P = { not_started: 'Not started', pending: 'Pending', approved: 'Approved', failed: 'Failed' };

const rooftopName = computed(() => me.value?.dealerships.find((d) => d.id === dealershipId.value)?.name ?? 'this rooftop');
const data = ref<Data | null>(null);
const loadError = ref('');
async function load() {
  loadError.value = '';
  try {
    data.value = await api<Data>('/api/admin/integrations', { dealershipId: dealershipId.value });
    fillEmail();
    fillSms();
    Object.assign(notif, { ...data.value.notifications, reminderDays: String(data.value.notifications.reminderDays),
      visitReminderHours: String(data.value.notifications.visitReminderHours), maintenanceMonths: String(data.value.notifications.maintenanceMonths), error: '', saved: false });
  } catch (err) {
    loadError.value = err instanceof ApiError && err.code === 'two_factor_required'
      ? 'Turn on two-factor sign-in first (account menu → Two-factor sign-in).' : "Couldn't load the integrations.";
  }
}

// loan notices that go out on their own (the worker's hourly loan run, and a receipt with each payment)
const REMINDER_DAYS = { 1: '1 day before', 2: '2 days before', 3: '3 days before', 5: '5 days before', 7: '7 days before' };
const PAST_DUE_CHOICES = [1, 3, 5, 7, 10, 15, 20, 30, 45, 60];
const VISIT_HOURS = { 1: '1 hour before', 2: '2 hours before', 3: '3 hours before', 4: '4 hours before', 24: '1 day before', 48: '2 days before' };
const NOTICE_ROWS = [
  { key: 'payment_receipt', label: 'Payment receipt', when: 'Right after a payment is taken' },
  { key: 'payment_reminder', label: 'Payment reminder', when: '' },
  { key: 'past_due_notice', label: 'Past-due notice', when: '' },
  { key: 'appointment_confirmation', label: 'Appointment confirmation', when: 'When a showroom visit or service appointment is booked or moved' },
  { key: 'appointment_reminder', label: 'Appointment reminder', when: '' },
  { key: 'vehicle_ready', label: 'Vehicle ready', when: 'When a repair order is marked done' },
  { key: 'maintenance_reminder', label: 'Maintenance reminder', when: '' },
];
const MAINT_MONTHS = { 3: '3 months after a visit', 4: '4 months after a visit', 6: '6 months after a visit', 9: '9 months after a visit', 12: '12 months after a visit' };
const noticeCols = [{ key: 'label', label: 'Notification' }, { key: 'when', label: 'When' }, { key: 'sms', label: 'Text' }, { key: 'email', label: 'Email' }];
const notif = reactive({ auto: [] as string[], reminderDays: '2', visitReminderHours: '24', maintenanceMonths: '6', pastDueDays: [] as number[], quietStart: '', quietEnd: '', busy: false, error: '', saved: false });
const autoOn = (notice: string, channel: string) => notif.auto.includes(`${notice}.${channel}`);
const setAuto = (notice: string, channel: string, on: boolean) => {
  const k = `${notice}.${channel}`;
  notif.auto = on ? [...notif.auto, k] : notif.auto.filter((x) => x !== k);
};
const togglePastDue = (d: number, on: boolean) => {
  notif.pastDueDays = on ? [...notif.pastDueDays, d].sort((a, b) => a - b) : notif.pastDueDays.filter((x) => x !== d);
};
async function saveNotifications() {
  Object.assign(notif, { error: '', saved: false });
  if (!notif.pastDueDays.length) { notif.error = 'Pick at least one day for past-due notices (untick Text and Email to turn them off).'; return; }
  notif.busy = true;
  try {
    await api('/api/admin/integrations/notifications', { dealershipId: dealershipId.value,
      body: { auto: notif.auto, reminderDays: Number(notif.reminderDays), visitReminderHours: Number(notif.visitReminderHours), maintenanceMonths: Number(notif.maintenanceMonths), pastDueDays: notif.pastDueDays } });
    notif.saved = true;
  } catch {
    notif.error = "Couldn't save. Try again.";
  } finally {
    notif.busy = false;
  }
}

/** badge for one provider: its own settings' status, else the server's defaults, else not connected */
function badge(s: Status | null, serverDefault: boolean) {
  if (s?.status === 'active') return { theme: 'success' as const, text: 'Connected' };
  if (s?.status === 'failed') return { theme: 'danger' as const, text: 'Test failed' };
  if (s) return { theme: 'warning' as const, text: 'Not tested yet' };
  if (serverDefault) return { theme: 'info' as const, text: "Using the server's settings" };
  return { theme: 'secondary' as const, text: 'Not connected' };
}
// where the providers reach this server (the address it's opened at)
const webhookBase = window.location.origin;
const issuesToErrors = (issues: Issue[]) => Object.fromEntries(issues.map((i) => [i.path, i.message]));

// ---------------- email ----------------
const email = reactive({
  enabled: false, provider: 'smtp' as 'smtp' | 'sendgrid', fromName: '', fromEmail: '', replyTo: '',
  smtp: { host: '', port: '587', security: 'starttls' as 'starttls' | 'tls' | 'none', user: '', password: '' },
  apiKey: '', webhookKey: '', errors: {} as Record<string, string>, busy: false, result: null as TestResult | null, error: '',
});
function fillEmail() {
  const e = data.value!.email;
  Object.assign(email, {
    enabled: e.enabled, provider: e.provider, fromName: e.from?.name ?? '', fromEmail: e.from?.email ?? '', replyTo: e.from?.replyTo ?? '',
    apiKey: '', webhookKey: e.webhookPublicKey ?? '', errors: {}, error: '',
  });
  Object.assign(email.smtp, e.smtp ? { host: e.smtp.host, port: String(e.smtp.port), security: e.smtp.security, user: e.smtp.user, password: '' }
    : { host: '', port: '587', security: 'starttls', user: '', password: '' });
}
const emailStatus = computed(() => data.value && (email.provider === 'smtp'
  ? { b: badge(data.value.email.smtp, data.value.email.serverDefaults.smtp), s: data.value.email.smtp }
  : { b: badge(data.value.email.sendgrid, data.value.email.serverDefaults.sendgrid), s: data.value.email.sendgrid }));
const emailSaved = computed(() => !!(email.provider === 'smtp' ? data.value?.email.smtp : data.value?.email.sendgrid));

async function saveEmail() {
  email.busy = true; email.errors = {}; email.error = ''; email.result = null;
  try {
    await api('/api/admin/integrations/email', {
      dealershipId: dealershipId.value,
      body: {
        enabled: email.enabled, provider: email.provider, fromName: email.fromName, fromEmail: email.fromEmail, replyTo: email.replyTo,
        smtp: email.provider === 'smtp'
          ? { host: email.smtp.host, port: Number(email.smtp.port), security: email.smtp.security, user: email.smtp.user, password: email.smtp.password || undefined }
          : undefined,
        sendgrid: email.provider === 'sendgrid' ? { apiKey: email.apiKey || undefined, webhookPublicKey: email.webhookKey } : undefined,
      },
    });
    email.result = await api<TestResult>(`/api/admin/integrations/${email.provider}/test`, { body: {}, dealershipId: dealershipId.value });
    await load();
  } catch (err) {
    if (err instanceof ApiError && err.issues.length) email.errors = issuesToErrors(err.issues);
    else email.error = err instanceof ApiError && err.code === 'not_configured' ? 'Saved. Enter the settings to test the connection.' : "Couldn't save. Try again.";
  } finally {
    email.busy = false;
  }
}
async function removeEmail() {
  email.busy = true; email.result = null;
  try {
    await api(`/api/admin/integrations/${email.provider}/remove`, { body: {}, dealershipId: dealershipId.value });
    await load();
  } finally {
    email.busy = false;
  }
}

// ---------------- texting ----------------
const sms = reactive({
  enabled: false, accountSid: '', authToken: '', messagingServiceSid: '',
  errors: {} as Record<string, string>, busy: false, result: null as TestResult | null, error: '',
});
function fillSms() {
  const t = data.value!.sms.twilio;
  Object.assign(sms, { enabled: data.value!.sms.enabled, accountSid: t?.accountSid ?? '', authToken: '', messagingServiceSid: t?.messagingServiceSid ?? '', errors: {}, error: '' });
}
const smsBadge = computed(() => data.value && badge(data.value.sms.twilio, data.value.sms.serverDefault));

async function saveSms() {
  sms.busy = true; sms.errors = {}; sms.error = ''; sms.result = null;
  try {
    const useOwn = !!(sms.accountSid || sms.authToken || data.value?.sms.twilio);
    await api('/api/admin/integrations/sms', {
      dealershipId: dealershipId.value,
      body: {
        enabled: sms.enabled,
        twilio: useOwn ? { accountSid: sms.accountSid, authToken: sms.authToken || undefined, messagingServiceSid: sms.messagingServiceSid } : null,
      },
    });
    sms.result = await api<TestResult>('/api/admin/integrations/twilio/test', { body: {}, dealershipId: dealershipId.value });
    await load();
  } catch (err) {
    if (err instanceof ApiError && err.issues.length) sms.errors = issuesToErrors(err.issues);
    else if (err instanceof ApiError && err.code === 'not_configured') { sms.error = 'Saved. Enter your Twilio details to connect.'; await load(); }
    else sms.error = "Couldn't save. Try again.";
  } finally {
    sms.busy = false;
  }
}
async function removeTwilio() {
  sms.busy = true; sms.result = null;
  try {
    await api('/api/admin/integrations/twilio/remove', { body: {}, dealershipId: dealershipId.value });
    await load();
  } finally {
    sms.busy = false;
  }
}

// ---------------- sending numbers ----------------
const senderColumns = [
  { key: 'label', label: 'Number' },
  { key: 'twilio', label: 'On Twilio account' },
  { key: 'brand', label: 'A2P brand' },
  { key: 'campaign', label: 'A2P campaign' },
  { key: 'actions', label: '', align: 'end' as const },
];
const blankSender = () => ({ id: '', label: '', phone: '', a2pBrandStatus: 'not_started', a2pCampaignStatus: 'not_started', a2pUseCase: '', isActive: true });
const sender = reactive({ open: false, ...blankSender(), errors: {} as Record<string, string>, busy: false });
function editSender(s?: Sender) {
  Object.assign(sender, blankSender(), { open: true, errors: {} }, s ? {
    id: s.id, label: s.label, phone: formatPhone(s.phone_e164), a2pBrandStatus: s.a2p_brand_status ?? 'not_started',
    a2pCampaignStatus: s.a2p_campaign_status ?? 'not_started', a2pUseCase: s.a2p_use_case ?? '', isActive: s.is_active,
  } : {});
}
async function saveSender() {
  sender.busy = true; sender.errors = {};
  try {
    const { label, phone, a2pBrandStatus, a2pCampaignStatus, a2pUseCase, isActive } = sender;
    await api(`/api/admin/integrations/sms/senders${sender.id ? `/${sender.id}` : ''}`, {
      dealershipId: dealershipId.value, body: { label, phone, a2pBrandStatus, a2pCampaignStatus, a2pUseCase, isActive },
    });
    sender.open = false;
    await load();
  } catch (err) {
    if (err instanceof ApiError && err.issues.length) sender.errors = issuesToErrors(err.issues);
  } finally {
    sender.busy = false;
  }
}
const a2pTheme = (s: string | null) => (s === 'approved' ? 'success' : s === 'failed' ? 'danger' : s === 'pending' ? 'warning' : 'secondary');

// after the state it uses exists: runs immediately
watch(dealershipId, () => { email.result = null; sms.result = null; sender.open = false; load(); }, { immediate: true });
</script>

<template>
  <AppShell>
    <div class="vstack gap-6" style="max-width: 60rem">
      <div>
        <h1 class="h2 mb-1">Integrations: {{ rooftopName }}</h1>
        <p class="fg-3 mb-0">
          Email, texting and the Facebook vehicle feed for {{ rooftopName }}. Each rooftop has its own settings: switch rooftops at the top to set up another.
          All are optional: without them nothing is sent, and everything else works.
          Customers only get messages they've agreed to, outside quiet hours.
        </p>
      </div>
      <DsAlert v-if="loadError">{{ loadError }}</DsAlert>

      <template v-if="data">
        <!-- ================= email ================= -->
        <DsCard>
          <form class="vstack gap-4" @submit.prevent="saveEmail">
            <div class="d-flex flex-wrap justify-content-between align-items-center gap-2">
              <h2 class="h4 mb-0 d-flex align-items-center gap-2"><DsIcon name="email" />Email</h2>
              <DsBadge v-if="emailStatus" :theme="emailStatus.b.theme">{{ emailStatus.b.text }}</DsBadge>
            </div>
            <p class="small fg-3 mb-0">
              Invites, password resets, receipts and reminders. Use your email host's SMTP server, or a SendGrid account
              for higher volume and delivery tracking.
            </p>

            <div class="grid gap-4 md:grid-cols-2">
              <DsSelect v-model="email.provider" label="Send with" :options="{ smtp: 'SMTP server', sendgrid: 'SendGrid' }" />
              <DsCheckbox v-model="email.enabled" class="align-self-end" label="Send email from this rooftop" />
            </div>

            <template v-if="email.provider === 'smtp'">
              <div class="grid gap-4 md:grid-cols-4">
                <DsInput v-model="email.smtp.host" class="md:col-span-2" label="SMTP server" placeholder="smtp.example.com" :error="email.errors['smtp.host']" />
                <DsInput v-model="email.smtp.port" label="Port" inputmode="numeric" :maxlength="5" :error="email.errors['smtp.port']" />
                <DsSelect v-model="email.smtp.security" label="Security" :options="SECURITY" />
              </div>
              <div class="grid gap-4 md:grid-cols-2">
                <DsInput v-model="email.smtp.user" label="User name" autocomplete="off" :error="email.errors['smtp.user']" />
                <DsInput v-model="email.smtp.password" label="Password" type="password" autocomplete="new-password"
                  :placeholder="data.email.smtp?.passwordHint ? `Saved (${data.email.smtp.passwordHint}): leave blank to keep` : ''"
                  :error="email.errors['smtp.password']" />
              </div>
            </template>
            <template v-else>
              <DsInput v-model="email.apiKey" label="SendGrid API key" type="password" autocomplete="new-password"
                :placeholder="data.email.sendgrid ? `Saved (${data.email.sendgrid.keyHint}): leave blank to keep` : 'SG.…'"
                hint="Create one in SendGrid → Settings → API Keys, with the Mail Send permission."
                :error="email.errors['sendgrid.apiKey']" />
              <p class="small fg-3 mb-0">
                <strong>Delivery updates, bounces and unsubscribes:</strong> in SendGrid → Settings → Mail Settings → Event Webhook, set the
                URL to <code>{{ webhookBase }}/webhooks/sendgrid/events</code>, tick the events you want, and turn on
                <em>Signed Event Webhook</em>. Paste its verification key here. Without it, DM Samurai ignores SendGrid's updates.
              </p>
              <DsInput v-model="email.webhookKey" label="Signed Event Webhook verification key" autocomplete="off" placeholder="MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE…"
                :error="email.errors['sendgrid.webhookPublicKey']" />
            </template>

            <div class="grid gap-4 md:grid-cols-3">
              <DsInput v-model="email.fromName" label="From name" placeholder="Your dealership" :maxlength="100" :error="email.errors.fromName" />
              <DsInput v-model="email.fromEmail" label="From address" type="email" placeholder="sales@yourdealership.com" :error="email.errors.fromEmail" />
              <DsInput v-model="email.replyTo" label="Replies go to" type="email" hint="Optional" :error="email.errors.replyTo" />
            </div>
            <p v-if="email.provider === 'sendgrid' && data.email.from?.email" class="small mb-0" :class="data.email.from.domainVerified ? 'fg-3' : 'fg-danger'">
              {{ data.email.from.domainVerified
                ? `${data.email.from.email.split('@')[1]} is authenticated in SendGrid.`
                : `Authenticate ${data.email.from.email.split('@')[1]} in SendGrid (Settings → Sender Authentication) so mail doesn't land in spam.` }}
            </p>

            <p v-if="!emailSaved && data.email.serverDefaults[email.provider]" class="small fg-3 mb-0">
              This server already has {{ email.provider === 'smtp' ? 'SMTP' : 'SendGrid' }} settings. This rooftop uses them until you enter its own.
            </p>
            <p v-if="emailStatus?.s?.lastVerifiedAt" class="small fg-3 mb-0">Last checked {{ formatMoment(emailStatus.s.lastVerifiedAt) }}.</p>

            <DsAlert v-if="email.result && email.result.ok" theme="success">
              Connected{{ email.result.usingServerDefault ? " (with the server's settings)" : '' }}. Nothing was sent.
              <div v-for="w in email.result.warnings" :key="w" class="mt-1">{{ w }}</div>
            </DsAlert>
            <DsAlert v-else-if="email.result">{{ email.result.error }}</DsAlert>
            <DsAlert v-else-if="emailStatus?.s?.status === 'failed'">{{ emailStatus.s.lastError }}</DsAlert>
            <DsAlert v-if="email.error" theme="warning">{{ email.error }}</DsAlert>

            <div class="d-flex flex-wrap gap-2">
              <DsButton type="submit" icon="plug" :loading="email.busy">Save and test connection</DsButton>
              <DsButton v-if="emailSaved" variant="text" theme="danger" icon="delete" :disabled="email.busy" @click="removeEmail">
                Remove {{ email.provider === 'smtp' ? 'SMTP' : 'SendGrid' }} settings
              </DsButton>
            </div>
          </form>
          <hr class="my-6" />
          <TestSend channel="email" />
        </DsCard>

        <!-- ================= texting ================= -->
        <DsCard>
          <form class="vstack gap-4" @submit.prevent="saveSms">
            <div class="d-flex flex-wrap justify-content-between align-items-center gap-2">
              <h2 class="h4 mb-0 d-flex align-items-center gap-2"><DsIcon name="sms" />Texting (Twilio)</h2>
              <DsBadge v-if="smsBadge" :theme="smsBadge.theme">{{ smsBadge.text }}</DsBadge>
            </div>
            <p class="small fg-3 mb-0">
              Payment reminders, receipts, appointment and "car is ready" texts, and two-way texting with customers.
              You pay Twilio for each text; DM Samurai adds nothing.
            </p>

            <DsCheckbox v-model="sms.enabled" label="Send texts from this rooftop" />
            <div class="grid gap-4 md:grid-cols-2">
              <DsInput v-model="sms.accountSid" label="Account SID" placeholder="AC…" autocomplete="off" :maxlength="34" :error="sms.errors['twilio.accountSid']" />
              <DsInput v-model="sms.authToken" label="Auth token" type="password" autocomplete="new-password"
                :placeholder="data.sms.twilio ? `Saved (${data.sms.twilio.tokenHint}): leave blank to keep` : ''"
                :error="sms.errors['twilio.authToken']" />
            </div>
            <DsInput v-model="sms.messagingServiceSid" label="Messaging Service SID" placeholder="MG…" autocomplete="off" :maxlength="34"
              hint="Optional, but needed for A2P 10DLC: the Messaging Service your campaign is registered on."
              :error="sms.errors['twilio.messagingServiceSid']" />
            <p class="small fg-3 mb-0">Both are on your Twilio Console's home page.</p>
            <p class="small fg-3 mb-0">
              <strong>Replies and STOP:</strong> in Twilio, set "A message comes in" to <code>{{ webhookBase }}/webhooks/twilio/sms</code> (HTTP POST),
              on the Messaging Service's Integration page, or on each number if you don't use one. Customers who text STOP are then never texted again
              until they text START. Delivery updates for each text are asked for automatically.
            </p>
            <p v-if="!data.sms.twilio && data.sms.serverDefault" class="small fg-3 mb-0">
              This server already has Twilio settings. This rooftop uses them until you enter its own.
            </p>
            <p v-if="data.sms.twilio?.lastVerifiedAt" class="small fg-3 mb-0">Last checked {{ formatMoment(data.sms.twilio.lastVerifiedAt) }}.</p>

            <DsAlert v-if="sms.result && sms.result.ok" theme="success">
              Connected{{ sms.result.accountName ? ` to ${sms.result.accountName}` : '' }}{{ sms.result.usingServerDefault ? " (with the server's settings)" : '' }}. Nothing was sent.
              <div v-for="w in sms.result.warnings" :key="w" class="mt-1">{{ w }}</div>
            </DsAlert>
            <DsAlert v-else-if="sms.result">{{ sms.result.error }}</DsAlert>
            <DsAlert v-else-if="data.sms.twilio?.status === 'failed'">{{ data.sms.twilio.lastError }}</DsAlert>
            <DsAlert v-if="sms.error" theme="warning">{{ sms.error }}</DsAlert>

            <div class="d-flex flex-wrap gap-2">
              <DsButton type="submit" icon="plug" :loading="sms.busy">Save and test connection</DsButton>
              <DsButton v-if="data.sms.twilio" variant="text" theme="danger" icon="delete" :disabled="sms.busy" @click="removeTwilio">Remove Twilio settings</DsButton>
            </div>
          </form>
          <hr class="my-6" />
          <TestSend channel="sms" />

          <hr class="my-6" />

          <div class="vstack gap-4">
            <div class="d-flex flex-wrap justify-content-between align-items-center gap-2">
              <h3 class="h5 mb-0">Sending numbers</h3>
              <DsButton v-if="!sender.open" variant="outline" theme="secondary" size="sm" icon="add" @click="editSender()">Add number</DsButton>
            </div>
            <DsAlert theme="info">
              <strong>US texting needs A2P 10DLC registration.</strong> Register your business (the <em>brand</em>) and what you text
              about (the <em>campaign</em>) in the Twilio Console, under Messaging → Regulatory compliance. Approval takes days to weeks.
              Until a number's campaign is approved, DM Samurai won't send automated or bulk texts from it. Record the status here as it changes.
            </DsAlert>

            <form v-if="sender.open" class="vstack gap-4" @submit.prevent="saveSender">
              <div class="grid gap-4 md:grid-cols-3">
                <DsInput v-model="sender.label" label="Name" placeholder="Main line, Service, Collections…" :maxlength="50" :error="sender.errors.label" />
                <DsInput v-model="sender.phone" label="Twilio phone number" inputmode="tel" placeholder="(512) 555-0100" :error="sender.errors.phone" />
                <DsInput v-model="sender.a2pUseCase" label="Campaign use case" placeholder="e.g. Mixed, Customer care" hint="Optional" :maxlength="50" />
              </div>
              <div class="grid gap-4 md:grid-cols-3">
                <DsSelect v-model="sender.a2pBrandStatus" label="Brand registration" :options="A2P" />
                <DsSelect v-model="sender.a2pCampaignStatus" label="Campaign registration" :options="A2P" />
                <DsCheckbox v-model="sender.isActive" class="align-self-end" label="In use" />
              </div>
              <div class="d-flex gap-2">
                <DsButton type="submit" :loading="sender.busy">{{ sender.id ? 'Save number' : 'Add number' }}</DsButton>
                <DsButton variant="text" theme="secondary" @click="sender.open = false">Cancel</DsButton>
              </div>
            </form>

            <DsTable :columns="senderColumns" :rows="data.sms.senders" row-key="id" empty="No sending numbers yet.">
              <template #cell-label="{ row }">
                <div>{{ row.label }}
                  <DsBadge v-if="row.id === data.sms.defaultSenderId" theme="info" class="ms-1">Default</DsBadge>
                  <DsBadge v-if="!row.is_active" class="ms-1">Not in use</DsBadge>
                </div>
                <div class="small fg-3">{{ formatPhone(row.phone_e164) }}</div>
              </template>
              <template #cell-twilio="{ row }">
                <span class="small" :class="row.twilio_phone_sid ? '' : 'fg-3'">{{ row.twilio_phone_sid ? 'Found' : 'Not checked or not found' }}</span>
              </template>
              <template #cell-brand="{ row }"><DsBadge :theme="a2pTheme(row.a2p_brand_status)">{{ A2P[row.a2p_brand_status as keyof typeof A2P] ?? '—' }}</DsBadge></template>
              <template #cell-campaign="{ row }"><DsBadge :theme="a2pTheme(row.a2p_campaign_status)">{{ A2P[row.a2p_campaign_status as keyof typeof A2P] ?? '—' }}</DsBadge></template>
              <template #cell-actions="{ row }"><DsButton variant="text" size="sm" @click="editSender(row)">Edit</DsButton></template>
            </DsTable>
          </div>
        </DsCard>
      </template>

      <!-- ================= customer notifications ================= -->
      <DsCard v-if="data">
        <form class="vstack gap-4" @submit.prevent="saveNotifications">
          <h2 class="h4 mb-0 d-flex align-items-center gap-2"><DsIcon name="loans" />Customer notifications</h2>
          <p class="small fg-3 mb-0">
            Tick how each notification goes out on its own: by text (to their mobile number), by email, both or neither. Loan
            notices go to buy-here-pay-here customers; reminders and past-due notices go out with the hourly run, never during quiet
            hours ({{ notif.quietStart }}–{{ notif.quietEnd }}), and their texts only to customers who agreed on the loan page. Visit
            notices go to leads with a showroom visit scheduled. Every message, sent or not, shows on the loan or the lead under Texts and
            emails, where staff can also send one by hand.
          </p>
          <DsAlert v-if="!data.notifications.channelsOn.sms || !data.notifications.channelsOn.email" theme="info" class="mb-0">
            <template v-if="!data.notifications.channelsOn.sms && !data.notifications.channelsOn.email">Texting and email aren't set up yet</template>
            <template v-else-if="!data.notifications.channelsOn.sms">Texting isn't set up yet</template>
            <template v-else>Email isn't set up yet</template>
            (see above): those messages are recorded as not sent until it is.
          </DsAlert>
          <DsAlert v-if="!data.notifications.rooftopPhone" theme="warning" class="mb-0">
            The rooftop has no phone number. Every text and email tells customers to call it, so none of these can be sent until you add it.
            Add it under <RouterLink :to="{ name: 'rooftop' }">Rooftop</RouterLink>.
          </DsAlert>
          <DsTable :columns="noticeCols" :rows="NOTICE_ROWS" row-key="key">
            <template #cell-label="{ row }"><span class="fw-semibold">{{ row.label }}</span></template>
            <template #cell-when="{ row }">
              <div v-if="row.key === 'payment_reminder'" style="max-width: 200px">
                <DsSelect v-model="notif.reminderDays" label="Days before the due date" :options="REMINDER_DAYS" />
              </div>
              <div v-else-if="row.key === 'appointment_reminder'" style="max-width: 200px">
                <DsSelect v-model="notif.visitReminderHours" label="Before the visit" :options="VISIT_HOURS" />
              </div>
              <div v-else-if="row.key === 'maintenance_reminder'" style="max-width: 220px">
                <DsSelect v-model="notif.maintenanceMonths" label="When" :options="MAINT_MONTHS" />
              </div>
              <fieldset v-else-if="row.key === 'past_due_notice'">
                <legend class="small fg-3">On these days past due</legend>
                <div class="d-flex flex-wrap gap-3">
                  <DsCheckbox v-for="d in PAST_DUE_CHOICES" :key="d" :model-value="notif.pastDueDays.includes(d)" :label="`${d}`"
                    @update:model-value="togglePastDue(d, $event)" />
                </div>
              </fieldset>
              <span v-else class="fg-3">{{ row.when }}</span>
            </template>
            <template #cell-sms="{ row }">
              <DsCheckbox :model-value="autoOn(row.key, 'sms')" label="Text" @update:model-value="setAuto(row.key, 'sms', $event)" />
            </template>
            <template #cell-email="{ row }">
              <DsCheckbox :model-value="autoOn(row.key, 'email')" label="Email" @update:model-value="setAuto(row.key, 'email', $event)" />
            </template>
          </DsTable>
          <p class="small fg-3 mb-0">
            Staff invites and password resets always go by email. Appointment reminders cover showroom visits and service appointments.
            Estimates go out when an advisor sends them from the repair order.
          </p>
          <DsAlert v-if="notif.error" class="mb-0">{{ notif.error }}</DsAlert>
          <DsAlert v-if="notif.saved" theme="success" class="mb-0">Saved.</DsAlert>
          <div><DsButton type="submit" :loading="notif.busy">Save notifications</DsButton></div>
        </form>
      </DsCard>

      <!-- ================= Facebook ================= -->
      <FacebookFeedCard v-if="sellsCars" />
    </div>
  </AppShell>
</template>
