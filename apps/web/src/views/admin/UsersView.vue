<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!-- Admin → Users (owners and dealer admins). Roles shown and edited are for the selected rooftop. -->
<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue';
import { api, ApiError } from '../../api';
import DsAlert from '../../components/ds/DsAlert.vue';
import DsBadge from '../../components/ds/DsBadge.vue';
import DsButton from '../../components/ds/DsButton.vue';
import DsCard from '../../components/ds/DsCard.vue';
import DsCheckbox from '../../components/ds/DsCheckbox.vue';
import DsInput from '../../components/ds/DsInput.vue';
import DsTable from '../../components/ds/DsTable.vue';
import AppShell from '../../layouts/AppShell.vue';
import { dealershipId, isOwner, loadMe, me } from '../../session';

interface Role { code: string; name: string; requiresTwoFactor: boolean }
interface User {
  id: string; email: string; firstName: string; lastName: string; isActive: boolean;
  hasLogin: boolean; twoFactorEnabled: boolean; roles: string[]; isYou: boolean; isOwner: boolean;
  [key: string]: unknown;
}
interface Link { link: string; purpose: 'invite' | 'reset'; expiresInHours: number; emailed: boolean }

const MESSAGES: Record<string, string> = {
  email_taken: 'Someone already uses that email.',
  last_owner: 'This rooftop needs at least one active owner. Make someone else an owner first.',
  cannot_deactivate_yourself: "You can't deactivate your own account.",
  user_inactive: 'Reactivate this user first.',
  owners_only: 'Only an owner can make someone an owner or change an owner\'s account.',
  admins_only: 'Only owners and dealer admins can manage users.',
  two_factor_required: 'Turn on two-factor sign-in for your account first (account menu → Two-factor sign-in).',
  invalid_input: 'Check the fields: first name, last name and a valid email are required.',
};
const message = (err: unknown) =>
  (err instanceof ApiError && MESSAGES[err.code]) || 'Something went wrong. Try again.';

const columns = [
  { key: 'name', label: 'Name' },
  { key: 'email', label: 'Email' },
  { key: 'roles', label: 'Roles here' },
  { key: 'status', label: 'Status' },
  { key: 'actions', label: '', align: 'end' as const },
];

const roles = ref<Role[]>([]);
const users = ref<User[]>([]);
const loadError = ref('');
const dealershipName = computed(() => me.value?.dealerships.find((d) => d.id === dealershipId.value)?.name ?? '');
const roleName = (code: string) => roles.value.find((r) => r.code === code)?.name ?? code;
// only owners make owners or change an owner's account (the API checks again)
const grantable = computed(() => roles.value.filter((r) => isOwner.value || r.code !== 'owner'));

async function load() {
  loadError.value = '';
  try {
    ({ roles: roles.value, users: users.value } = await api<{ roles: Role[]; users: User[] }>('/api/admin/users', { dealershipId: dealershipId.value }));
  } catch (err) {
    loadError.value = message(err);
  }
}

// ---- invite / edit form ----
const form = reactive({
  mode: null as null | 'invite' | 'edit',
  user: null as User | null,
  firstName: '', lastName: '', email: '', isActive: true,
  roles: {} as Record<string, boolean>,
  busy: false, error: '',
});
const selectedRoles = computed(() => Object.keys(form.roles).filter((c) => form.roles[c]));
const needsTwoFactor = computed(() => roles.value.some((r) => r.requiresTwoFactor && form.roles[r.code]));

function openInvite() {
  Object.assign(form, { mode: 'invite', user: null, firstName: '', lastName: '', email: '', isActive: true, roles: {}, error: '' });
}
function openEdit(u: User) {
  Object.assign(form, {
    mode: 'edit', user: u, firstName: u.firstName, lastName: u.lastName, email: u.email, isActive: u.isActive,
    roles: Object.fromEntries(u.roles.map((r) => [r, true])), error: '',
  });
}
function closeForm() {
  form.mode = null;
  form.user = null;
}

async function submit() {
  form.error = '';
  form.busy = true;
  try {
    const body = { firstName: form.firstName, lastName: form.lastName, roles: selectedRoles.value };
    if (form.mode === 'invite') {
      const res = await api<Link & { id: string }>('/api/admin/users', { dealershipId: dealershipId.value, body: { ...body, email: form.email } });
      showLink(res, `${form.firstName} ${form.lastName}`);
    } else if (form.user) {
      await api(`/api/admin/users/${form.user.id}`, { dealershipId: dealershipId.value, body: { ...body, isActive: form.isActive } });
      if (form.user.isYou) await loadMe(); // header name, Admin menu
    }
    closeForm();
    await load();
  } catch (err) {
    form.error = message(err);
  } finally {
    form.busy = false;
  }
}

// ---- one-time links ----
const link = ref<(Link & { url: string; who: string }) | null>(null);
const copied = ref(false);
// after form and link exist: this runs immediately and uses both
watch(dealershipId, () => { closeForm(); link.value = null; load(); }, { immediate: true });

function showLink(l: Link, who: string) {
  link.value = { ...l, url: new URL(l.link, location.origin).href, who };
  copied.value = false;
}

async function newLink(u: User) {
  form.error = '';
  form.busy = true;
  try {
    showLink(await api<Link>(`/api/admin/users/${u.id}/link`, { dealershipId: dealershipId.value, body: {} }), `${u.firstName} ${u.lastName}`);
    closeForm();
  } catch (err) {
    form.error = message(err);
  } finally {
    form.busy = false;
  }
}

async function copy() {
  if (!link.value) return;
  await navigator.clipboard.writeText(link.value.url);
  copied.value = true;
}
</script>

<template>
  <AppShell>
    <div class="vstack gap-4">
      <div class="d-flex flex-wrap gap-3 align-items-end justify-content-between">
        <div>
          <h1 class="h2 mb-1">Users</h1>
          <p class="fg-3 mb-0">Roles are for <strong>{{ dealershipName }}</strong>. Names and active status apply to every rooftop.</p>
        </div>
        <DsButton v-if="form.mode !== 'invite'" icon="add" @click="openInvite">Invite user</DsButton>
      </div>

      <DsAlert v-if="loadError">{{ loadError }}</DsAlert>

      <DsCard v-if="link" cut :title="link.purpose === 'invite' ? 'Invite link' : 'Password reset link'">
        <div class="vstack gap-3">
          <p class="mb-0">
            <template v-if="link.emailed">We're emailing this link to <strong>{{ link.who }}</strong>. You can also give it to them yourself.</template>
            <template v-else>Give this link to <strong>{{ link.who }}</strong> (text it, or print it).</template> It works once, for
            {{ link.expiresInHours >= 48 ? `${link.expiresInHours / 24} days` : `${link.expiresInHours} hours` }},
            and it's only shown now.
            <template v-if="link.purpose === 'reset'">Their old password stops working once they set a new one, and they're signed out everywhere.</template>
          </p>
          <DsInput :model-value="link.url" label="Link" readonly />
          <div class="d-flex gap-2">
            <DsButton @click="copy">{{ copied ? 'Copied' : 'Copy link' }}</DsButton>
            <DsButton variant="text" theme="secondary" @click="link = null">Done</DsButton>
          </div>
        </div>
      </DsCard>

      <DsCard v-if="form.mode" :title="form.mode === 'invite' ? 'Invite user' : `Edit ${form.user?.firstName} ${form.user?.lastName}`">
        <form class="vstack gap-4" @submit.prevent="submit">
          <div class="grid gap-4 md:grid-cols-2">
            <DsInput v-model="form.firstName" label="First name" :maxlength="100" required />
            <DsInput v-model="form.lastName" label="Last name" :maxlength="100" required />
          </div>
          <DsInput
            v-model="form.email"
            label="Work email"
            type="email"
            :readonly="form.mode === 'edit'"
            :hint="form.mode === 'invite' ? 'They sign in with this. You get a link to give them, and it is emailed to them if the rooftop has email set up.' : undefined"
            required
          />
          <fieldset class="vstack gap-2">
            <legend class="form-label">Roles at {{ dealershipName }}</legend>
            <DsCheckbox
              v-for="r in grantable"
              :key="r.code"
              v-model="form.roles[r.code]"
              :label="r.name"
              :hint="r.requiresTwoFactor ? 'Needs two-factor sign-in' : undefined"
            />
          </fieldset>
          <DsAlert v-if="needsTwoFactor" theme="info">
            These roles can see SSNs or take loan payments, so this person must set up two-factor sign-in before using them.
          </DsAlert>
          <DsCheckbox
            v-if="form.mode === 'edit'"
            v-model="form.isActive"
            label="Active"
            :hint="form.user?.isYou ? 'You can\'t deactivate yourself.' : 'Inactive users are signed out and can\'t open any rooftop.'"
            :disabled="form.user?.isYou"
          />
          <DsAlert v-if="form.error">{{ form.error }}</DsAlert>
          <div class="d-flex flex-wrap gap-2">
            <DsButton type="submit" :loading="form.busy" :disabled="!form.firstName.trim() || !form.lastName.trim() || !form.email.trim()">
              {{ form.mode === 'invite' ? 'Create invite link' : 'Save' }}
            </DsButton>
            <DsButton
              v-if="form.mode === 'edit' && form.user && form.user.isActive && !form.user.isYou"
              variant="outline"
              theme="secondary"
              :disabled="form.busy"
              @click="newLink(form.user)"
            >{{ form.user.hasLogin ? 'Reset password link' : 'New invite link' }}</DsButton>
            <DsButton variant="text" theme="secondary" @click="closeForm">Cancel</DsButton>
          </div>
        </form>
      </DsCard>

      <DsTable :columns="columns" :rows="users" row-key="id" empty="No users yet.">
        <template #cell-name="{ row }">
          {{ row.firstName }} {{ row.lastName }}
          <DsBadge v-if="row.isYou" variant="outline" class="ms-1">You</DsBadge>
        </template>
        <template #cell-roles="{ row }">
          <span v-if="row.roles.length">{{ row.roles.map(roleName).join(', ') }}</span>
          <span v-else class="fg-3">None here</span>
        </template>
        <template #cell-status="{ row }">
          <DsBadge v-if="!row.isActive">Inactive</DsBadge>
          <DsBadge v-else-if="!row.hasLogin" theme="info">Invite pending</DsBadge>
          <DsBadge v-else theme="success">Active</DsBadge>
          <DsBadge
            v-if="row.isActive && row.hasLogin && !row.twoFactorEnabled && row.roles.some((c) => roles.find((r) => r.code === c)?.requiresTwoFactor)"
            theme="warning"
            class="ms-1"
          >No two-factor</DsBadge>
        </template>
        <template #cell-actions="{ row }">
          <DsButton v-if="isOwner || !row.isOwner" variant="text" theme="secondary" size="sm" @click="openEdit(row)">Edit</DsButton>
        </template>
      </DsTable>
    </div>
  </AppShell>
</template>
