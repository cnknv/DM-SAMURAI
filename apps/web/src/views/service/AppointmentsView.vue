<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- CRM → Appointments: the week on a calendar with service appointments and showroom visits together (the shop's
     hours, closed days shaded), filtered by ?show=sales|service. Service appointments open here with their next step
     (confirm, check in, open the RO, no-show, cancel); a showroom visit opens its lead. ?week= keeps the week in the
     URL so Back returns to it. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsChip from '../../components/ds/DsChip.vue';
import DsModal from '../../components/ds/DsModal.vue';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, hasService, myRoles, sellsCars } from '../../session';
import { LEAD_STATUS } from '../customers/customer';
import { toneBadge } from '../inventory/inventory';
import {
  addDays, APPT_STATUS, APPT_TONE, clock, dayLabel, minutes, mondayOf, SOURCE, todayLocal, TRANSPORT, whenLabel,
  type Appointment,
} from './appointments';
import AppointmentEditor from './AppointmentEditor.vue';

interface Schedule { hours: { weekday: number; opens: string; closes: string }[]; technicians: { id: string; name: string }[] }
interface Visit { id: string; status: string; customer_id: string; customer_name: string; starts_at: string; ends_at: string; salesperson: string | null }
/** one block on the calendar: a service appointment or a showroom visit */
type Item = { kind: 'service'; id: string; starts_at: string; ends_at: string; a: Appointment } | { kind: 'sales'; id: string; starts_at: string; ends_at: string; v: Visit };
const SHOW = { '': 'All', sales: 'Showroom visits', service: 'Service' } as const;
const HOUR_PX = 56;

const route = useRoute();
const router = useRouter();
const canWrite = computed(() => myRoles.value.some((r) => ['owner', 'manager', 'admin', 'office', 'service_advisor'].includes(r)));
const week = computed(() => mondayOf(typeof route.query.week === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(route.query.week) ? route.query.week : todayLocal()));
const days = computed(() => Array.from({ length: 7 }, (_, i) => addDays(week.value, i)));
const goWeek = (d: string) => void router.replace({ query: { ...route.query, week: mondayOf(d) } });
const both = computed(() => sellsCars.value && hasService.value);
const show = computed(() => (both.value && (route.query.show === 'sales' || route.query.show === 'service') ? route.query.show : ''));

const schedule = ref<Schedule>({ hours: [], technicians: [] });
const rows = ref<Appointment[]>([]);
const visits = ref<Visit[]>([]);
const seesService = ref(true); // false when this role can't see the service schedule (a salesperson)
const error = ref('');
const loading = ref(false);
async function load() {
  loading.value = true;
  error.value = '';
  const range = `from=${days.value[0]}&to=${days.value[6]}`;
  const opts = { dealershipId: dealershipId.value };
  try {
    const [s, r, v] = await Promise.all([
      hasService.value ? api<Schedule>('/api/service/schedule', opts).catch(forbidden) : null,
      hasService.value ? api<{ rows: Appointment[] }>(`/api/service/appointments?${range}`, opts).catch(forbidden) : null,
      sellsCars.value ? api<{ rows: Visit[] }>(`/api/sales/visits?${range}`, opts) : null,
    ]);
    seesService.value = !!r;
    schedule.value = s ?? { hours: [], technicians: [] };
    rows.value = r?.rows ?? [];
    visits.value = v?.rows ?? [];
  } catch {
    error.value = "Couldn't load the appointments.";
  } finally {
    loading.value = false;
  }
}
const forbidden = (err: unknown) => {
  if (err instanceof ApiError && err.status === 403) return null;
  throw err;
};
watch([dealershipId, week], load, { immediate: true });

const items = computed<Item[]>(() => [
  ...(show.value === 'sales' ? [] : rows.value.map((a) => ({ kind: 'service' as const, id: a.id, starts_at: a.starts_at, ends_at: a.ends_at, a }))),
  ...(show.value === 'service' ? [] : visits.value.map((v) => ({ kind: 'sales' as const, id: v.id, starts_at: v.starts_at, ends_at: v.ends_at, v }))),
].sort((x, y) => x.starts_at.localeCompare(y.starts_at)));

// the calendar spans the shop's hours (8 to 5 until they're set), widened to fit anything booked outside them
const range = computed(() => {
  const times = [...schedule.value.hours.flatMap((h) => [minutes(h.opens), minutes(h.closes)]),
    ...items.value.flatMap((a) => [minutes(a.starts_at.slice(11)), a.ends_at.slice(0, 10) > a.starts_at.slice(0, 10) ? 24 * 60 : minutes(a.ends_at.slice(11))])];
  const lo = times.length ? Math.min(...times) : 8 * 60;
  const hi = times.length ? Math.max(...times) : 17 * 60;
  return { start: Math.floor(lo / 60), end: Math.max(Math.ceil(hi / 60), Math.floor(lo / 60) + 1) };
});
const hourLabels = computed(() => Array.from({ length: range.value.end - range.value.start }, (_, i) => range.value.start + i));
const hoursOf = (d: string) => schedule.value.hours.find((h) => h.weekday === ((new Date(`${d}T12:00:00`).getDay() + 6) % 7) + 1);
// days are shaded closed only once the shop has set its hours
const closed = (d: string) => schedule.value.hours.length > 0 && !hoursOf(d);
const px = (min: number) => ((min - range.value.start * 60) / 60) * HOUR_PX;

/** one day's appointments with their place: side by side when they overlap */
function placed(d: string) {
  const list = items.value.filter((a) => a.starts_at.startsWith(d)).map((a) => ({
    a, top: minutes(a.starts_at.slice(11)), bottom: a.ends_at.startsWith(d) ? minutes(a.ends_at.slice(11)) : 24 * 60, lane: 0, lanes: 1,
  }));
  const ends: number[] = [];
  for (const x of list) {
    let lane = ends.findIndex((e) => e <= x.top);
    if (lane < 0) lane = ends.push(0) - 1;
    ends[lane] = x.bottom;
    x.lane = lane;
  }
  for (const x of list) x.lanes = Math.max(...list.filter((y) => y.top < x.bottom && x.top < y.bottom).map((y) => y.lane)) + 1;
  return list;
}
const boxStyle = (x: { top: number; bottom: number; lane: number; lanes: number }) =>
  ({ top: `${px(x.top)}px`, height: `${Math.max(px(x.bottom) - px(x.top), 22)}px`, left: `${(x.lane / x.lanes) * 100}%`, width: `${100 / x.lanes}%` });
const today = todayLocal();
const upcoming = computed(() => items.value.filter((x) => x.kind === 'service'
  ? ['scheduled', 'confirmed', 'arrived'].includes(x.a.status) : x.v.status === 'appointment').length);
const canBookService = computed(() => hasService.value && seesService.value && canWrite.value);
const pickItem = (x: Item) => (x.kind === 'service' ? open(x.id) : router.push({ name: 'lead', params: { id: x.v.customer_id } }));

// booking and changing
const editorOpen = ref(false);
const editing = ref<Appointment | null>(null);
const start = ref<{ startsAt: string; hours: string } | null>(null);
const editorKey = ref(0);
function book() {
  editing.value = null;
  start.value = null;
  editorKey.value++;
  editorOpen.value = true;
}
async function saved(id: string) {
  editorOpen.value = false;
  await load();
  if (detail.value?.id === id) await open(id);
}

// one appointment
const detail = ref<Appointment | null>(null);
const detailOpen = ref(false);
const actionError = ref('');
const busy = ref('');
const copied = ref(false);
async function open(id: string) {
  actionError.value = '';
  detail.value = await api<Appointment>(`/api/service/appointments/${id}`, { dealershipId: dealershipId.value });
  detailOpen.value = true;
}
async function setStatus(status: string) {
  busy.value = status;
  actionError.value = '';
  try {
    await api(`/api/service/appointments/${detail.value!.id}`, { dealershipId: dealershipId.value, body: { status } });
    await Promise.all([load(), open(detail.value!.id)]);
  } catch {
    actionError.value = "That didn't go through. Try again.";
  } finally {
    busy.value = '';
  }
}
function change() {
  editing.value = detail.value;
  start.value = null;
  editorKey.value++;
  detailOpen.value = false;
  editorOpen.value = true;
}
async function copyLink() {
  await navigator.clipboard.writeText(detail.value!.link ?? '');
  copied.value = true;
  setTimeout(() => (copied.value = false), 2000);
}
const booked = computed(() => !!detail.value && ['scheduled', 'confirmed'].includes(detail.value.status));
const canOpenRo = computed(() => !!detail.value && ['scheduled', 'confirmed', 'arrived'].includes(detail.value.status));
</script>

<template>
  <AppShell>
    <div class="d-flex flex-wrap align-items-center justify-content-between gap-3 mb-4">
      <div>
        <h1 class="h2 mb-1">Appointments</h1>
        <p class="fg-3 mb-0">{{ upcoming }} still to come this week.</p>
      </div>
      <div class="d-flex flex-wrap gap-2">
        <DsButton v-if="sellsCars" variant="outline" icon="add" @click="router.push({ name: 'lead-add' })">New lead with a visit</DsButton>
        <DsButton v-if="canBookService" icon="add" @click="book()">New service appointment</DsButton>
      </div>
    </div>
    <DsAlert v-if="error" class="mb-4">{{ error }}</DsAlert>

    <div class="d-flex flex-wrap align-items-center gap-2 mb-3">
      <DsButton variant="outline" theme="secondary" size="sm" @click="goWeek(addDays(week, -7))">‹ Previous week</DsButton>
      <DsButton variant="outline" theme="secondary" size="sm" @click="goWeek(today)">This week</DsButton>
      <DsButton variant="outline" theme="secondary" size="sm" @click="goWeek(addDays(week, 7))">Next week ›</DsButton>
      <strong class="ms-2">{{ dayLabel(days[0]!, 'short') }} – {{ dayLabel(days[6]!, 'short') }}</strong>
      <span v-if="loading" class="small fg-3">Loading…</span>
      <div v-if="both" class="d-flex flex-wrap gap-2 ms-auto" role="group" aria-label="Show">
        <DsChip v-for="(text, key) in SHOW" :key="key" :active="show === key" @click="router.replace({ query: { ...route.query, show: key || undefined } })">{{ text }}</DsChip>
      </div>
    </div>
    <p v-if="hasService && !seesService && show !== 'sales'" class="small fg-3">Your role sees showroom visits only.</p>

    <DsCard>
      <div class="calendar-scroll">
        <div class="calendar" :style="{ '--hours': hourLabels.length, '--hour': `${HOUR_PX}px` }">
          <div class="cal-corner"></div>
          <div v-for="d in days" :key="d" class="cal-head small" :class="{ 'fw-bold': d === today }">
            {{ dayLabel(d, 'short') }}
            <div class="fg-3 fw-normal">{{ hoursOf(d) ? `${clock(hoursOf(d)!.opens)} – ${clock(hoursOf(d)!.closes)}` : closed(d) ? 'Closed' : '\u00a0' }}</div>
          </div>
          <div class="cal-times">
            <div v-for="h in hourLabels" :key="h" class="cal-time small fg-3">{{ clock(`${String(h).padStart(2, '0')}:00`) }}</div>
          </div>
          <div v-for="d in days" :key="d" class="cal-day" :class="{ 'cal-closed': closed(d), 'cal-today': d === today, 'cal-unset': !schedule.hours.length }">
            <div v-if="hoursOf(d)" class="cal-open" :style="{ top: `${px(minutes(hoursOf(d)!.opens))}px`, height: `${px(minutes(hoursOf(d)!.closes)) - px(minutes(hoursOf(d)!.opens))}px` }"></div>
            <template v-for="x in placed(d)" :key="x.a.id">
              <button v-if="x.a.kind === 'service'" type="button" class="cal-appt small" :class="`appt-${x.a.a.status}`" :style="boxStyle(x)"
                :aria-label="`Service ${clock(x.a.starts_at.slice(11))} ${x.a.a.customer_name}, ${APPT_STATUS[x.a.a.status]}`" @click="pickItem(x.a)">
                <strong>{{ clock(x.a.starts_at.slice(11)) }}</strong> {{ x.a.a.customer_name }}
                <span class="d-block text-truncate">Service · {{ x.a.a.vehicle }}</span>
                <span v-if="x.a.a.technician" class="d-block text-truncate fg-3">{{ x.a.a.technician }}</span>
              </button>
              <button v-else type="button" class="cal-appt cal-visit small" :class="`visit-${x.a.v.status}`" :style="boxStyle(x)"
                :aria-label="`Showroom visit ${clock(x.a.starts_at.slice(11))} ${x.a.v.customer_name}, ${LEAD_STATUS[x.a.v.status] ?? x.a.v.status}`" @click="pickItem(x.a)">
                <strong>{{ clock(x.a.starts_at.slice(11)) }}</strong> {{ x.a.v.customer_name }}
                <span class="d-block text-truncate">Showroom visit<template v-if="x.a.v.status !== 'appointment'"> · {{ LEAD_STATUS[x.a.v.status] ?? x.a.v.status }}</template></span>
                <span v-if="x.a.v.salesperson" class="d-block text-truncate fg-3">{{ x.a.v.salesperson }}</span>
              </button>
            </template>
          </div>
        </div>
      </div>
    </DsCard>

    <DsModal v-model="editorOpen" :title="editing ? 'Change appointment' : 'New appointment'" size="lg">
      <AppointmentEditor v-if="editorOpen" :key="editorKey" :appointment="editing" :start="start" :technicians="schedule.technicians"
        @saved="saved" @cancel="editorOpen = false" />
    </DsModal>

    <DsModal v-model="detailOpen" :title="detail ? whenLabel(detail.starts_at) : 'Appointment'">
      <div v-if="detail" class="vstack gap-3">
        <div class="d-flex flex-wrap align-items-center gap-2">
          <DsBadge v-bind="toneBadge(APPT_TONE[detail.status] ?? 'neutral')">{{ APPT_STATUS[detail.status] ?? detail.status }}</DsBadge>
          <span class="small fg-3">until {{ clock(detail.ends_at.slice(11)) }} · booked by {{ SOURCE[detail.source ?? ''] ?? 'staff' }}</span>
        </div>
        <dl class="row mb-0 small">
          <dt class="col-4">Customer</dt>
          <dd class="col-8"><RouterLink :to="{ name: 'customer', params: { id: detail.customer_id } }">{{ detail.customer_name }}</RouterLink>
            <span v-if="detail.phone" class="fg-3"> · {{ detail.phone }}</span></dd>
          <dt class="col-4">Car</dt><dd class="col-8">{{ detail.vehicle || '—' }}<span v-if="!detail.vehicle_id" class="fg-3"> (VIN not on file)</span></dd>
          <dt class="col-4">Technician</dt><dd class="col-8">{{ detail.technician ?? 'No one yet' }}</dd>
          <dt class="col-4">Getting here</dt><dd class="col-8">{{ TRANSPORT[detail.transport ?? ''] ?? 'Not asked' }}</dd>
          <dt class="col-4">Says</dt><dd class="col-8" style="white-space: pre-wrap">{{ detail.concern }}</dd>
          <template v-if="detail.ro_id">
            <dt class="col-4">Repair order</dt>
            <dd class="col-8"><RouterLink :to="{ name: 'service-ro', params: { id: detail.ro_id } }">{{ detail.ro_number }}</RouterLink></dd>
          </template>
        </dl>
        <div v-if="detail.link && booked" class="d-flex flex-wrap align-items-center gap-2 small">
          <span class="fg-3">Their link to change or cancel:</span>
          <DsButton variant="text" size="sm" icon="copy" @click="copyLink">{{ copied ? 'Copied' : 'Copy link' }}</DsButton>
        </div>
        <DsAlert v-if="actionError">{{ actionError }}</DsAlert>
        <div v-if="canWrite && detail.status !== 'converted'" class="d-flex flex-wrap gap-2">
          <DsButton v-if="canOpenRo" @click="router.push({ name: 'service-add', query: { appointment: detail.id } })">Open repair order</DsButton>
          <DsButton v-if="detail.status === 'scheduled'" variant="outline" :loading="busy === 'confirmed'" @click="setStatus('confirmed')">Confirmed</DsButton>
          <DsButton v-if="booked" variant="outline" :loading="busy === 'arrived'" @click="setStatus('arrived')">Checked in</DsButton>
          <DsButton variant="outline" theme="secondary" @click="change">{{ booked || detail.status === 'arrived' ? 'Change' : 'Book again' }}</DsButton>
          <DsButton v-if="booked" variant="outline" theme="secondary" :loading="busy === 'no_show'" @click="setStatus('no_show')">No-show</DsButton>
          <DsButton v-if="booked || detail.status === 'arrived'" variant="outline" theme="danger" :loading="busy === 'cancelled'" @click="setStatus('cancelled')">Cancel</DsButton>
        </div>
      </div>
    </DsModal>
  </AppShell>
</template>

<style scoped>
.calendar-scroll { overflow-x: auto; }
.calendar {
  display: grid;
  grid-template-columns: 4.5rem repeat(7, minmax(8.5rem, 1fr));
  grid-template-rows: auto calc(var(--hours) * var(--hour));
  min-width: 64rem;
}
.cal-head { padding: 0 0.25rem 0.5rem; border-bottom: 1px solid var(--bs-border-color); }
.cal-times { position: relative; }
.cal-time { height: var(--hour); padding-right: 0.5rem; text-align: right; transform: translateY(-0.5em); }
.cal-day {
  position: relative;
  border-left: 1px solid var(--bs-border-color);
  background-image: repeating-linear-gradient(to bottom, var(--bs-border-color) 0 1px, transparent 1px var(--hour));
  background-color: var(--bs-bg-2);
}
.cal-open { position: absolute; left: 0; right: 0; background: var(--bs-bg-body); opacity: 0.85; }
.cal-today .cal-open { box-shadow: inset 3px 0 0 var(--bs-primary-base); }
.cal-appt {
  position: absolute;
  overflow: hidden;
  padding: 0.125rem 0.375rem;
  border: 1px solid var(--bs-border-color);
  border-left-width: 4px;
  border-radius: 0.375rem;
  background: var(--bs-bg-body);
  color: inherit;
  text-align: left;
  line-height: 1.25;
}
.cal-appt:focus-visible { outline: 2px solid var(--bs-primary-base); outline-offset: 1px; }
.appt-scheduled { border-left-color: var(--bs-info-base); }
.appt-confirmed { border-left-color: var(--bs-success-base); }
.appt-arrived { border-left-color: var(--bs-warning-base); }
.appt-no_show { border-left-color: var(--bs-danger-base); opacity: 0.6; }
.appt-cancelled, .appt-converted { opacity: 0.55; text-decoration: line-through; }
.appt-converted { text-decoration: none; }
/* showroom visits: a dashed edge tells them from service at a glance */
.cal-visit { border-left-style: dashed; border-left-color: var(--bs-primary-base); }
.visit-shown, .visit-sold { border-left-color: var(--bs-success-base); }
.visit-lost, .visit-contacted, .visit-new { opacity: 0.55; }
/* no shop hours set: the whole day reads as open */
.cal-unset { background-color: var(--bs-bg-body); }
</style>
