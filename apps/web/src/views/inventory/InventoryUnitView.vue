<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- One vehicle: price & status, cost breakdown, added costs, price history, purchase details. -->
<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import DsTable from '../../components/ds/DsTable.vue';
import { formatDate, formatInt, formatMoment, formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, hasService, myRoles } from '../../session';
import InterestedLeads from './InterestedLeads.vue';
import MarketplaceHelper from './MarketplaceHelper.vue';
import VehiclePhotos from './VehiclePhotos.vue';
import RepairsCard from '../service/RepairsCard.vue';
import TitleCard from '../titles/TitleCard.vue';
import { BUYERS_GUIDE, COST_TYPES, FUEL_TYPES, SOURCE_LABELS, STATUS_LABELS, TITLE_BRANDS, toneBadge, vehicleName, type InventoryRow } from './inventory';

interface Unit extends InventoryRow {
  vehicle_id: string; keys_count: number | null; pack?: string; base_cost?: string; dealer_warranty_terms: string | null;
  body_style: string | null; interior_color: string | null; drivetrain: string | null; engine: string | null; fuel_type: string | null; floorplan_amount?: string | null;
  floorplan_curtailment_due: string | null;
}
interface Detail {
  unit: Unit; showCost: boolean; deal: { id: string; deal_number: string; status: string } | null;
  priceHistory: { list_price: string; changed_at: string; changed_by: string | null }[];
  acquisition?: {
    source: string; purchase_date: string; purchase_price: string; buyer_fee: string; other_fees: string; odometer: number | null;
    arbitration_deadline: string | null; paid_status: string; auction_name: string | null; seller_name: string | null;
  } | null;
  costs?: { id: string; cost_type: string; description: string | null; amount: string; posted_at: string; vendor_name: string | null }[];
}

const SETTABLE = { in_transit: 'In transit', in_recon: 'In recon', available: 'Available', hold: 'On hold' };
const MESSAGES: Record<string, string> = {
  unit_not_editable: 'This vehicle is on a deal or sold, so it can no longer be changed here.',
  not_allowed: 'Only owners, managers and office staff can change inventory.',
  invalid_input: 'Check the highlighted fields.',
};
const message = (err: unknown) => (err instanceof ApiError && MESSAGES[err.code]) || 'Saving failed. Try again.';

const route = useRoute();
const detail = ref<Detail | null>(null);
const loadError = ref('');

async function load() {
  loadError.value = '';
  try {
    detail.value = await api<Detail>(`/api/inventory/${route.params.id}`, { dealershipId: dealershipId.value });
    resetForm();
  } catch (err) {
    loadError.value = err instanceof ApiError && err.status === 404 ? 'Vehicle not found at this rooftop.' : "Couldn't load this vehicle.";
  }
}
watch(() => [route.params.id, dealershipId.value], load, { immediate: true });

const unit = computed(() => detail.value?.unit);
// "Sell this car": shown to anyone who sells, unless the car is already on a deal; disabled with the reason
// when it can't go on a deal yet (the API enforces the same rules)
const showSell = computed(() => !!unit.value && !detail.value?.deal && unit.value.status !== 'sold'
  && myRoles.value.some((r) => ['owner', 'manager', 'office', 'sales', 'f_and_i'].includes(r)));
const sellBlocked = computed(() => {
  const u = unit.value;
  if (!u) return null;
  if (u.status === 'in_transit') return "It's still in transit: change its status when it arrives.";
  if (!['available', 'hold', 'in_recon'].includes(u.status)) return `Can't sell a car that's ${(STATUS_LABELS[u.status] ?? u.status).toLowerCase()}.`;
  if (!u.list_price) return 'Set a list price first.';
  return null;
});
// the window form: for any car still on the lot (a sold car's guide prints from its deal)
const canPrintGuide = computed(() => !!unit.value && unit.value.status !== 'sold'
  && myRoles.value.some((r) => ['owner', 'manager', 'office', 'sales', 'f_and_i'].includes(r)));
const guideUrl = computed(() => `/api/inventory/${String(route.params.id)}/buyers-guide.pdf?dealership=${encodeURIComponent(dealershipId.value ?? '')}`);
// the listing helper: cars for sale, for the people who post them (the API checks again)
const canPostListing = computed(() => unit.value?.status === 'available'
  && myRoles.value.some((r) => ['owner', 'manager', 'office', 'sales'].includes(r)));
const editable = computed(() => !!detail.value?.showCost && !!unit.value && unit.value.status in SETTABLE);

// ---- delete: owners, managers, office; never a car that's been on a deal (the API checks the rest) ----
const router = useRouter();
const canRepair = computed(() => !!unit.value && hasService.value && !['sold', 'wholesaled'].includes(unit.value.status)
  && myRoles.value.some((r) => ['owner', 'manager', 'admin', 'office', 'service_advisor'].includes(r)));
const canDelete = computed(() => !!unit.value && !detail.value?.deal && myRoles.value.some((r) => ['owner', 'manager', 'office'].includes(r)));
const del = reactive({ confirming: false, busy: false, error: '' });
async function deleteCar() {
  del.busy = true;
  del.error = '';
  try {
    await api(`/api/inventory/${unit.value!.id}/delete`, { body: {}, dealershipId: dealershipId.value });
    await router.push({ name: 'inventory' });
  } catch (err) {
    del.error = err instanceof ApiError && err.code === 'car_has_history'
      ? `This car can't be deleted: it has ${(err.body.history as string[] | undefined)?.join(', ') ?? 'history'}.`
      : "Couldn't delete this car. Try again.";
  } finally {
    del.busy = false;
  }
}

// ---- price & status ----
const form = reactive({ status: '', listPrice: '', minPrice: '', lotLocation: '', keysCount: '', buyersGuideType: '', dealerWarrantyTerms: '', busy: false, error: '', saved: false });
// the saved values, in the form's shape
const savedValues = computed(() => {
  const u = detail.value?.unit;
  return u && {
    status: u.status, listPrice: u.list_price ?? '', minPrice: u.min_price ?? '', lotLocation: u.lot_location ?? '',
    keysCount: u.keys_count == null ? '' : String(u.keys_count), buyersGuideType: u.buyers_guide_type,
    dealerWarrantyTerms: u.dealer_warranty_terms ?? '',
  };
});
const changed = computed(() => {
  const v = savedValues.value;
  return !!v && (Object.keys(v) as (keyof typeof v)[]).some((k) => form[k] !== v[k]);
});
function resetForm() {
  if (savedValues.value) Object.assign(form, savedValues.value, { error: '' });
}
const keysError = computed(() => (form.keysCount && !/^\d{1,2}$/.test(form.keysCount) ? 'A number of keys, like 2' : ''));

async function save() {
  form.error = '';
  form.saved = false;
  form.busy = true;
  try {
    await api(`/api/inventory/${route.params.id}`, {
      dealershipId: dealershipId.value,
      body: {
        status: form.status, listPrice: form.listPrice || null, minPrice: form.minPrice || null,
        lotLocation: form.lotLocation, keysCount: form.keysCount ? Number(form.keysCount) : null,
        buyersGuideType: form.buyersGuideType, dealerWarrantyTerms: form.dealerWarrantyTerms,
      },
    });
    await load();
    form.saved = true;
  } catch (err) {
    form.error = message(err);
  } finally {
    form.busy = false;
  }
}

// ---- cost breakdown ----
const costColumns = [{ key: 'item', label: 'Item' }, { key: 'amount', label: 'Amount', align: 'end' as const }];
const costRows = computed(() => {
  const a = detail.value?.acquisition;
  const u = unit.value;
  if (!a || !u) return [];
  const zero = (v: string | undefined) => !v || /^0(\.0+)?$/.test(v);
  return [
    { key: 'price', item: 'Purchase price', amount: a.purchase_price },
    ...(zero(a.buyer_fee) ? [] : [{ key: 'fee', item: 'Buyer fee', amount: a.buyer_fee }]),
    ...(zero(a.other_fees) ? [] : [{ key: 'other', item: 'Other purchase fees', amount: a.other_fees }]),
    ...(detail.value?.costs ?? []).map((c) => ({
      key: c.id, item: c.description || COST_TYPES[c.cost_type] || c.cost_type, amount: c.amount,
      note: [COST_TYPES[c.cost_type], c.vendor_name, formatMoment(c.posted_at)].filter(Boolean).join(' · '),
    })),
    ...(zero(u.pack) ? [] : [{ key: 'pack', item: 'Pack', amount: u.pack ?? '' }]),
    { key: 'total', item: 'Total cost', amount: u.total_cost ?? '', total: true },
  ] as { key: string; item: string; amount: string; note?: string; total?: boolean }[];
});

// ---- added costs ----
const vendors = ref<Record<string, string>>({});
const cost = reactive({ open: false, costType: 'recon', description: '', amount: '', vendorId: '', paid: false, busy: false, error: '' });
async function openCost() {
  Object.assign(cost, { open: true, costType: 'recon', description: '', amount: '', vendorId: '', paid: false, error: '' });
  if (!Object.keys(vendors.value).length) {
    const list = await api<{ id: string; name: string }[]>('/api/vendors', { dealershipId: dealershipId.value });
    vendors.value = Object.fromEntries(list.map((v) => [v.id, v.name]));
  }
}
async function addCost() {
  cost.error = '';
  cost.busy = true;
  try {
    await api(`/api/inventory/${route.params.id}/costs`, {
      dealershipId: dealershipId.value,
      body: { costType: cost.costType, description: cost.description, amount: cost.amount, vendorId: cost.vendorId || null, paid: cost.paid },
    });
    cost.open = false;
    await load();
  } catch (err) {
    cost.error = err instanceof ApiError && err.code === 'invalid_input' ? 'Fill in a description, an amount, and the vendor (or tick "Paid now").' : message(err);
  } finally {
    cost.busy = false;
  }
}
</script>

<template>
  <AppShell>
    <div class="mb-4">
      <RouterLink :to="{ name: 'inventory' }" class="small">← Inventory</RouterLink>
    </div>
    <DsAlert v-if="loadError">{{ loadError }}</DsAlert>

    <template v-else-if="unit">
      <div class="d-flex flex-wrap justify-content-between align-items-start gap-3 mb-6">
        <div>
          <h1 class="h2 mb-1">{{ vehicleName(unit) }}</h1>
          <div class="d-flex flex-wrap gap-2 align-items-center">
            <span class="id">Stock #{{ unit.stock_number }}</span>
            <span class="id fg-3">{{ unit.vin }}</span>
            <DsBadge v-bind="toneBadge(unit.status_tone)">{{ STATUS_LABELS[unit.status] ?? unit.status }}</DsBadge>
            <DsBadge v-bind="toneBadge(unit.age_tone)">{{ unit.days_in_stock }} days</DsBadge>
            <DsBadge v-if="unit.title_brand !== 'clean'" theme="danger">{{ TITLE_BRANDS[unit.title_brand] }} title</DsBadge>
          </div>
        </div>
        <div class="text-end">
          <div class="h3 mb-0">{{ unit.list_price ? formatMoney(unit.list_price, true) : 'Not priced' }}</div>
          <div v-if="detail?.showCost && unit.potential_gross" class="small" :class="unit.potential_gross.startsWith('-') ? 'fg-danger' : 'fg-3'">
            {{ formatMoney(unit.potential_gross, true) }} gross
          </div>
          <div class="d-flex flex-wrap justify-content-end gap-2 mt-2">
            <DsButton v-if="showSell" size="sm" icon="sell" :disabled="!!sellBlocked" @click="$router.push({ name: 'deal-add', query: { unit: unit.id } })">Sell this car</DsButton>
            <DsButton v-if="canPrintGuide" size="sm" variant="outline" icon="print" :href="guideUrl">Print Buyers Guide</DsButton>
            <MarketplaceHelper v-if="canPostListing" :unit-id="unit.id" />
            <DsButton v-if="canRepair" size="sm" variant="outline" icon="service" @click="$router.push({ name: 'service-add', query: { unit: unit.id } })">Repair order</DsButton>
          </div>
          <div v-if="showSell && sellBlocked" class="small fg-3 mt-1">{{ sellBlocked }}</div>
          <RouterLink v-else-if="!showSell && detail?.deal" class="d-inline-block small mt-1" :to="{ name: 'deal', params: { id: detail.deal.id } }">
            {{ detail.deal.status === 'finalized' ? 'Sold on' : 'On' }} deal {{ detail.deal.deal_number }} →
          </RouterLink>
        </div>
      </div>

      <div class="row g-4">
        <div class="col-12 lg:col-8 vstack gap-4">
          <VehiclePhotos :unit-id="unit.id" :vehicle="vehicleName(unit)" />
          <InterestedLeads :unit-id="unit.id" />
          <RepairsCard :vehicle-id="unit.vehicle_id" />
          <TitleCard :unit-id="unit.id" />

          <DsCard title="Price & status">
            <form v-if="editable" class="vstack gap-4" @submit.prevent="save">
              <div class="grid gap-4 md:grid-cols-3">
                <DsSelect v-model="form.status" label="Status" :options="SETTABLE" />
                <DsMoney v-model="form.listPrice" label="List price" hint="What you advertise" />
                <DsMoney v-model="form.minPrice" label="Lowest price" hint="Floor a salesperson can go to" />
              </div>
              <div class="grid gap-4 md:grid-cols-3">
                <DsInput v-model="form.lotLocation" label="Lot location" :maxlength="30" />
                <DsInput v-model="form.keysCount" label="Keys" inputmode="numeric" :maxlength="2" :error="keysError" />
              </div>
              <div class="grid gap-4 md:grid-cols-2">
                <DsSelect v-model="form.buyersGuideType" label="Buyers Guide" :options="BUYERS_GUIDE" />
                <DsInput
                  v-if="form.buyersGuideType.startsWith('dealer_warranty')"
                  v-model="form.dealerWarrantyTerms"
                  label="Warranty terms"
                  placeholder="e.g. 30 days / 1,000 miles, powertrain, 50/50"
                  :maxlength="2000"
                />
              </div>
              <DsAlert v-if="form.error">{{ form.error }}</DsAlert>
              <DsAlert v-if="form.saved" theme="success">Saved.</DsAlert>
              <div class="d-flex gap-2">
                <DsButton type="submit" :loading="form.busy" :disabled="!!keysError">Save</DsButton>
                <DsButton v-if="changed" variant="text" theme="secondary" @click="resetForm">Undo changes</DsButton>
              </div>
            </form>
            <dl v-else class="grid gap-3 md:grid-cols-3 mb-0">
              <div><dt class="small fg-3">Status</dt><dd class="mb-0">{{ STATUS_LABELS[unit.status] }}</dd></div>
              <div><dt class="small fg-3">Lot location</dt><dd class="mb-0">{{ unit.lot_location || '—' }}</dd></div>
              <div><dt class="small fg-3">Buyers Guide</dt><dd class="mb-0">{{ BUYERS_GUIDE[unit.buyers_guide_type] }}</dd></div>
              <p v-if="detail?.showCost" class="small fg-3 mb-0 md:col-span-3">This vehicle is on a deal or sold, so it can't be changed here.</p>
            </dl>
          </DsCard>

          <DsCard v-if="detail?.showCost && detail.acquisition" title="Cost">
            <DsTable :columns="costColumns" :rows="costRows" row-key="key">
              <template #cell-item="{ row }">
                <span :class="{ 'fw-semibold': row.total }">{{ row.item }}</span>
                <div v-if="row.note" class="small fg-3">{{ row.note }}</div>
              </template>
              <template #cell-amount="{ row }">
                <span :class="{ 'fw-semibold': row.total }">{{ formatMoney(row.amount) }}</span>
              </template>
            </DsTable>
            <div class="mt-4">
              <DsButton v-if="!cost.open && editable" variant="outline" theme="secondary" size="sm" @click="openCost">Add a cost</DsButton>
              <form v-if="cost.open" class="vstack gap-4" @submit.prevent="addCost">
                <div class="grid gap-4 md:grid-cols-3">
                  <DsSelect v-model="cost.costType" label="Type" :options="COST_TYPES" />
                  <DsInput v-model="cost.description" label="Description" placeholder="e.g. Front brakes and rotors" :maxlength="200" required />
                  <DsMoney v-model="cost.amount" label="Amount" required />
                </div>
                <div class="grid gap-4 md:grid-cols-2 align-items-end">
                  <DsSelect v-model="cost.vendorId" label="Vendor" :options="vendors" placeholder="Choose a vendor" />
                  <DsCheckbox v-model="cost.paid" label="Paid now" hint="Otherwise it's a bill from the vendor, to pay later" />
                </div>
                <DsAlert v-if="cost.error">{{ cost.error }}</DsAlert>
                <div class="d-flex gap-2">
                  <DsButton type="submit" :loading="cost.busy">Add cost</DsButton>
                  <DsButton variant="text" theme="secondary" @click="cost.open = false">Cancel</DsButton>
                </div>
              </form>
            </div>
          </DsCard>
        </div>

        <div class="col-12 lg:col-4 vstack gap-4">
          <DsCard title="Vehicle">
            <dl class="vstack gap-2 mb-0">
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Miles</dt><dd class="mb-0">{{ formatInt(unit.odometer_in) || '—' }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Color</dt><dd class="mb-0">{{ unit.exterior_color || '—' }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Body</dt><dd class="mb-0">{{ unit.body_style || '—' }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Engine</dt><dd class="mb-0">{{ unit.engine || '—' }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Drivetrain</dt><dd class="mb-0">{{ unit.drivetrain || '—' }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Fuel</dt><dd class="mb-0">{{ (unit.fuel_type && FUEL_TYPES[unit.fuel_type]) || '—' }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Title</dt><dd class="mb-0">{{ TITLE_BRANDS[unit.title_brand] }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Keys</dt><dd class="mb-0">{{ unit.keys_count ?? '—' }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Arrived</dt><dd class="mb-0">{{ formatDate(unit.received_date) || 'Not yet' }}</dd></div>
            </dl>
          </DsCard>

          <DsCard v-if="detail?.acquisition" title="Purchase">
            <dl class="vstack gap-2 mb-0">
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">From</dt><dd class="mb-0 text-end">{{ detail.acquisition.seller_name || SOURCE_LABELS[detail.acquisition.source] }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Bought</dt><dd class="mb-0">{{ formatDate(detail.acquisition.purchase_date) }}</dd></div>
              <div class="d-flex justify-content-between gap-3"><dt class="fg-3 fw-normal">Payment</dt><dd class="mb-0">{{ { paid: 'Paid', unpaid: 'Owed to seller', floored: 'Floorplan' }[detail.acquisition.paid_status] }}</dd></div>
              <div v-if="detail.acquisition.arbitration_deadline" class="d-flex justify-content-between gap-3">
                <dt class="fg-3 fw-normal">Arbitration until</dt><dd class="mb-0">{{ formatDate(detail.acquisition.arbitration_deadline) }}</dd>
              </div>
              <div v-if="unit.floorplan_curtailment_due" class="d-flex justify-content-between gap-3">
                <dt class="fg-3 fw-normal">Curtailment due</dt><dd class="mb-0">{{ formatDate(unit.floorplan_curtailment_due) }}</dd>
              </div>
            </dl>
          </DsCard>

          <DsCard title="Price history">
            <p v-if="!detail?.priceHistory.length" class="fg-3 mb-0">Not priced yet.</p>
            <ol v-else class="list-unstyled vstack gap-2 mb-0">
              <li v-for="(h, i) in detail.priceHistory" :key="h.changed_at" class="d-flex justify-content-between gap-3">
                <span>
                  {{ formatMoney(h.list_price, true) }}
                  <span v-if="i === 0" class="small fg-3">now</span>
                </span>
                <span class="small fg-3 text-end">{{ formatMoment(h.changed_at) }}<template v-if="h.changed_by"><br />{{ h.changed_by }}</template></span>
              </li>
            </ol>
          </DsCard>

          <DsCard v-if="canDelete" title="Delete this car">
            <div class="vstack gap-3">
              <p class="small fg-3 mb-0">
                For a car added by mistake, or one that's gone. Its purchase and costs are reversed in the books,
                and its photos are removed. This can't be undone.
              </p>
              <DsAlert v-if="del.error">{{ del.error }}</DsAlert>
              <template v-if="del.confirming">
                <p class="mb-0"><strong>Delete stock #{{ unit.stock_number }}, {{ vehicleName(unit) }}?</strong></p>
                <div class="d-flex gap-2">
                  <DsButton theme="danger" size="sm" icon="delete" :loading="del.busy" @click="deleteCar">Yes, delete it</DsButton>
                  <DsButton variant="text" theme="secondary" size="sm" @click="del.confirming = false">Cancel</DsButton>
                </div>
              </template>
              <DsButton v-else variant="outline" theme="danger" size="sm" icon="delete" @click="del.confirming = true">Delete car</DsButton>
            </div>
          </DsCard>
        </div>
      </div>
    </template>
    <p v-else class="fg-3">Loading…</p>
  </AppShell>
</template>
