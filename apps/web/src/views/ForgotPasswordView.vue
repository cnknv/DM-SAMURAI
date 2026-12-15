<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Forgot password: emails a one-time reset link (opens /set-password). Public page. The answer is the same
     whether or not the email has an account. -->
<script setup lang="ts">
import { ref } from 'vue';
import { useRoute } from 'vue-router';
import { api } from '../api';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsInput from '../components/ds/DsInput.vue';
import AuthLayout from '../layouts/AuthLayout.vue';

const route = useRoute();
const email = ref(typeof route.query.email === 'string' ? route.query.email : '');
const sent = ref(false);
const error = ref('');
const busy = ref(false);

async function request() {
  error.value = '';
  busy.value = true;
  try {
    await api('/api/password-reset', { body: { email: email.value } });
    sent.value = true;
  } catch {
    error.value = "That didn't go through. Check the email address and try again.";
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <AuthLayout>
    <div v-if="sent" class="vstack gap-4">
      <div>
        <h1 class="h2 mb-1">Check your email</h1>
        <p class="fg-3 mb-0">If {{ email }} has an account, a link to choose a new password is on its way. It works once, for one hour.</p>
      </div>
      <p class="small fg-3 mb-0">No email after a few minutes? Check your spam folder. If your dealership hasn't set up email, ask an owner
        to reset your password under Admin → Users.</p>
      <RouterLink class="small" :to="{ name: 'sign-in' }">Back to sign in</RouterLink>
    </div>
    <form v-else class="vstack gap-4" @submit.prevent="request">
      <div>
        <h1 class="h2 mb-1">Forgot password</h1>
        <p class="fg-3 mb-2">Enter your work email and we'll send you a link to choose a new password.</p>
      </div>
      <DsInput v-model="email" label="Work email" type="email" autocomplete="username" required />
      <DsAlert v-if="error">{{ error }}</DsAlert>
      <DsButton type="submit" class="w-100 mt-2" :loading="busy" :disabled="!email">Email me a link</DsButton>
      <RouterLink class="small" :to="{ name: 'sign-in' }">Back to sign in</RouterLink>
    </form>
  </AuthLayout>
</template>
