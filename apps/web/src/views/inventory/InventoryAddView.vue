<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Buying a car: vehicle → purchase → arrival. Posts the purchase to the books. -->
<script setup lang="ts">
import { computed, onMounted, reactive, ref, watch } from 'vue';
import { useRouter } from 'vue-router';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import { formatMoney } from '../../format';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId } from '../../session';
import { FUEL_TYPES, SOURCE_LABELS, TITLE_BRANDS } from './inventory';

const router = useRouter();
const SOURCES = Object.fromEntries(
  ['auction', 'online_auction', 'wholesaler', 'street_purchase', 'dealer_trade', 'other'].map((k) => [k, SOURCE_LABELS[k]!]),
);
const FROM_VENDOR = ['auction', 'online_auction', 'wholesaler'];
const PAID = { paid: 'Paid', unpaid: 'Owed to the seller', floored: 'Floorplan' };
const ARRIVAL = { in_transit: 'In transit (not here yet)', in_recon: 'Here — going to recon', available: 'Here — ready to sell' };

// today in the browser's zone, as YYYY-MM-DD
const now = new Date();
const today = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;

const f = reactive({
  vin: '', modelYear: '', make: '', model: '', trim: '', bodyStyle: '', engine: '', drivetrain: '', fuelType: '', exteriorColor: '', titleBrand: 'clean', odometer: '',
  source: 'auction', sellerVendorId: '', purchaseDate: today, purchasePrice: '', buyerFee: '', otherFees: '',
  paidStatus: 'paid', floorplanLenderId: '', floorplanAmount: '',
  status: 'in_transit', stockNumber: '', lotLocation: '', listPrice: '',
});
const errors = ref<Record<string, string>>({});
const error = ref('');
const busy = ref(false);

const vendors = ref<{ id: string; name: string; vendor_type: string }[]>([]);
const lenders = ref<Record<string, string>>({});
onMounted(async () => {
  const [v, l] = await Promise.all([
    api<typeof vendors.value>('/api/vendors', { dealershipId: dealershipId.value }),
    api<{ id: string; name: string }[]>('/api/floorplan-lenders', { dealershipId: dealershipId.value }),
  ]);
  vendors.value = v;
  lenders.value = Object.fromEntries(l.map((x) => [x.id, x.name]));
});
const sellerOptions = computed(() => Object.fromEntries(
  vendors.value.filter((v) => v.vendor_type === 'auction' || v.vendor_type === 'wholesaler').map((v) => [v.id, v.name]),
));

const vinError = computed(() => {
  const v = f.vin.trim().toUpperCase();
  if (!v) return '';
  if (/[IOQ]/.test(v)) return 'VINs never use the letters I, O or Q';
  return /^[A-HJ-NPR-Z0-9]{17}$/.test(v) ? '' : `${v.length} of 17 characters`;
});
const digits = (v: string) => v.replace(/[,\s]/g, '');

// Look the VIN up as soon as it's complete and fill in the vehicle fields. A field the user typed
// themselves is kept; one filled from an earlier VIN is replaced.
const DECODED = ['modelYear', 'make', 'model', 'trim', 'bodyStyle', 'engine', 'drivetrain', 'fuelType'] as const;
type Decoded = Record<(typeof DECODED)[number], string | number | null> & { warning: string | null };
const vinNote = ref('');
let filled: Partial<Record<(typeof DECODED)[number], string>> = {};
watch(() => f.vin.trim().toUpperCase(), async (vin) => {
  if (vin.length !== 17 || vinError.value) return;
  vinNote.value = 'Looking up this VIN…';
  try {
    const d = await api<Decoded>(`/api/vin/${vin}`);
    if (vin !== f.vin.trim().toUpperCase()) return; // VIN changed while waiting
    const next: typeof filled = {};
    for (const k of DECODED) {
      const v = d[k] == null ? '' : String(d[k]);
      if (v && (!f[k] || f[k] === filled[k])) f[k] = next[k] = v;
    }
    filled = next;
    vinNote.value = d.warning ? `Filled in from the VIN, but check it: ${d.warning}` : 'Filled in from the VIN. Check the trim.';
  } catch (err) {
    if (vin !== f.vin.trim().toUpperCase()) return;
    const code = err instanceof ApiError ? err.code : '';
    vinNote.value = code === 'decoder_off' ? '' : code === 'vin_not_found'
      ? 'No match for this VIN. Enter the details below.'
      : "Couldn't look up the VIN right now. Enter the details below.";
  }
});

async function submit() {
  errors.value = {};
  error.value = '';
  busy.value = true;
  try {
    const res = await api<{ id: string; stockNumber: string }>('/api/inventory', {
      dealershipId: dealershipId.value,
      body: {
        vin: f.vin, modelYear: Number(f.modelYear), make: f.make, model: f.model, trim: f.trim, bodyStyle: f.bodyStyle,
        engine: f.engine, drivetrain: f.drivetrain, fuelType: f.fuelType || null,
        exteriorColor: f.exteriorColor, titleBrand: f.titleBrand, odometer: Number(digits(f.odometer)),
        source: f.source, sellerVendorId: FROM_VENDOR.includes(f.source) && f.sellerVendorId ? f.sellerVendorId : null,
        purchaseDate: f.purchaseDate, purchasePrice: f.purchasePrice, buyerFee: f.buyerFee || '0', otherFees: f.otherFees || '0',
        paidStatus: f.paidStatus,
        floorplanLenderId: f.paidStatus === 'floored' ? f.floorplanLenderId || null : null,
        floorplanAmount: f.paidStatus === 'floored' ? f.floorplanAmount || null : null,
        status: f.status, stockNumber: f.stockNumber, lotLocation: f.lotLocation, listPrice: f.listPrice || null,
      },
    });
    await router.push({ name: 'inventory-unit', params: { id: res.id } });
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') {
      errors.value = Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]));
      error.value = 'Check the highlighted fields.';
    } else if (err instanceof ApiError && err.code === 'vin_in_stock') {
      errors.value = { vin: 'This VIN is already in stock.' };
      error.value = 'This car is already in inventory.';
    } else if (err instanceof ApiError && err.code === 'stock_number_taken') {
      errors.value = { stockNumber: 'Already used. Leave it blank to get the next free number.' };
      error.value = 'That stock number is taken.';
    } else {
      error.value = 'Saving failed. Try again.';
    }
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <AppShell>
    <div class="mb-4"><RouterLink :to="{ name: 'inventory' }" class="small">← Inventory</RouterLink></div>
    <h1 class="h2 mb-6">Add vehicle</h1>

    <form class="vstack gap-4" style="max-width: 56rem" @submit.prevent="submit">
      <DsCard title="Vehicle">
        <div class="vstack gap-4">
          <div class="grid gap-4 md:grid-cols-3">
            <DsInput v-model="f.vin" label="VIN" :maxlength="17" :error="errors.vin || vinError" :hint="vinNote || undefined" autocomplete="off" required />
            <DsInput v-model="f.modelYear" label="Year" inputmode="numeric" :maxlength="4" :error="errors.modelYear" required />
            <DsInput v-model="f.odometer" label="Miles" inputmode="numeric" :maxlength="9" :error="errors.odometer" required />
          </div>
          <div class="grid gap-4 md:grid-cols-3">
            <DsInput v-model="f.make" label="Make" :maxlength="50" :error="errors.make" required />
            <DsInput v-model="f.model" label="Model" :maxlength="50" :error="errors.model" required />
            <DsInput v-model="f.trim" label="Trim" :maxlength="50" />
          </div>
          <div class="grid gap-4 md:grid-cols-3">
            <DsInput v-model="f.bodyStyle" label="Body" placeholder="Sedan, SUV, Crew Cab…" :maxlength="50" />
            <DsInput v-model="f.exteriorColor" label="Color" :maxlength="50" />
            <DsSelect v-model="f.titleBrand" label="Title" :options="TITLE_BRANDS" />
          </div>
          <div class="grid gap-4 md:grid-cols-3">
            <DsInput v-model="f.engine" label="Engine" placeholder="2.5L 4-cyl" :maxlength="50" />
            <DsInput v-model="f.drivetrain" label="Drivetrain" placeholder="FWD, RWD, AWD, 4WD" :maxlength="30" />
            <DsSelect v-model="f.fuelType" label="Fuel" :options="FUEL_TYPES" placeholder="Choose one" :error="errors.fuelType" />
          </div>
        </div>
      </DsCard>

      <DsCard title="Purchase">
        <div class="vstack gap-4">
          <div class="grid gap-4 md:grid-cols-3">
            <DsSelect v-model="f.source" label="Bought from" :options="SOURCES" />
            <DsSelect
              v-if="FROM_VENDOR.includes(f.source)"
              v-model="f.sellerVendorId"
              label="Auction / wholesaler"
              :options="sellerOptions"
              placeholder="Choose one"
            />
            <DsDate v-model="f.purchaseDate" label="Purchase date" :max="today" :error="errors.purchaseDate" required />
          </div>
          <div class="grid gap-4 md:grid-cols-3">
            <DsMoney v-model="f.purchasePrice" label="Price paid" :error="errors.purchasePrice" required />
            <DsMoney v-model="f.buyerFee" label="Buyer fee" :error="errors.buyerFee" />
            <DsMoney v-model="f.otherFees" label="Other fees" hint="Gate, inspection…" :error="errors.otherFees" />
          </div>
          <div class="grid gap-4 md:grid-cols-3">
            <DsSelect v-model="f.paidStatus" label="Payment" :options="PAID" />
            <template v-if="f.paidStatus === 'floored'">
              <DsSelect v-model="f.floorplanLenderId" label="Floorplan company" :options="lenders" placeholder="Choose one" :error="errors.floorplanLenderId" />
              <DsMoney v-model="f.floorplanAmount" label="Amount floored" :hint="f.purchasePrice ? `Rest of ${formatMoney(f.purchasePrice)} comes from the bank` : undefined" />
            </template>
          </div>
        </div>
      </DsCard>

      <DsCard title="Arrival & pricing">
        <div class="grid gap-4 md:grid-cols-4">
          <DsSelect v-model="f.status" label="Where is it?" :options="ARRIVAL" />
          <DsInput v-model="f.stockNumber" label="Stock #" hint="Blank: next number" :maxlength="20" :error="errors.stockNumber" />
          <DsInput v-model="f.lotLocation" label="Lot location" :maxlength="30" />
          <DsMoney v-model="f.listPrice" label="List price" hint="Can wait until after recon" :error="errors.listPrice" />
        </div>
      </DsCard>

      <DsAlert v-if="error">{{ error }}</DsAlert>
      <div class="d-flex gap-2">
        <DsButton type="submit" :loading="busy" :disabled="!!vinError">Add to inventory</DsButton>
        <DsButton variant="text" theme="secondary" @click="router.push({ name: 'inventory' })">Cancel</DsButton>
      </div>
    </form>
  </AppShell>
</template>
