<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRouter } from 'vue-router';
import { api, ApiError } from '../api';
import DsAlert from '../components/ds/DsAlert.vue';
import DsButton from '../components/ds/DsButton.vue';
import DsCard from '../components/ds/DsCard.vue';
import DsSelect from '../components/ds/DsSelect.vue';
import AppShell from '../layouts/AppShell.vue';
import { dealershipId, me } from '../session';

interface Dealership { id: string; name: string; timezone: string; roles: string[] }

const router = useRouter();
const dealership = ref<Dealership | null>(null);
const problem = ref('');
const loading = ref(false);

const options = computed(() => Object.fromEntries((me.value?.dealerships ?? []).map((d) => [d.id, d.name])));

watch(dealershipId, async (id) => {
  dealership.value = null;
  problem.value = '';
  if (!id) return;
  loading.value = true;
  try {
    dealership.value = await api<Dealership>('/api/dealership', { dealershipId: id });
  } catch (err) {
    problem.value = err instanceof ApiError ? err.code : 'request_failed';
  } finally {
    loading.value = false;
  }
}, { immediate: true });

</script>

<template>
  <AppShell>
    <div class="vstack gap-4" style="max-width: 40rem">
      <h1 class="h2 mb-2">Hello, {{ me?.user.name }}</h1>

      <DsAlert v-if="!me?.dealerships.length" theme="warning">
        Your account isn't linked to a dealership yet. Ask the owner to give you a role.
      </DsAlert>

      <template v-else>
        <DsSelect v-if="me.dealerships.length > 1" v-model="dealershipId" label="Dealership" :options="options" />

        <DsAlert v-if="problem === 'two_factor_required'" theme="warning">
          Your role here needs two-factor sign-in before you can open this dealership's data.
          <div class="mt-3"><DsButton @click="router.push({ name: 'two-factor' })">Set up two-factor</DsButton></div>
        </DsAlert>
        <DsAlert v-else-if="problem">Couldn't open this dealership ({{ problem }}).</DsAlert>

        <DsCard v-if="dealership" :title="dealership.name" cut>
          <dl class="mb-0">
            <dt>Your role</dt>
            <dd>{{ dealership.roles.join(', ') }}</dd>
            <dt>Time zone</dt>
            <dd>{{ dealership.timezone }}</dd>
            <dt>Two-factor sign-in</dt>
            <dd class="mb-0">{{ me.user.twoFactorEnabled ? 'On' : 'Off' }}</dd>
          </dl>
        </DsCard>
        <p v-else-if="loading" class="fg-3">Loading…</p>
      </template>

      <p class="fg-3 small mb-0">Inventory, deals, loans and the shop come next.</p>
    </div>
  </AppShell>
</template>
