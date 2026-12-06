<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- The customer's name, contact and home address. Used on the customer page and when adding a buyer to a deal. -->
<script setup lang="ts">
import { US_STATES } from '@dmsamurai/shared/us';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsSelect from '../../components/ds/DsSelect.vue';
import { LANGUAGES, PHONE_TYPES, type CustomerForm } from './customer';

const f = defineModel<CustomerForm>({ required: true });
defineProps<{ errors: Record<string, string>; compact?: boolean }>();
const TYPES = { individual: 'Person', business: 'Business' };
</script>

<template>
  <div class="vstack gap-4">
    <div class="grid gap-4 md:grid-cols-4">
      <DsSelect v-model="f.customerType" label="Customer is a" :options="TYPES" />
      <DsInput v-if="f.customerType === 'business'" v-model="f.businessName" class="md:col-span-3" label="Business name" :maxlength="100" :error="errors.businessName" required />
    </div>
    <div class="grid gap-4 md:grid-cols-4">
      <DsInput v-model="f.firstName" label="First name" :maxlength="50" autocomplete="off" :error="errors.firstName" :required="f.customerType === 'individual'" />
      <DsInput v-if="!compact" v-model="f.middleName" label="Middle name" :maxlength="50" autocomplete="off" />
      <DsInput v-model="f.lastName" label="Last name" :maxlength="50" autocomplete="off" :error="errors.lastName" :required="f.customerType === 'individual'" />
      <DsInput v-if="!compact" v-model="f.suffix" label="Suffix" placeholder="Jr., III" :maxlength="10" />
    </div>
    <div class="grid gap-4 md:grid-cols-4">
      <DsInput v-model="f.phone" label="Phone" inputmode="numeric" :maxlength="30" autocomplete="off" :error="errors.phone" />
      <DsSelect v-model="f.phoneType" label="Phone type" :options="PHONE_TYPES" />
      <DsInput v-model="f.email" class="md:col-span-2" label="Email" type="email" :maxlength="200" autocomplete="off" :error="errors.email" />
    </div>
    <div class="grid gap-4 md:grid-cols-4">
      <DsInput v-model="f.line1" class="md:col-span-2" label="Street address" :maxlength="100" autocomplete="off" :error="errors.line1" />
      <DsInput v-model="f.line2" label="Apt / suite" :maxlength="100" autocomplete="off" />
      <DsInput v-if="!compact" v-model="f.county" label="County" hint="For sales tax and title" :maxlength="50" />
    </div>
    <div class="grid gap-4 md:grid-cols-4">
      <DsInput v-model="f.city" class="md:col-span-2" label="City" :maxlength="50" autocomplete="off" :error="errors.city" />
      <DsSelect v-model="f.state" label="State" :options="US_STATES" placeholder="Choose" :error="errors.state" />
      <DsInput v-model="f.postalCode" label="ZIP" inputmode="numeric" :maxlength="10" :error="errors.postalCode" />
    </div>
    <div v-if="!compact" class="grid gap-4 md:grid-cols-4 align-items-end">
      <DsSelect v-model="f.preferredLanguage" label="Language for messages" :options="LANGUAGES" />
      <DsCheckbox v-model="f.doNotContact" class="md:col-span-3" label="Do not contact" hint="No marketing calls, texts or emails" />
    </div>
  </div>
</template>
