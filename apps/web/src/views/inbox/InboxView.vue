<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Inbox: texting and email conversations, one per person (or per number nobody has yet). Left: the list; middle: the messages and a
     reply box; right: who it is. Refreshes itself every 15 seconds so new texts show up. -->
<script setup lang="ts">
import { formatPhone } from '@dmsamurai/shared/phone';
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsSearch from '../../components/ds/DsSearch.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatMoment } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { refreshUnread } from '../../inbox-unread';
import { dealershipId, sellsCars } from '../../session';
import { LEAD_SOURCES, LEAD_STATUS } from '../customers/customer';
import { vehicleName } from '../inventory/inventory';
import { MESSAGE_STATUS, messageTone, whyNotSent } from '../loans/loan';

interface Row {
  customer_id: string | null; number: string | null; display_name: string | null; phone: string | null; email: string | null;
  is_customer: boolean | null; last_at: string; last_reply_at: string | null; unread: number; key: string; [k: string]: unknown;
}
interface Message {
  id: string; direction: 'inbound' | 'outbound'; channel: 'sms' | 'email'; subject: string | null; body: string; media_urls: string[] | null;
  status: string; blocked_reason: string | null; error_message: string | null; at: string; scheduled_for: string | null;
  by_staff: boolean; sent_by_name: string | null;
}
interface Person {
  customer: { id: string; customer_number: string; do_not_contact: boolean };
  phone: string | null; email: string | null; isCustomer: boolean;
  lead: { status: string; source: string } | null;
  interests: { id: string; stock_number: string; model_year: number; make: string; model: string; trim: string | null }[];
  salesperson: { name: string } | null;
}

const KINDS = { all: 'Everyone', lead: 'Leads', customer: 'Customers', unknown: 'Not saved yet' };
const ACTIVITY = { any: 'Any message', received: 'Received', sent: 'Sent' };
const route = useRoute();
const router = useRouter();

// filters: applied with Search (the search box applies as you type)
const filters = ref({ kind: 'all', activity: 'any', from: '', to: '' });
const applied = ref({ ...filters.value });
const search = ref('');
const page = ref(1);
const list = ref<{ rows: Row[]; total: number; pageSize: number } | null>(null);
const listError = ref('');

const query = computed(() => {
  const p = new URLSearchParams({ kind: applied.value.kind, activity: applied.value.activity, page: String(page.value) });
  if (applied.value.from) p.set('from', applied.value.from);
  if (applied.value.to) p.set('to', applied.value.to);
  if (search.value.trim()) p.set('q', search.value.trim());
  return p;
});
async function loadList() {
  if (!dealershipId.value) return;
  try {
    const res = await api<{ rows: Row[]; total: number; pageSize: number }>(`/api/inbox?${query.value}`, { dealershipId: dealershipId.value });
    list.value = { ...res, rows: res.rows.map((r) => ({ ...r, key: r.customer_id ?? r.number! })) };
    listError.value = '';
  } catch {
    listError.value = "Couldn't load the inbox. Try again.";
  }
}
function applyFilters() {
  applied.value = { ...filters.value };
  page.value = 1;
  void loadList();
}
function clearFilters() {
  filters.value = { kind: 'all', activity: 'any', from: '', to: '' };
  search.value = '';
  applyFilters();
}
let typing: ReturnType<typeof setTimeout> | undefined;
watch(search, () => {
  clearTimeout(typing);
  typing = setTimeout(() => { page.value = 1; void loadList(); }, 250);
});
const pages = computed(() => (list.value ? Math.max(1, Math.ceil(list.value.total / list.value.pageSize)) : 1));
function goPage(p: number) {
  page.value = p;
  void loadList();
}

async function downloadCsv() {
  const p = new URLSearchParams(query.value);
  p.set('format', 'csv');
  p.delete('page');
  const res = await fetch(`/api/inbox?${p}`, { headers: { 'x-dealership-id': dealershipId.value! } });
  if (!res.ok) { listError.value = "Couldn't download the list. Try again."; return; }
  const a = document.createElement('a');
  a.href = URL.createObjectURL(await res.blob());
  a.download = 'inbox.csv';
  a.click();
  URL.revokeObjectURL(a.href);
}

// the open conversation: ?c=<customer id> or ?n=<number>
const who = computed(() => {
  const c = route.query.c, n = route.query.n;
  return typeof c === 'string' ? { customerId: c } : typeof n === 'string' ? { number: n } : null;
});
const openKey = computed(() => (who.value ? who.value.customerId ?? who.value.number : undefined));
const open = (r: Row) => ({ name: 'inbox', query: r.customer_id ? { c: r.customer_id } : { n: r.number! } });
const messages = ref<Message[]>([]);
const person = ref<Person | null>(null);
const threadError = ref('');
const reply = ref({ body: '', busy: '' as '' | 'sms' | 'email', error: '', note: '' });
const show = ref<'all' | 'sms' | 'email'>('all');
const shown = computed(() => (show.value === 'all' ? messages.value : messages.value.filter((m) => m.channel === show.value)));
const count = (ch: 'sms' | 'email') => messages.value.filter((m) => m.channel === ch).length;
const openRow = computed(() => list.value?.rows.find((r) => r.key === openKey.value));
const name = computed(() => (who.value?.number ? formatPhone(who.value.number)
  : openRow.value?.display_name ?? (person.value ? `#${person.value.customer.customer_number}` : '')));
const lastReply = computed(() => [...messages.value].reverse().find((m) => m.direction === 'inbound')?.at ?? null);
const lastMessage = computed(() => messages.value.at(-1)?.at ?? null);

async function loadThread(markRead: boolean) {
  const w = who.value;
  if (!w || !dealershipId.value) return;
  const qs = new URLSearchParams(w.customerId ? { customerId: w.customerId } : { number: w.number! });
  try {
    const res = await api<{ messages: Message[] }>(`/api/inbox/thread?${qs}`, { dealershipId: dealershipId.value });
    if (w !== who.value) return; // another conversation was opened meanwhile
    messages.value = res.messages;
    threadError.value = '';
    if (markRead && openRow.value?.unread) {
      await api('/api/inbox/read', { body: w, dealershipId: dealershipId.value });
      void loadList();
      void refreshUnread();
    }
  } catch {
    threadError.value = "Couldn't load this conversation. Try again.";
  }
}
async function loadPerson() {
  person.value = null;
  const id = who.value?.customerId;
  if (!id) return;
  try {
    person.value = await api<Person>(`/api/customers/${id}`, { dealershipId: dealershipId.value });
  } catch {
    person.value = null;
  }
}
watch(who, async () => {
  messages.value = [];
  reply.value = { body: '', busy: '', error: '', note: '' };
  show.value = 'all';
  await Promise.all([loadThread(false), loadPerson()]);
  await loadThread(true);
}, { immediate: true });
watch(dealershipId, () => { void router.replace({ name: 'inbox' }); void loadList(); });

// reply
const canText = computed(() => !!who.value?.number || !!person.value?.phone);
const canEmail = computed(() => !!person.value?.email);
const doNotContact = computed(() => !!person.value?.customer.do_not_contact);
const ERRORS: Record<string, string> = {
  do_not_contact: 'This person is marked "do not contact". Change it on their page if that\'s wrong.',
  no_address: 'No mobile number or email on file for that. Add one on their page.',
};
async function sendReply(channel: 'sms' | 'email') {
  if (!who.value || !reply.value.body.trim()) return;
  reply.value.busy = channel;
  reply.value.error = '';
  reply.value.note = '';
  try {
    const res = await api<{ status: string; blockedReason: string | null }>('/api/inbox/send', {
      body: { who: who.value, channel, body: reply.value.body }, dealershipId: dealershipId.value,
    });
    if (res.status === 'blocked') reply.value.error = `Not sent: ${whyNotSent(channel, res.blockedReason)}`;
    else reply.value.body = '';
    reply.value.note = res.status === 'scheduled' ? 'Held for quiet hours; it goes out when they end.' : '';
    await Promise.all([loadThread(false), loadList()]);
  } catch (err) {
    reply.value.error = err instanceof ApiError ? ERRORS[err.code] ?? 'Sending failed. Try again.' : 'Sending failed. Try again.';
  } finally {
    reply.value.busy = '';
  }
}

// new texts arrive on their own: look again every 15 s while the tab is visible
let timer: ReturnType<typeof setInterval> | undefined;
onMounted(() => {
  void loadList();
  timer = setInterval(() => {
    if (document.visibilityState !== 'visible') return;
    void loadList();
    void loadThread(true);
    void refreshUnread();
  }, 15_000);
});
onBeforeUnmount(() => { clearInterval(timer); clearTimeout(typing); });

const listCols = [{ key: 'name', label: 'Name' }, { key: 'last_at', label: 'Last message' }];
const label = (r: Row) => r.display_name ?? formatPhone(r.number ?? '');
</script>

<template>
  <AppShell>
    <h1 class="h2 mb-4">Inbox</h1>
    <form class="d-flex flex-wrap align-items-end gap-3 mb-4" @submit.prevent="applyFilters">
      <DsSelect v-model="filters.kind" label="Show" :options="KINDS" />
      <DsSelect v-model="filters.activity" label="Messages" :options="ACTIVITY" />
      <DsDate v-model="filters.from" label="Start" :max="filters.to || undefined" />
      <DsDate v-model="filters.to" label="End" :min="filters.from || undefined" />
      <DsButton type="submit">Search</DsButton>
      <DsButton variant="outline" theme="secondary" @click="clearFilters">Clear</DsButton>
    </form>

    <div class="row align-items-start">
      <!-- the conversations -->
      <section class="col-12 lg:col-3 vstack gap-3 mb-4" aria-label="Conversations">
        <DsSearch v-model="search" label="Search conversations" placeholder="Search name, phone, email…" />
        <div class="d-flex justify-content-between align-items-center">
          <span class="small">{{ list?.total ?? 0 }} {{ list?.total === 1 ? 'conversation' : 'conversations' }}</span>
          <DsButton variant="outline" size="sm" icon="download" :disabled="!list?.total" @click="downloadCsv">CSV</DsButton>
        </div>
        <DsAlert v-if="listError" class="mb-0">{{ listError }}</DsAlert>
        <DsTable :columns="listCols" :rows="list?.rows ?? []" row-key="key" :selected="openKey"
          :empty="list ? 'No conversations match.' : 'Loading…'">
          <template #cell-name="{ row }">
            <span class="d-inline-flex align-items-center gap-2">
              <span class="inbox-dot" :class="{ unread: row.unread }" :title="row.unread ? `${row.unread} unread` : 'Read'"></span>
              <RouterLink :to="open(row)" :class="{ 'fw-semibold': row.unread }">{{ label(row) }}</RouterLink>
            </span>
            <div class="small fg-3 ms-4">{{ row.customer_id ? (row.is_customer ? 'Customer' : 'Lead') : 'Not saved yet' }}</div>
          </template>
          <template #cell-last_at="{ row }"><span class="small text-nowrap">{{ formatMoment(row.last_at) }}</span></template>
        </DsTable>
        <div v-if="pages > 1" class="d-flex align-items-center gap-2">
          <DsButton variant="outline" size="sm" :disabled="page <= 1" @click="goPage(page - 1)">‹ Previous</DsButton>
          <span class="small">Page {{ page }} of {{ pages }}</span>
          <DsButton variant="outline" size="sm" :disabled="page >= pages" @click="goPage(page + 1)">Next ›</DsButton>
        </div>
      </section>

      <!-- the messages -->
      <DsCard class="col-12 lg:col-6" title="Activity">
        <p v-if="!who" class="fg-3 mb-0">Pick a conversation on the left.</p>
        <div v-else class="vstack gap-3">
          <div class="d-flex flex-wrap gap-2" role="group" aria-label="Show">
            <DsChip :active="show === 'all'" @click="show = 'all'">All ({{ messages.length }})</DsChip>
            <DsChip :active="show === 'sms'" @click="show = 'sms'">Texts ({{ count('sms') }})</DsChip>
            <DsChip :active="show === 'email'" @click="show = 'email'">Emails ({{ count('email') }})</DsChip>
          </div>
          <DsAlert v-if="threadError" class="mb-0">{{ threadError }}</DsAlert>
          <ol class="list-unstyled vstack gap-3 mb-0 inbox-thread" aria-live="polite">
            <li v-for="m in shown" :key="m.id" class="inbox-msg" :class="m.direction">
              <div class="small fg-3">
                <span class="fw-semibold">{{ m.direction === 'inbound' ? name : m.by_staff ? m.sent_by_name ?? 'Staff' : 'Automatic' }}</span>
                · {{ m.channel === 'sms' ? 'Text' : 'Email' }} · {{ formatMoment(m.at) }}
              </div>
              <div class="inbox-bubble">
                <div v-if="m.subject" class="fw-semibold">{{ m.subject }}</div>
                <div style="white-space: pre-line">{{ m.body }}</div>
                <div v-for="(u, i) in m.media_urls ?? []" :key="u"><a :href="u" target="_blank" rel="noopener">Picture {{ i + 1 }}</a></div>
              </div>
              <div v-if="m.direction === 'outbound'" class="small">
                <DsBadge v-bind="messageTone(m.status)">{{ MESSAGE_STATUS[m.status] ?? m.status }}</DsBadge>
                <span v-if="m.status === 'blocked'" class="fg-3 ms-1">{{ whyNotSent(m.channel, m.blocked_reason) }}</span>
                <span v-else-if="m.status === 'scheduled' && m.scheduled_for" class="fg-3 ms-1">After quiet hours: {{ formatMoment(m.scheduled_for) }}</span>
                <span v-else-if="m.error_message" class="fg-3 ms-1">{{ m.error_message }}</span>
              </div>
            </li>
            <li v-if="!shown.length" class="fg-3">Nothing here.</li>
          </ol>
          <DsAlert v-if="doNotContact" theme="warning" class="mb-0">Marked "do not contact": nothing can be sent.</DsAlert>
          <form v-else class="vstack gap-2" @submit.prevent="sendReply('sms')">
            <DsInput v-model="reply.body" label="Reply" :rows="3" :maxlength="1600" />
            <div class="d-flex flex-wrap justify-content-end gap-2">
              <DsButton type="submit" icon="sms" :loading="reply.busy === 'sms'" :disabled="!!reply.busy || !canText || !reply.body.trim()">Send text</DsButton>
              <DsButton variant="outline" icon="email" :loading="reply.busy === 'email'" :disabled="!!reply.busy || !canEmail || !reply.body.trim()"
                @click="sendReply('email')">Send email</DsButton>
            </div>
            <p v-if="!canEmail && who.customerId" class="small fg-3 mb-0">No email address on file, so email is off.</p>
            <DsAlert v-if="reply.error" class="mb-0">{{ reply.error }}</DsAlert>
            <p v-if="reply.note" class="small fg-3 mb-0">{{ reply.note }}</p>
          </form>
        </div>
      </DsCard>

      <!-- who it is -->
      <DsCard v-if="who" class="col-12 lg:col-3" :title="name">
        <div class="vstack gap-3">
          <template v-if="who.number">
            <p class="mb-0">Not saved on a lead or customer yet.</p>
            <DsButton v-if="sellsCars" variant="outline" icon="add" @click="router.push({ name: 'lead-add', query: { phone: who.number } })">Add as lead</DsButton>
          </template>
          <template v-else-if="person">
            <div>
              <DsBadge :theme="person.isCustomer ? 'success' : 'info'">{{ person.isCustomer ? 'Customer' : 'Lead' }}</DsBadge>
              <div v-if="person.phone" class="mt-2">{{ formatPhone(person.phone) }}</div>
              <div v-if="person.email" class="text-break">{{ person.email }}</div>
            </div>
            <div v-if="person.interests.length">
              <div class="form-label mb-1">Interested in</div>
              <div v-for="car in person.interests" :key="car.id">
                <RouterLink :to="{ name: 'inventory-unit', params: { id: car.id } }">{{ vehicleName(car) }}</RouterLink>
                <span class="small fg-3"> #{{ car.stock_number }}</span>
              </div>
            </div>
            <div v-if="person.lead">
              <div class="form-label mb-1">Lead</div>
              {{ LEAD_SOURCES[person.lead.source] ?? person.lead.source }} · {{ LEAD_STATUS[person.lead.status] ?? person.lead.status }}
            </div>
            <div v-if="person.salesperson">
              <div class="form-label mb-1">Salesperson</div>
              {{ person.salesperson.name }}
            </div>
            <RouterLink :to="{ name: person.isCustomer ? 'customer' : 'lead', params: { id: person.customer.id } }">Open their page</RouterLink>
          </template>
          <dl class="small mb-0">
            <dt class="fw-normal fg-3">Last reply</dt><dd>{{ lastReply ? formatMoment(lastReply) : 'None yet' }}</dd>
            <dt class="fw-normal fg-3">Last message</dt><dd class="mb-0">{{ lastMessage ? formatMoment(lastMessage) : 'None yet' }}</dd>
          </dl>
        </div>
      </DsCard>
    </div>
  </AppShell>
</template>
