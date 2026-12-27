// SPDX-License-Identifier: AGPL-3.0-or-later
import { computed, ref, watch } from 'vue';
import { api, ApiError } from './api';

export interface Me {
  user: { name: string; email: string; twoFactorEnabled: boolean; demo: boolean };
  dealerships: { id: string; name: string; roles: string[]; requiresTwoFactor: boolean; sellsCars: boolean; hasService: boolean }[];
}

export const me = ref<Me | null>(null);

/** Signed-in user and their rooftops, or null when signed out. */
export async function loadMe(): Promise<Me | null> {
  try {
    me.value = await api<Me>('/api/me');
    // keep the remembered rooftop only if this user still has it
    const ids = me.value.dealerships.map((d) => d.id);
    if (!ids.includes(dealershipId.value)) dealershipId.value = ids[0] ?? '';
  } catch (err) {
    if (!(err instanceof ApiError && err.status === 401)) throw err;
    me.value = null;
  }
  return me.value;
}

// Which rooftop the desk is working in. Only an id: no secrets in localStorage.
const KEY = 'dms.dealershipId';
export const dealershipId = ref(localStorage.getItem(KEY) ?? '');
watch(dealershipId, (id) => localStorage.setItem(KEY, id));

/** The signed-in user's roles at the selected rooftop. The API checks again on every call. */
export const myRoles = computed(() => {
  const roles = me.value?.dealerships.find((d) => d.id === dealershipId.value)?.roles ?? [];
  return roles.includes('admin') ? [...roles, 'manager'] : roles; // a dealer admin can do what a manager can, as in the API
});

/** Owner at the selected rooftop: sees the Admin section. The API checks again on every call. */
export const isOwner = computed(
  () => !!me.value?.dealerships.find((d) => d.id === dealershipId.value)?.roles.includes('owner'),
);

/** What the selected rooftop does: sells cars (inventory, deals, loans, leads), runs a repair shop, or both. */
const current = computed(() => me.value?.dealerships.find((d) => d.id === dealershipId.value));
export const sellsCars = computed(() => current.value?.sellsCars ?? true);
export const hasService = computed(() => current.value?.hasService ?? true);
/** a page of a department the rooftop has turned off */
export const deptOff = (dept: 'sales' | 'service' | undefined) => (dept === 'sales' && !sellsCars.value) || (dept === 'service' && !hasService.value);

/** Owner or dealer admin: Rooftop, Paperwork and Users. Integrations and Rooftops stay owner-only. */
export const isAdmin = computed(() => isOwner.value || myRoles.value.includes('admin'));
