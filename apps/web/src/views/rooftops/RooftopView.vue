<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Rooftop (owners and dealer admins): the selected rooftop's details, the doc fee and tax rate new deals start with,
     and the service hours appointments are booked in. -->
<script setup lang="ts">
import { formatPhone } from '@dmsamurai/shared/phone';
import { US_STATES, US_TIME_ZONES } from '@dmsamurai/shared/us';
import { computed, reactive, ref, watch } from 'vue';
import { api, ApiError, type Issue } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsDate from '../../components/ds/DsDate.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsMoney from '../../components/ds/DsMoney.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, loadMe } from '../../session';
import ServiceHoursCard from './ServiceHoursCard.vue';

interface Rooftop {
  name: string; legal_name: string | null; address_line1: string | null; address_line2: string | null; city: string | null;
  state: string | null; postal_code: string | null; phone: string | null; dealer_license_no: string | null;
  dealer_license_expires: string | null; tax_id: string | null; timezone: string; default_doc_fee: string | null; sales_tax_rate: string | null; temp_tag_days: number;
  sells_cars: boolean; has_service: boolean;
}

const f = reactive({
  name: '', legalName: '', addressLine1: '', addressLine2: '', city: '', state: '', postalCode: '', phone: '',
  dealerLicenseNo: '', dealerLicenseExpires: '', taxId: '', timezone: 'America/Chicago', defaultDocFee: '', salesTaxRate: '', tempTagDays: '30',
  sellsCars: true, hasService: true,
});
const savedJson = ref('');
const dirty = computed(() => JSON.stringify(f) !== savedJson.value);
const errors = ref<Record<string, string>>({});
const error = ref('');
const saved = ref(false);
const busy = ref(false);
const loaded = ref(false);

async function load() {
  loaded.value = false;
  error.value = '';
  try {
    const r = await api<Rooftop>('/api/admin/rooftop', { dealershipId: dealershipId.value });
    Object.assign(f, {
      name: r.name, legalName: r.legal_name ?? '', addressLine1: r.address_line1 ?? '', addressLine2: r.address_line2 ?? '',
      city: r.city ?? '', state: r.state ?? '', postalCode: r.postal_code ?? '', phone: r.phone ? formatPhone(r.phone) : '',
      dealerLicenseNo: r.dealer_license_no ?? '', dealerLicenseExpires: r.dealer_license_expires ?? '', taxId: r.tax_id ?? '',
      timezone: r.timezone, defaultDocFee: r.default_doc_fee ?? '0', salesTaxRate: r.sales_tax_rate ?? '0', tempTagDays: String(r.temp_tag_days),
      sellsCars: r.sells_cars, hasService: r.has_service,
    });
    savedJson.value = JSON.stringify(f);
    loaded.value = true;
  } catch {
    error.value = "Couldn't load this rooftop.";
  }
}
watch(dealershipId, load, { immediate: true });

async function save() {
  errors.value = {};
  error.value = '';
  saved.value = false;
  busy.value = true;
  try {
    await api('/api/admin/rooftop', {
      dealershipId: dealershipId.value,
      body: { ...f, dealerLicenseExpires: f.dealerLicenseExpires || null, defaultDocFee: f.defaultDocFee || '0', salesTaxRate: f.salesTaxRate || '0' },
    });
    await Promise.all([load(), loadMe()]); // the header shows the rooftop's name
    saved.value = true;
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') {
      errors.value = Object.fromEntries(err.issues.map((i: Issue) => [i.path, i.message]));
      error.value = 'Check the highlighted fields.';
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
    <h1 class="h2 mb-6">Rooftop</h1>
    <DsAlert v-if="error && !loaded">{{ error }}</DsAlert>

    <form v-else-if="loaded" class="vstack gap-4" style="max-width: 56rem" @submit.prevent="save">
      <DsCard title="What this rooftop does">
        <div class="vstack gap-3">
          <DsCheckbox v-model="f.sellsCars" switch label="Sells cars" hint="Inventory, deals, buy-here-pay-here loans, leads and sales paperwork." />
          <DsCheckbox v-model="f.hasService" switch label="Repair shop" hint="Service: repair orders for customers' cars, and recon on your lot cars. Mobile mechanics too." />
          <div v-if="errors.hasService" class="small fg-danger">{{ errors.hasService }}</div>
          <p class="small fg-3 mb-0">Turning one off hides its menus and pages for everyone here. Nothing is deleted: turn it back on to see it again.</p>
        </div>
      </DsCard>

      <DsCard title="Rooftop">
        <div class="vstack gap-4">
          <div class="grid gap-4 md:grid-cols-2">
            <DsInput v-model="f.name" label="Name" hint="Shown in the app and to customers" :maxlength="100" :error="errors.name" required />
            <DsInput v-model="f.legalName" label="Legal name" hint="On contracts, if different" :maxlength="150" :error="errors.legalName" />
          </div>
          <div class="grid gap-4 md:grid-cols-3">
            <DsInput v-model="f.addressLine1" class="md:col-span-2" label="Street address" :maxlength="100" :error="errors.addressLine1" />
            <DsInput v-model="f.addressLine2" label="Suite" :maxlength="100" />
          </div>
          <div class="grid gap-4 md:grid-cols-4">
            <DsInput v-model="f.city" class="md:col-span-2" label="City" :maxlength="50" :error="errors.city" />
            <DsSelect v-model="f.state" label="State" :options="US_STATES" placeholder="Choose" :error="errors.state" required />
            <DsInput v-model="f.postalCode" label="ZIP" inputmode="numeric" :maxlength="10" :error="errors.postalCode" />
          </div>
          <div class="grid gap-4 md:grid-cols-2">
            <DsInput v-model="f.phone" label="Phone" inputmode="numeric" :maxlength="30" :error="errors.phone" />
            <DsSelect v-model="f.timezone" label="Time zone" :options="US_TIME_ZONES" hint="Sets what &quot;today&quot; means for dates and aging" />
          </div>
        </div>
      </DsCard>

      <DsCard title="License">
        <div class="grid gap-4 md:grid-cols-3">
          <DsInput v-model="f.dealerLicenseNo" label="Dealer license #" :maxlength="50" :error="errors.dealerLicenseNo" />
          <DsDate v-model="f.dealerLicenseExpires" label="License expires" :error="errors.dealerLicenseExpires" />
          <DsInput v-model="f.taxId" label="EIN (federal tax ID)" placeholder="12-3456789" :maxlength="10" :error="errors.taxId" />
        </div>
      </DsCard>

      <DsCard :title="f.sellsCars ? 'Deal defaults' : 'Sales tax'">
        <div class="vstack gap-3">
          <div class="grid gap-4 md:grid-cols-3">
            <DsMoney v-if="f.sellsCars" v-model="f.defaultDocFee" label="Doc fee" :error="errors.defaultDocFee" />
            <DsInput v-model="f.salesTaxRate" label="Sales tax %" inputmode="decimal" :maxlength="7" :error="errors.salesTaxRate" />
            <DsInput v-if="f.sellsCars" v-model="f.tempTagDays" label="Temp tag good for (days)" inputmode="numeric" :maxlength="3"
                     :error="errors.tempTagDays" hint="Your state's limit" />
          </div>
          <p v-if="!f.sellsCars" class="small fg-3 mb-0">Charged on parts and taxed shop fees on repair invoices.</p>
          <p v-else class="small fg-3 mb-0">New deals and repair invoices use the tax rate. Deals already started keep their own doc fee and tax rate.</p>
        </div>
      </DsCard>

      <DsAlert v-if="error">{{ error }}</DsAlert>
      <DsAlert v-if="saved" theme="success">Saved.</DsAlert>
      <div><DsButton type="submit" :loading="busy" :disabled="!dirty">Save</DsButton></div>
    </form>
    <!-- its own save: the rooftop form above doesn't carry it -->
    <div v-if="loaded && f.hasService" class="mt-6" style="max-width: 56rem"><ServiceHoursCard /></div>
  </AppShell>
</template>
