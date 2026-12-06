<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Opened from an invite or password-reset link: /set-password#<token>. Public page. -->
<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import { useRouter } from 'vue-router';
import { api, ApiError } from '../api';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsInput from '../components/ds/DsInput.vue';
import AuthLayout from '../layouts/AuthLayout.vue';

const MIN = 12; // same as the API's MIN_PASSWORD_LENGTH

const router = useRouter();
// read once, then drop it from the address bar so it isn't left in history or a screenshot
const token = location.hash.slice(1);
history.replaceState(history.state, '', location.pathname);

const state = ref<'loading' | 'invalid' | 'form' | 'done'>('loading');
const info = ref<{ purpose: 'invite' | 'reset'; email: string; firstName: string } | null>(null);
const password = ref('');
const confirm = ref('');
const busy = ref(false);
const error = ref('');

const passwordError = computed(() => (password.value && password.value.length < MIN ? `At least ${MIN} characters.` : ''));
const confirmError = computed(() => (confirm.value && confirm.value !== password.value ? "Doesn't match." : ''));

onMounted(async () => {
  try {
    info.value = await api('/api/password-link', { body: { token } });
    state.value = 'form';
  } catch {
    state.value = 'invalid';
  }
});

async function save() {
  error.value = '';
  busy.value = true;
  try {
    await api('/api/password-link/use', { body: { token, password: password.value } });
    state.value = 'done';
  } catch (err) {
    if (err instanceof ApiError && err.code === 'link_invalid') state.value = 'invalid';
    else error.value = err instanceof ApiError && err.code === 'email_taken'
      ? 'An account with this email already exists. Ask the owner for help.'
      : 'Something went wrong. Try again.';
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <AuthLayout>
    <p v-if="state === 'loading'" class="fg-3">Checking your link…</p>

    <div v-else-if="state === 'invalid'" class="vstack gap-3">
      <h1 class="h2 mb-1">This link doesn't work</h1>
      <p class="fg-3 mb-0">It may have been used already, replaced by a newer one, or expired. Ask the owner for a new link.</p>
      <div><DsButton variant="outline" theme="secondary" @click="router.push({ name: 'sign-in' })">Go to sign in</DsButton></div>
    </div>

    <form v-else-if="state === 'form' && info" class="vstack gap-4" @submit.prevent="save">
      <div>
        <h1 class="h2 mb-1">{{ info.purpose === 'invite' ? `Welcome, ${info.firstName}` : 'Choose a new password' }}</h1>
        <p class="fg-3 mb-2">
          {{ info.purpose === 'invite' ? 'Choose a password for your account.' : 'Your old password stops working and you are signed out everywhere.' }}
        </p>
      </div>
      <DsInput :model-value="info.email" label="Work email" type="email" autocomplete="username" readonly />
      <DsInput
        v-model="password"
        label="New password"
        type="password"
        autocomplete="new-password"
        :hint="`At least ${MIN} characters.`"
        :error="passwordError"
        required
      />
      <DsInput v-model="confirm" label="Confirm password" type="password" autocomplete="new-password" :error="confirmError" required />
      <DsAlert v-if="error">{{ error }}</DsAlert>
      <DsButton type="submit" class="w-100 mt-2" :loading="busy" :disabled="password.length < MIN || password !== confirm">
        Set password
      </DsButton>
    </form>

    <div v-else-if="state === 'done'" class="vstack gap-3">
      <h1 class="h2 mb-1">Password set</h1>
      <p class="fg-3 mb-0">Sign in with {{ info?.email }} and your new password.</p>
      <DsButton class="w-100" @click="router.push({ name: 'sign-in' })">Sign in</DsButton>
    </div>
  </AuthLayout>
</template>
