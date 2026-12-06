<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import { computed, ref } from 'vue';
import { authClient, authErrorMessage } from '../auth-client';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsCard from '../components/ds/DsCard.vue';
import DsInput from '../components/ds/DsInput.vue';
import AppShell from '../layouts/AppShell.vue';

const MIN = 12; // same as the API's MIN_PASSWORD_LENGTH

const current = ref('');
const next = ref('');
const confirm = ref('');
const busy = ref(false);
const error = ref('');
const saved = ref(false);

const nextError = computed(() => (next.value && next.value.length < MIN ? `At least ${MIN} characters.` : ''));
const confirmError = computed(() => (confirm.value && confirm.value !== next.value ? "Doesn't match the new password." : ''));

async function save() {
  error.value = '';
  saved.value = false;
  busy.value = true;
  // signs out every other device: a password change is often because one was lost or shared
  const { error: err } = await authClient.changePassword({
    currentPassword: current.value,
    newPassword: next.value,
    revokeOtherSessions: true,
  });
  busy.value = false;
  if (err) {
    error.value = err.status === 400 && err.code === 'INVALID_PASSWORD' ? 'Your current password is not right.' : authErrorMessage(err);
    return;
  }
  current.value = next.value = confirm.value = '';
  saved.value = true;
}
</script>

<template>
  <AppShell>
    <div class="vstack gap-4" style="max-width: 32rem">
      <h1 class="h2 mb-2">Change password</h1>
      <DsCard>
        <form class="vstack gap-4" @submit.prevent="save">
          <DsInput v-model="current" label="Current password" type="password" autocomplete="current-password" required />
          <DsInput
            v-model="next"
            label="New password"
            type="password"
            autocomplete="new-password"
            :hint="`At least ${MIN} characters.`"
            :error="nextError"
            required
          />
          <DsInput v-model="confirm" label="Confirm new password" type="password" autocomplete="new-password" :error="confirmError" required />
          <DsAlert v-if="error">{{ error }}</DsAlert>
          <DsAlert v-if="saved" theme="success">Password changed. You've been signed out on your other devices.</DsAlert>
          <div>
            <DsButton
              type="submit"
              :loading="busy"
              :disabled="!current || next.length < MIN || next !== confirm"
            >Change password</DsButton>
          </div>
        </form>
      </DsCard>
    </div>
  </AppShell>
</template>
