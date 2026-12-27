<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Signed-in screens: the design system's app-shell (inventory.html) plus a top header with the user menu. -->
<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { authClient } from '../auth-client';
import DsAvatar from '../components/ds/DsAvatar.vue';
import DsBadge from '../components/ds/DsBadge.vue';
import DsDropdown from '../components/ds/DsDropdown.vue';
import DsDropdownItem from '../components/ds/DsDropdownItem.vue';
import DsIcon from '../components/ds/DsIcon.vue';
import DsSelect from '../components/ds/DsSelect.vue';
import { refreshUnread, unread } from '../inbox-unread';
import { logoMark } from '../logos';
import { dealershipId, deptOff, hasService, isAdmin, isOwner, me, myRoles, sellsCars } from '../session';
import { theme } from '../theme';

const route = useRoute();
const router = useRouter();
const userName = computed(() => me.value?.user.name ?? '');
const seesLoans = computed(() => myRoles.value.some((r) => ['owner', 'manager', 'office', 'f_and_i', 'collections'].includes(r)));
const seesTitles = computed(() => myRoles.value.some((r) => ['owner', 'manager', 'admin', 'office', 'sales', 'f_and_i'].includes(r)));
const seesReports = computed(() => myRoles.value.some((r) => ['owner', 'manager', 'admin', 'office'].includes(r)));
const seesService = computed(() => myRoles.value.some((r) => ['owner', 'manager', 'admin', 'office', 'service_advisor', 'technician'].includes(r)));
const rooftops = computed(() => me.value?.dealerships ?? []);
const rooftopOptions = computed(() => Object.fromEntries(rooftops.value.map((d) => [d.id, d.name])));

// pages showing one record of the old rooftop go to the matching list; every other page stays put
// (its screen reloads for the new rooftop)
const LIST_FOR: Record<string, string> = { 'inventory-unit': 'inventory', deal: 'deals', loan: 'loans', 'deal-add': 'deals', customer: 'customers', lead: 'leads', 'lead-add': 'leads', 'service-ro': 'service', 'service-add': 'service' };
async function switchRooftop(id: string) {
  if (!id || id === dealershipId.value) return;
  dealershipId.value = id;
  const list = LIST_FOR[String(route.name)];
  if (list) await router.push({ name: list });
  else if ((route.meta.ownersOnly && !isOwner.value) || (route.meta.adminsOnly && !isAdmin.value) || deptOff(route.meta.dept)) await router.push({ name: 'home' });
}

// the Inbox badge: checked on every page, again every 30 s while the tab is visible, and when the rooftop changes
let unreadTimer: ReturnType<typeof setInterval> | undefined;
onMounted(() => {
  void refreshUnread();
  unreadTimer = setInterval(() => { if (document.visibilityState === 'visible') void refreshUnread(); }, 30_000);
});
onBeforeUnmount(() => clearInterval(unreadTimer));
watch(dealershipId, () => void refreshUnread());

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
      <RouterLink class="nav-link" :to="{ name: 'home' }"><DsIcon name="home" />Home</RouterLink>
      <template v-if="dealershipId">
        <div class="app-sidebar-heading">CRM</div>
        <RouterLink class="nav-link" :to="{ name: 'customers' }"><DsIcon name="customers" />Customers</RouterLink>
        <RouterLink v-if="sellsCars" class="nav-link" :to="{ name: 'leads' }"><DsIcon name="leads" />Leads</RouterLink>
        <RouterLink class="nav-link" :to="{ name: 'appointments' }"><DsIcon name="appointments" />Appointments</RouterLink>
        <RouterLink class="nav-link" :to="{ name: 'inbox' }">
          <DsIcon name="sms" />Inbox
          <DsBadge v-if="unread" theme="primary" variant="solid" class="ms-auto">{{ unread > 99 ? '99+' : unread }}<span class="visually-hidden"> unread</span></DsBadge>
        </RouterLink>
        <template v-if="sellsCars">
          <div class="app-sidebar-heading">Sales</div>
          <RouterLink class="nav-link" :to="{ name: 'inventory' }"><DsIcon name="car" />Inventory</RouterLink>
          <RouterLink class="nav-link" :to="{ name: 'deals' }"><DsIcon name="deals" />Deals</RouterLink>
          <RouterLink v-if="seesTitles" class="nav-link" :to="{ name: 'titles' }"><DsIcon name="titles" />Titles & tags</RouterLink>
          <RouterLink v-if="seesLoans" class="nav-link" :to="{ name: 'loans' }"><DsIcon name="loans" />Loans</RouterLink>
        </template>
        <template v-if="seesService && hasService">
          <div class="app-sidebar-heading">Service</div>
          <RouterLink class="nav-link" :to="{ name: 'service' }"><DsIcon name="service" />Repair orders</RouterLink>
          <RouterLink class="nav-link" :to="{ name: 'service-parts' }"><DsIcon name="parts" />Parts</RouterLink>
          <RouterLink class="nav-link" :to="{ name: 'service-suppliers' }"><DsIcon name="suppliers" />Suppliers</RouterLink>
        </template>
        <template v-if="seesReports">
          <div class="app-sidebar-heading">Office</div>
          <RouterLink class="nav-link" :to="{ name: 'reports' }"><DsIcon name="reports" />Reports</RouterLink>
          <RouterLink class="nav-link" :to="{ name: 'accounting' }"><DsIcon name="accounting" />Accounting</RouterLink>
        </template>
      </template>
      <template v-if="isAdmin">
        <template v-if="dealershipId">
          <!-- settings of the rooftop picked in the header -->
          <div class="app-sidebar-heading">Settings</div>
          <RouterLink class="nav-link" :to="{ name: 'rooftop' }" exact-active-class="active" active-class=""><DsIcon name="rooftop" />Rooftop</RouterLink>
          <RouterLink v-if="sellsCars" class="nav-link" :to="{ name: 'rooftop-paperwork' }"><DsIcon name="paperwork" />Paperwork</RouterLink>
          <RouterLink v-if="isOwner" class="nav-link" :to="{ name: 'rooftop-integrations' }"><DsIcon name="plug" />Integrations</RouterLink>
        </template>
        <div class="app-sidebar-heading">Admin</div>
        <RouterLink class="nav-link" :to="{ name: 'admin-users' }"><DsIcon name="users" />Users</RouterLink>
        <RouterLink v-if="isOwner" class="nav-link" :to="{ name: 'admin-rooftops' }"><DsIcon name="rooftops" />Rooftops</RouterLink>
      </template>
    </nav>
    <div class="d-flex flex-column min-w-0">
      <header class="app-header">
        <div v-if="rooftops.length" class="d-flex align-items-center gap-2">
          <span class="fw-semibold" aria-hidden="true">Rooftop:</span>
          <DsSelect class="rooftop-select" :model-value="dealershipId" label="Rooftop" hide-label
            :options="rooftopOptions" placeholder="Choose a rooftop" @update:model-value="switchRooftop" />
        </div>
        <div class="d-flex align-items-center gap-3 ms-auto">
        <DsDropdown label="Account menu" placement="bottom-end">
          <template #toggle>
            <DsAvatar :name="userName" size="sm" />
            <span class="d-none md:d-inline">{{ userName }}</span>
          </template>
          <template #header>
            <div class="fg-1">{{ userName }}</div>
            <div class="small text-truncate">{{ me?.user.email }}</div>
          </template>
          <template v-if="!me?.user.demo">
            <DsDropdownItem :to="{ name: 'profile' }" icon="person">Personal info</DsDropdownItem>
            <DsDropdownItem :to="{ name: 'password' }" icon="password">Change password</DsDropdownItem>
            <DsDropdownItem :to="{ name: 'two-factor' }" icon="two-factor">Two-factor sign-in</DsDropdownItem>
          </template>
          <DsDropdownItem :icon="theme === 'dark' ? 'light' : 'dark'" @click="theme = theme === 'dark' ? 'light' : 'dark'">
            {{ theme === 'dark' ? 'Light theme' : 'Dark theme' }}
          </DsDropdownItem>
          <hr class="menu-divider" />
          <DsDropdownItem icon="sign-out" @click="signOut">Sign out</DsDropdownItem>
        </DsDropdown>
        </div>
      </header>
      <main class="app-main flex-grow-1"><slot /></main>
    </div>
  </div>
</template>

<style scoped>
.rooftop-select { min-width: 12rem; max-width: 20rem; }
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
