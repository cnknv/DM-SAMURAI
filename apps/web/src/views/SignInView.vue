<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import { ref } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { authClient, authErrorMessage } from '../auth-client';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsInput from '../components/ds/DsInput.vue';
import AuthLayout from '../layouts/AuthLayout.vue';

const router = useRouter();
const route = useRoute();
const email = ref('');
const password = ref('');
const code = ref('');
const useBackup = ref(false);
const needsCode = ref(false);
const error = ref('');
const busy = ref(false);

async function goOn() {
  const next = typeof route.query.next === 'string' && route.query.next.startsWith('/') ? route.query.next : '/';
  await router.push(next);
}

async function signIn() {
  error.value = '';
  busy.value = true;
  // rememberMe: false — signed out when the browser closes (shared desks and shop tablets)
  const { data, error: err } = await authClient.signIn.email({ email: email.value, password: password.value, rememberMe: false });
  busy.value = false;
  if (err) {
    error.value = err.status === 401 ? 'Wrong email or password.' : authErrorMessage(err);
    return;
  }
  password.value = '';
  if (data && 'twoFactorRedirect' in data && data.twoFactorRedirect) {
    needsCode.value = true;
    return;
  }
  await goOn();
}

async function verify() {
  error.value = '';
  busy.value = true;
  const value = code.value.replace(/\s/g, '');
  const { error: err } = useBackup.value
    ? await authClient.twoFactor.verifyBackupCode({ code: value })
    : await authClient.twoFactor.verifyTotp({ code: value });
  busy.value = false;
  if (err) {
    error.value = err.status === 401 ? (useBackup.value ? 'That backup code is not valid or was already used.' : "That code didn't match.") : authErrorMessage(err);
    return;
  }
  await goOn();
}
</script>

<template>
  <AuthLayout>
    <form v-if="!needsCode" class="vstack gap-4" @submit.prevent="signIn">
      <div>
        <h1 class="h2 mb-1">Sign in</h1>
        <p class="fg-3 mb-2">Use your dealership account.</p>
      </div>
      <DsInput v-model="email" label="Work email" type="email" autocomplete="username" required />
      <DsInput v-model="password" label="Password" type="password" autocomplete="current-password" required />
      <DsAlert v-if="error">{{ error }}</DsAlert>
      <DsButton type="submit" class="w-100 mt-2" :loading="busy" :disabled="!email || !password">Sign in</DsButton>
      <RouterLink class="small" :to="{ name: 'forgot-password', query: email ? { email } : {} }">Forgot password?</RouterLink>
    </form>

    <form v-else class="vstack gap-4" @submit.prevent="verify">
      <div>
        <h1 class="h2 mb-1">Two-factor code</h1>
        <p class="fg-3 mb-2">{{ useBackup ? 'Enter one of your saved backup codes.' : 'Enter the 6-digit code from your authenticator app.' }}</p>
      </div>
      <DsInput
        v-if="!useBackup"
        v-model="code"
        label="Code"
        inputmode="numeric"
        autocomplete="one-time-code"
        :maxlength="7"
        required
      />
      <DsInput v-else v-model="code" label="Backup code" autocomplete="off" required />
      <DsAlert v-if="error">{{ error }}</DsAlert>
      <DsButton type="submit" class="w-100 mt-2" :loading="busy" :disabled="!code">Verify</DsButton>
      <div class="small">
        <DsButton variant="link" class="p-0 small" @click="useBackup = !useBackup; code = ''; error = ''">
          {{ useBackup ? 'Use the app instead' : 'Use a backup code' }}
        </DsButton>
      </div>
    </form>
  </AuthLayout>
</template>
