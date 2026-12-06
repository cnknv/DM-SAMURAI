<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import QRCode from 'qrcode';
import { computed, ref } from 'vue';
import { useRouter } from 'vue-router';
import { authClient, authErrorMessage } from '../auth-client';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsCard from '../components/ds/DsCard.vue';
import DsInput from '../components/ds/DsInput.vue';
import AppShell from '../layouts/AppShell.vue';
import { loadMe, me } from '../session';

const router = useRouter();
const step = ref<'password' | 'scan' | 'codes'>('password');
const password = ref('');
const code = ref('');
const error = ref('');
const busy = ref(false);
const qr = ref('');
const totpUri = ref('');
const backupCodes = ref<string[]>([]);

// The key in the QR code, for typing into the app by hand, in groups of 4
const manualKey = computed(() => (new URL(totpUri.value || 'otpauth://x').searchParams.get('secret') ?? '').replace(/(.{4})/g, '$1 ').trim());

async function start() {
  error.value = '';
  busy.value = true;
  const { data, error: err } = await authClient.twoFactor.enable({ password: password.value, method: 'totp' });
  busy.value = false;
  if (err || !data || data.method !== 'totp') {
    error.value = err?.status === 400 || err?.status === 401 ? 'That password is not right.' : authErrorMessage(err);
    return;
  }
  password.value = '';
  totpUri.value = data.totpURI;
  backupCodes.value = data.backupCodes;
  qr.value = await QRCode.toDataURL(data.totpURI, { margin: 1, width: 220 });
  step.value = 'scan';
}

async function verify() {
  error.value = '';
  busy.value = true;
  const { error: err } = await authClient.twoFactor.verifyTotp({ code: code.value.replace(/\s/g, '') });
  busy.value = false;
  if (err) {
    error.value = err.status === 401 ? "That code didn't match. Codes change every 30 seconds — try the current one." : authErrorMessage(err);
    return;
  }
  step.value = 'codes';
}

async function done() {
  await loadMe();
  await router.push({ name: 'home' });
}
</script>

<template>
  <AppShell>
    <div class="vstack gap-4" style="max-width: 32rem">
      <h1 class="h2 mb-2">Two-factor sign-in</h1>

      <template v-if="me?.user.twoFactorEnabled && step === 'password'">
        <DsAlert theme="success">Two-factor sign-in is already on for your account.</DsAlert>
        <div><DsButton @click="router.push({ name: 'home' })">Back to home</DsButton></div>
      </template>

      <DsCard v-else-if="step === 'password'" title="Step 1 of 3: confirm it's you">
        <form class="vstack gap-4" @submit.prevent="start">
          <p class="mb-0">
            Owners, managers, F&amp;I and collections staff must use an authenticator app
            (Google Authenticator, Authy, 1Password…) because they can see customers' SSNs and take loan payments.
          </p>
          <DsInput v-model="password" label="Your password" type="password" autocomplete="current-password" required />
          <DsAlert v-if="error">{{ error }}</DsAlert>
          <div><DsButton type="submit" :loading="busy" :disabled="!password">Continue</DsButton></div>
        </form>
      </DsCard>

      <DsCard v-else-if="step === 'scan'" title="Step 2 of 3: scan this code">
        <form class="vstack gap-4" @submit.prevent="verify">
          <p class="mb-0">Open your authenticator app, add an account, and scan the code.</p>
          <img :src="qr" width="220" height="220" alt="QR code for your authenticator app" />
          <p class="mb-0 small">
            Can't scan? Enter this key instead:<br />
            <span class="id">{{ manualKey }}</span>
          </p>
          <DsInput
            v-model="code"
            label="6-digit code from the app"
            inputmode="numeric"
            autocomplete="one-time-code"
            :maxlength="7"
            :error="error"
            required
          />
          <div><DsButton type="submit" :loading="busy" :disabled="code.replace(/\s/g, '').length !== 6">Turn on two-factor</DsButton></div>
        </form>
      </DsCard>

      <DsCard v-else title="Step 3 of 3: save your backup codes" cut>
        <div class="vstack gap-4">
          <p class="mb-0">
            If you lose your phone, each of these codes lets you sign in <strong>once</strong>.
            Print them or keep them in a password manager. They won't be shown again.
          </p>
          <ul class="list-unstyled id grid grid-cols-2 gap-2 mb-0">
            <li v-for="c in backupCodes" :key="c">{{ c }}</li>
          </ul>
          <div><DsButton @click="done">I've saved them</DsButton></div>
        </div>
      </DsCard>
    </div>
  </AppShell>
</template>
