<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Signed-in screens: the design system's app-shell (inventory.html) plus a top header with the user menu. -->
<script setup lang="ts">
import { computed } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { authClient } from '../auth-client';
import DsAvatar from '../components/ds/DsAvatar.vue';
import DsDropdown from '../components/ds/DsDropdown.vue';
import DsDropdownItem from '../components/ds/DsDropdownItem.vue';
import { logoMark } from '../logos';
import { dealershipId, isOwner, me } from '../session';
import { theme } from '../theme';

const route = useRoute();
const router = useRouter();
const userName = computed(() => me.value?.user.name ?? '');

async function signOut() {
  await authClient.signOut();
  me.value = null;
  await router.push({ name: 'sign-in' });
}
</script>

<template>
  <div class="app-shell">
    <nav class="app-sidebar" aria-label="Main">
      <RouterLink class="app-sidebar-brand" to="/"><img :src="logoMark" alt="" />DM Samurai</RouterLink>
      <RouterLink class="nav-link" :to="{ name: 'home' }">Home</RouterLink>
      <RouterLink v-if="dealershipId" class="nav-link" :to="{ name: 'inventory' }">Inventory</RouterLink>
      <template v-if="isOwner">
        <div class="app-sidebar-heading">Admin</div>
        <RouterLink class="nav-link" :to="{ name: 'admin-users' }">Users</RouterLink>
      </template>
    </nav>
    <div class="d-flex flex-column min-w-0">
      <header class="app-header">
        <div class="fw-semibold text-truncate">{{ route.meta.title }}</div>
        <DsDropdown label="Account menu" placement="bottom-end">
          <template #toggle>
            <DsAvatar :name="userName" size="sm" />
            <span class="d-none md:d-inline">{{ userName }}</span>
          </template>
          <template #header>
            <div class="fg-1">{{ userName }}</div>
            <div class="small text-truncate">{{ me?.user.email }}</div>
          </template>
          <DsDropdownItem :to="{ name: 'profile' }">Personal info</DsDropdownItem>
          <DsDropdownItem :to="{ name: 'password' }">Change password</DsDropdownItem>
          <DsDropdownItem :to="{ name: 'two-factor' }">Two-factor sign-in</DsDropdownItem>
          <DsDropdownItem @click="theme = theme === 'dark' ? 'light' : 'dark'">
            {{ theme === 'dark' ? 'Light theme' : 'Dark theme' }}
          </DsDropdownItem>
          <hr class="menu-divider" />
          <DsDropdownItem @click="signOut">Sign out</DsDropdownItem>
        </DsDropdown>
      </header>
      <main class="app-main flex-grow-1"><slot /></main>
    </div>
  </div>
</template>

<style scoped>
/* section label in the sidebar, styled like the design system's table headers / form labels */
.app-sidebar-heading {
  padding: 1rem 1rem 0.25rem;
  font-size: 0.75rem;
  font-weight: 600;
  letter-spacing: 0.08em;
  text-transform: uppercase;
  opacity: 0.6;
}
@media (max-width: 767.98px) {
  .app-sidebar-heading { display: none; }
}
.app-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 1rem;
  padding: 0.5rem 2rem;
  border-bottom: 1px solid var(--bs-border-color);
  background: var(--bs-bg-body);
}
@media (max-width: 767.98px) {
  .app-header { padding: 0.5rem 1rem; }
}
</style>
