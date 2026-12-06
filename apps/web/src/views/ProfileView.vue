<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import { onMounted, ref } from 'vue';
import { api, ApiError } from '../api';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsCard from '../components/ds/DsCard.vue';
import DsInput from '../components/ds/DsInput.vue';
import AppShell from '../layouts/AppShell.vue';
import { loadMe } from '../session';

interface Profile { firstName: string; lastName: string; email: string }

const firstName = ref('');
const lastName = ref('');
const email = ref('');
const loaded = ref(false);
const busy = ref(false);
const error = ref('');
const saved = ref(false);

onMounted(async () => {
  try {
    const p = await api<Profile>('/api/me/profile');
    firstName.value = p.firstName;
    lastName.value = p.lastName;
    email.value = p.email;
    loaded.value = true;
  } catch {
    error.value = "Couldn't load your details. Reload the page to try again.";
  }
});

async function save() {
  error.value = '';
  saved.value = false;
  busy.value = true;
  try {
    await api('/api/me/profile', { body: { firstName: firstName.value, lastName: lastName.value } });
    await loadMe(); // the header shows the new name
    saved.value = true;
  } catch (err) {
    error.value = err instanceof ApiError && err.status === 400 ? 'First and last name are both required.' : 'Saving failed. Try again.';
  } finally {
    busy.value = false;
  }
}
</script>

<template>
  <AppShell>
    <div class="vstack gap-4" style="max-width: 32rem">
      <h1 class="h2 mb-2">Personal info</h1>
      <DsCard>
        <form class="vstack gap-4" @submit.prevent="save">
          <div class="grid gap-4 md:grid-cols-2">
            <DsInput v-model="firstName" label="First name" autocomplete="given-name" :maxlength="100" required />
            <DsInput v-model="lastName" label="Last name" autocomplete="family-name" :maxlength="100" required />
          </div>
          <DsInput
            :model-value="email"
            label="Work email"
            type="email"
            hint="Your sign-in email. Ask the owner if it needs to change."
            readonly
          />
          <DsAlert v-if="error">{{ error }}</DsAlert>
          <DsAlert v-if="saved" theme="success">Saved.</DsAlert>
          <div>
            <DsButton type="submit" :loading="busy" :disabled="!loaded || !firstName.trim() || !lastName.trim()">Save</DsButton>
          </div>
        </form>
      </DsCard>
    </div>
  </AppShell>
</template>
