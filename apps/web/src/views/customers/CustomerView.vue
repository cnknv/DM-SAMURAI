<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- One person, lead or customer: details (editable), where the lead stands, and their deals. /leads/new adds a lead. -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import NotifyCard, { type NotifyInfo } from '../../components/NotifyCard.vue';
import { formatDate, formatMoment, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { DEAL_STATUS, DEAL_TYPES, dealTone } from '../deals/deal';
import { vehicleName, type InventoryRow } from '../inventory/inventory';
import CustomerFields from './CustomerFields.vue';
import LeadCars, { type Interest } from './LeadCars.vue';
import RepairsCard from '../service/RepairsCard.vue';
import { CUSTOMER_KINDS, customerBody, customerErrors, emptyCustomer, LEAD_SOURCES, LEAD_STATUS } from './customer';

interface Detail {
  customer: { id: string; customer_number: string; customer_type: string; first_name: string | null; middle_name: string | null;
    last_name: string | null; suffix: string | null; business_name: string | null; preferred_language: string | null; do_not_contact: boolean };
  phone: string | null; phoneType: string; email: string | null;
  address: { line1: string; line2: string | null; city: string; state: string | null; postal_code: string | null; county: string | null } | null;
  deals: { id: string; deal_number: string; deal_type: string; status: string; contract_date: string | null; stock_number: string;
    model_year: number; make: string; model: string; trim: string | null; selling_price: string; [k: string]: unknown }[];
  isCustomer: boolean; customerKind: string | null;
  lead: { id: string; status: string; source: string; appointment_at: string | null; interested_in: string | null; lost_reason: string | null } | null;
  interests: Interest[];
  salesperson: { id: string; name: string } | null;
  notify: NotifyInfo;
}

const route = useRoute();
// showroom visit texts and emails: what can be sent now, and why not
const VISIT_NOTICES = { appointment_confirmation: 'Visit confirmation', appointment_reminder: 'Visit reminder' };
const visitUnavailable = computed((): Record<string, string> => {
  const l = detail.value?.lead;
  const why = !l || l.status !== 'appointment' || !l.appointment_at ? 'No visit scheduled. Use "Schedule visit" above.'
    : new Date(l.appointment_at) < new Date() ? 'The visit time has passed. Reschedule it first.' : '';
  return why ? { appointment_confirmation: why, appointment_reminder: why } : {};
});
const router = useRouter();
const isNew = computed(() => route.name === 'lead-add');
const leadForm = ref({ source: 'walk_in', inventoryUnitId: '', appointmentAt: '' });
const cars = ref<Record<string, string>>({});
const visitAt = ref('');
const leadError = ref('');
const staff = ref<Record<string, string>>({});
const lostReason = ref('');
const losing = ref(false);
async function loadStaff() {
  if (Object.keys(staff.value).length) return;
  const rows = await api<{ id: string; name: string }[]>('/api/staff', { dealershipId: dealershipId.value });
  staff.value = Object.fromEntries(rows.map((u) => [u.id, u.name]));
}
async function assign(userId: string) {
  leadError.value = '';
  try {
    await api(`/api/customers/${route.params.id}/lead/assign`, { dealershipId: dealershipId.value, body: { userId: userId || null } });
    await load();
  } catch {
    leadError.value = "Couldn't change the salesperson.";
  }
}
async function setSource(source: string) {
  leadError.value = '';
  try {
    await api(`/api/customers/${route.params.id}/lead/source`, { dealershipId: dealershipId.value, body: { source } });
    await load();
  } catch {
    leadError.value = "Couldn't change where they came from.";
  }
}
// <input type="datetime-local"> value (local time) → ISO with offset, or null
const iso = (v: string) => (v ? new Date(v).toISOString() : null);
const detail = ref<Detail | null>(null);
const form = ref(emptyCustomer());
const errors = ref<Record<string, string>>({});
const error = ref('');
const saved = ref(false);
const busy = ref(false);

async function load() {
  saved.value = false;
  errors.value = {};
  error.value = '';
  leadError.value = '';
  visitAt.value = '';
  if (isNew.value) {
    detail.value = null;
    form.value = { ...emptyCustomer(), phone: typeof route.query.phone === 'string' ? route.query.phone : '' }; // "Add as lead" from the inbox
    leadForm.value = { source: 'walk_in', inventoryUnitId: typeof route.query.unit === 'string' ? route.query.unit : '', appointmentAt: '' };
    try {
      const res = await api<{ rows: InventoryRow[] }>('/api/inventory?pageSize=100', { dealershipId: dealershipId.value });
      cars.value = Object.fromEntries(res.rows.map((u) => [u.id, `${vehicleName(u)} · #${u.stock_number}`]));
    } catch { /* the car is optional */ }
    return;
  }
  try {
    const d = await api<Detail>(`/api/customers/${route.params.id}`, { dealershipId: dealershipId.value });
    detail.value = d;
    // keep the address in step with what they are now: /leads/… for leads, /customers/… for customers
    if (d.isCustomer !== (route.name === 'customer')) await router.replace({ name: d.isCustomer ? 'customer' : 'lead', params: { id: d.customer.id } });
    const c = d.customer;
    const a = d.address;
    form.value = {
      customerType: c.customer_type, firstName: c.first_name ?? '', middleName: c.middle_name ?? '', lastName: c.last_name ?? '',
      suffix: c.suffix ?? '', businessName: c.business_name ?? '', phone: d.phone ?? '', phoneType: d.phoneType, email: d.email ?? '',
      line1: a?.line1 ?? '', line2: a?.line2 ?? '', city: a?.city ?? '', state: a?.state ?? '', postalCode: a?.postal_code ?? '',
      county: a?.county ?? '', preferredLanguage: c.preferred_language ?? 'en', doNotContact: c.do_not_contact,
    };
  } catch {
    error.value = "Couldn't load this customer.";
  }
}
watch(() => [route.params.id, route.name, dealershipId.value], load, { immediate: true });

async function save() {
  errors.value = {};
  error.value = '';
  saved.value = false;
  busy.value = true;
  try {
    if (isNew.value) {
      const l = leadForm.value;
      const res = await api<{ id: string }>('/api/leads', {
        dealershipId: dealershipId.value,
        body: { customer: customerBody(form.value), lead: { source: l.source, inventoryUnitId: l.inventoryUnitId || null, appointmentAt: iso(l.appointmentAt) } },
      });
      await router.replace({ name: 'lead', params: { id: res.id } });
    } else {
      await api(`/api/customers/${route.params.id}`, { dealershipId: dealershipId.value, body: customerBody(form.value) });
      await load();
      saved.value = true;
    }
  } catch (err) {
    errors.value = customerErrors(err);
    error.value = Object.keys(errors.value).length ? 'Check the highlighted fields.' : 'Saving failed. Try again.';
  } finally {
    busy.value = false;
  }
}

async function moveLead(status: string) {
  leadError.value = '';
  if (status === 'appointment' && !visitAt.value) {
    leadError.value = 'Pick the date and time of the visit.';
    return;
  }
  busy.value = true;
  try {
    await api(`/api/customers/${route.params.id}/lead`, {
      dealershipId: dealershipId.value,
      body: { status, ...(status === 'appointment' && { appointmentAt: iso(visitAt.value) }), ...(status === 'lost' && { lostReason: lostReason.value }) },
    });
    losing.value = false;
    lostReason.value = '';
    await load();
  } catch {
    leadError.value = "Couldn't update the lead. Try again.";
  } finally {
    busy.value = false;
  }
}

const dealColumns = [
  { key: 'deal_number', label: 'Deal' }, { key: 'vehicle', label: 'Vehicle' }, { key: 'deal_type', label: 'Type' },
  { key: 'status', label: 'Status' }, { key: 'contract_date', label: 'Date' }, { key: 'selling_price', label: 'Price', align: 'end' as const },
];
const title = computed(() => (isNew.value ? 'Add lead' : form.value.customerType === 'business'
  ? form.value.businessName : `${form.value.firstName} ${form.value.lastName}`.trim()));
</script>

<template>
  <AppShell>
    <div class="mb-4">
      <RouterLink v-if="route.name === 'customer'" :to="{ name: 'customers' }" class="small">← Customers</RouterLink>
      <RouterLink v-else :to="{ name: 'leads' }" class="small">← Leads</RouterLink>
    </div>
    <div class="d-flex flex-wrap align-items-center gap-3 mb-6">
      <h1 class="h2 mb-0">{{ title }}</h1>
      <span v-if="detail" class="id fg-3">{{ detail.customer.customer_number }}</span>
      <DsBadge v-if="detail" :theme="detail.isCustomer ? 'success' : 'info'">{{ detail.isCustomer ? `${CUSTOMER_KINDS[detail.customerKind ?? ''] ?? ''} customer`.trim() : 'Lead' }}</DsBadge>
    </div>

    <div class="vstack gap-4" style="max-width: 64rem">
      <form @submit.prevent="save">
        <DsCard title="Details">
          <div class="vstack gap-4">
            <CustomerFields v-model="form" :errors="errors" />
            <div v-if="isNew" class="row g-4">
              <div class="md:col-4"><DsSelect v-model="leadForm.source" label="Where they came from" :options="LEAD_SOURCES" required /></div>
              <div class="md:col-8">
                <DsSelect v-model="leadForm.inventoryUnitId" label="Car they're interested in" :options="{ '': 'Not sure yet', ...cars }" />
              </div>
              <div class="md:col-4">
                <DsInput v-model="leadForm.appointmentAt" type="datetime-local" label="Showroom visit" hint="Leave empty if not scheduled yet."
                  :error="errors.appointmentAt" />
              </div>
            </div>
            <DsAlert v-if="error">{{ error }}</DsAlert>
            <DsAlert v-if="saved" theme="success">Saved.</DsAlert>
            <div class="d-flex gap-2">
              <DsButton type="submit" :loading="busy">{{ isNew ? 'Add lead' : 'Save' }}</DsButton>
              <DsButton v-if="isNew" variant="text" theme="secondary" @click="router.push({ name: 'leads' })">Cancel</DsButton>
            </div>
          </div>
        </DsCard>
      </form>

      <DsCard v-if="detail && (!detail.isCustomer || detail.lead)" title="Lead">
        <div class="vstack gap-4">
          <dl v-if="detail.lead" class="row g-3 mb-0">
            <div class="md:col-4"><dt class="fw-normal fg-3">Status</dt><dd class="mb-0"><DsBadge theme="info">{{ LEAD_STATUS[detail.lead.status] ?? detail.lead.status }}</DsBadge></dd></div>
            <div class="md:col-4">
              <DsSelect :model-value="detail.lead.source" label="Came from" :options="LEAD_SOURCES" @update:model-value="setSource" />
            </div>
            <div class="md:col-4"><dt class="fw-normal fg-3">Showroom visit</dt><dd class="mb-0">{{ detail.lead.appointment_at ? formatMoment(detail.lead.appointment_at) : 'Not scheduled' }}</dd></div>
            <div v-if="detail.lead.status === 'lost' && detail.lead.lost_reason" class="col-12"><dt class="fw-normal fg-3">Why lost</dt><dd class="mb-0">{{ detail.lead.lost_reason }}</dd></div>
            <div class="md:col-6" @focusin="loadStaff">
              <DsSelect :model-value="detail.salesperson?.id ?? ''" label="Salesperson"
                :options="{ '': 'Nobody', ...(detail.salesperson ? { [detail.salesperson.id]: detail.salesperson.name } : {}), ...staff }"
                @update:model-value="assign" />
            </div>
          </dl>
          <p v-else class="fg-3 mb-0">Not tracked as a lead yet. Schedule a visit or mark them contacted to start.</p>
          <template v-if="!detail.isCustomer">
            <div class="d-flex flex-wrap align-items-end gap-2">
              <div style="max-width: 16rem"><DsInput v-model="visitAt" type="datetime-local" label="Visit date and time" /></div>
              <DsButton variant="outline" :disabled="busy" @click="moveLead('appointment')">{{ detail.lead?.appointment_at ? 'Reschedule visit' : 'Schedule visit' }}</DsButton>
            </div>
            <div class="d-flex flex-wrap gap-2">
              <DsButton icon="finalize" :disabled="busy" @click="moveLead('shown')">They came in</DsButton>
              <DsButton v-if="!detail.lead || detail.lead.status === 'new'" variant="outline" :disabled="busy" @click="moveLead('contacted')">Mark contacted</DsButton>
              <DsButton v-if="detail.lead?.status === 'lost'" variant="outline" :disabled="busy" @click="moveLead('contacted')">Reopen</DsButton>
              <DsButton v-else-if="detail.lead && !losing" variant="text" theme="secondary" :disabled="busy" @click="losing = true">Mark lost</DsButton>
            </div>
            <form v-if="losing" class="d-flex flex-wrap align-items-end gap-2" @submit.prevent="moveLead('lost')">
              <div class="flex-grow-1" style="max-width: 28rem">
                <DsInput v-model="lostReason" label="Why did we lose them?" placeholder="Bought elsewhere, credit, stopped answering…" :maxlength="200" />
              </div>
              <DsButton type="submit" variant="outline" :disabled="busy">Mark lost</DsButton>
              <DsButton variant="text" theme="secondary" @click="losing = false">Cancel</DsButton>
            </form>
            <p class="small fg-3 mb-0">They become a customer when they come in for a visit or sign for a car.</p>
          </template>
          <DsAlert v-if="leadError">{{ leadError }}</DsAlert>
        </div>
      </DsCard>

      <NotifyCard v-if="detail?.lead" :info="detail.notify" :send-url="`/api/customers/${detail.customer.id}/notify`" :messages-url="`/api/customers/${detail.customer.id}/messages`" :notices="VISIT_NOTICES"
        :customer-id="detail.customer.id" :unavailable="visitUnavailable"
        :errors="{ no_visit: 'No visit is scheduled. Schedule one first.', visit_passed: 'The visit time has passed. Reschedule it first.' }" @sent="load" />

      <LeadCars v-if="detail" :person-id="detail.customer.id" :cars="detail.interests" @changed="load" />

      <DsCard v-if="detail" title="Deals">
        <DsTable :columns="dealColumns" :rows="detail.deals" row-key="id" empty="No deals yet.">
          <template #cell-deal_number="{ row }"><RouterLink class="id" :to="{ name: 'deal', params: { id: row.id } }">{{ row.deal_number }}</RouterLink></template>
          <template #cell-vehicle="{ row }">{{ vehicleName(row) }} <span class="id fg-3">#{{ row.stock_number }}</span></template>
          <template #cell-deal_type="{ row }">{{ DEAL_TYPES[row.deal_type] ?? row.deal_type }}</template>
          <template #cell-status="{ row }"><DsBadge v-bind="dealTone(row.status)">{{ DEAL_STATUS[row.status] ?? row.status }}</DsBadge></template>
          <template #cell-contract_date="{ row }">{{ formatDate(row.contract_date) }}</template>
          <template #cell-selling_price="{ row }">{{ formatMoney(row.selling_price, true) }}</template>
        </DsTable>
      </DsCard>

      <RepairsCard v-if="detail && !isNew" :customer-id="detail.customer.id" />
    </div>
  </AppShell>
</template>
