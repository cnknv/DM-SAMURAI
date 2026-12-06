<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import { US_STATES, US_TIME_ZONES } from '@dmsamurai/shared/us';
import { reactive, ref } from 'vue';
import { useRouter } from 'vue-router';
import { api, ApiError } from '../api';
import { authClient, authErrorMessage } from '../auth-client';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsCheckbox from '../components/ds/DsCheckbox.vue';
import DsInput from '../components/ds/DsInput.vue';
import DsSelect from '../components/ds/DsSelect.vue';
import AuthLayout from '../layouts/AuthLayout.vue';
import { markSetupDone } from '../router';

const MIN_PASSWORD = 12; // same as the API

const router = useRouter();
const form = reactive({
  dealershipName: '', state: '', timezone: 'America/Chicago', defaultDocFee: '', salesTaxRate: '',
  firstName: '', lastName: '', email: '', password: '', confirm: '', demoData: false,
});
const demoFailed = ref(false);
const errors = ref<Record<string, string>>({});
const formError = ref('');
const saving = ref(false);

const AMOUNT = /^\d+(\.\d+)?$/;

function check(): boolean {
  const e: Record<string, string> = {};
  if (!form.dealershipName.trim()) e.dealershipName = 'Enter the dealership name.';
  if (!form.state) e.state = 'Choose a state.';
  if (!AMOUNT.test(form.defaultDocFee.trim())) e.defaultDocFee = 'Enter an amount like 150 or 150.00 (0 if none).';
  if (!AMOUNT.test(form.salesTaxRate.trim())) e.salesTaxRate = 'Enter a percent like 8.25.';
  if (!form.firstName.trim()) e.firstName = 'Enter your first name.';
  if (!form.lastName.trim()) e.lastName = 'Enter your last name.';
  if (!form.email.includes('@')) e.email = 'Enter your email address.';
  if (form.password.length < MIN_PASSWORD) e.password = `Use at least ${MIN_PASSWORD} characters.`;
  else if (form.password !== form.confirm) e.confirm = "The passwords don't match.";
  errors.value = e;
  return Object.keys(e).length === 0;
}

// API field path → form field
const FIELD: Record<string, string> = {
  'dealership.name': 'dealershipName', 'dealership.state': 'state', 'dealership.timezone': 'timezone',
  'dealership.defaultDocFee': 'defaultDocFee', 'dealership.salesTaxRate': 'salesTaxRate',
  'owner.firstName': 'firstName', 'owner.lastName': 'lastName', 'owner.email': 'email', 'owner.password': 'password',
};

async function submit() {
  formError.value = '';
  if (!check()) return;
  saving.value = true;
  try {
    const res = await api<{ demoData: 'loaded' | 'failed' | 'none' }>('/api/setup', {
      body: {
        owner: { firstName: form.firstName, lastName: form.lastName, email: form.email, password: form.password },
        dealership: {
          name: form.dealershipName, state: form.state, timezone: form.timezone,
          defaultDocFee: form.defaultDocFee, salesTaxRate: form.salesTaxRate,
        },
        demoData: form.demoData,
      },
    });
    markSetupDone();
    // rememberMe: false — the first sign-in may be on any machine
    const { error } = await authClient.signIn.email({ email: form.email, password: form.password, rememberMe: false });
    if (error) {
      formError.value = authErrorMessage(error);
      return;
    }
    if (res.demoData === 'failed') demoFailed.value = true; // stays here until they read it
    else await router.push({ name: 'two-factor' });
  } catch (err) {
    if (err instanceof ApiError && err.code === 'invalid_input') {
      errors.value = Object.fromEntries(err.issues.map((i) => [FIELD[i.path] ?? i.path, i.message]));
      formError.value = 'Some fields need a second look.';
    } else if (err instanceof ApiError && err.status === 404) {
      formError.value = 'Setup has already been completed. Sign in instead.';
    } else {
      formError.value = "Couldn't finish setup. Check the server logs and try again.";
    }
  } finally {
    saving.value = false;
  }
}
</script>

<template>
  <AuthLayout width="34rem">
    <h1 class="h2 mb-1">Set up DM Samurai</h1>
    <p class="fg-3 mb-6">
      This runs once. Create the owner account, then turn on two-factor sign-in.
      You can change these details later.
    </p>

    <form class="vstack gap-6" novalidate @submit.prevent="submit">
      <section class="vstack gap-4">
        <h2 class="h5 mb-0">Your dealership</h2>
        <DsInput v-model="form.dealershipName" label="Dealership name" autocomplete="organization" :error="errors.dealershipName" required />
        <div class="grid md:grid-cols-2 gap-4">
          <DsSelect v-model="form.state" label="State" :options="US_STATES" placeholder="Choose a state" :error="errors.state" required />
          <DsSelect v-model="form.timezone" label="Time zone" :options="US_TIME_ZONES" :error="errors.timezone" required />
        </div>
        <div class="grid md:grid-cols-2 gap-4">
          <DsInput v-model="form.defaultDocFee" label="Default doc fee ($)" inputmode="decimal" hint="0 if you don't charge one." :error="errors.defaultDocFee" required />
          <DsInput v-model="form.salesTaxRate" label="Sales tax rate (%)" inputmode="decimal" hint="Your default, e.g. 8.25." :error="errors.salesTaxRate" required />
        </div>
      </section>

      <section class="vstack gap-4">
        <h2 class="h5 mb-0">Owner account</h2>
        <div class="grid md:grid-cols-2 gap-4">
          <DsInput v-model="form.firstName" label="First name" autocomplete="given-name" :error="errors.firstName" required />
          <DsInput v-model="form.lastName" label="Last name" autocomplete="family-name" :error="errors.lastName" required />
        </div>
        <DsInput v-model="form.email" label="Work email" type="email" autocomplete="email" :error="errors.email" required />
        <DsInput v-model="form.password" label="Password" type="password" autocomplete="new-password" :hint="`At least ${MIN_PASSWORD} characters.`" :error="errors.password" required />
        <DsInput v-model="form.confirm" label="Confirm password" type="password" autocomplete="new-password" :error="errors.confirm" required />
      </section>

      <section class="vstack gap-2">
        <h2 class="h5 mb-0">Demo data</h2>
        <DsCheckbox v-model="form.demoData" label="Start with demo data"
          hint="Fills your dealership with a made-up lot to try things out: about 30 cars with pictures, customers, sold deals, trade-ins and open quotes, all posted to the books. Leave it off for a real dealership: demo records can't be removed in one step." />
      </section>

      <template v-if="demoFailed">
        <DsAlert theme="warning">
          Your dealership is set up, but the demo data couldn't be loaded, so it starts empty. The server log has the details.
        </DsAlert>
        <DsButton class="w-100" @click="router.push({ name: 'two-factor' })">Continue</DsButton>
      </template>
      <template v-else>
        <DsAlert v-if="formError">{{ formError }}</DsAlert>
        <DsButton type="submit" class="w-100" :loading="saving">{{ form.demoData ? 'Create owner account and load demo' : 'Create owner account' }}</DsButton>
      </template>
    </form>
  </AuthLayout>
</template>
