// SPDX-License-Identifier: AGPL-3.0-or-later
import { computed, ref, watch } from 'vue';
import { api, ApiError } from './api';

export interface Me {
  user: { name: string; email: string; twoFactorEnabled: boolean };
  dealerships: { id: string; name: string; roles: string[]; requiresTwoFactor: boolean }[];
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
export const myRoles = computed(() => me.value?.dealerships.find((d) => d.id === dealershipId.value)?.roles ?? []);

/** Owner at the selected rooftop: sees the Admin section. The API checks again on every call. */
export const isOwner = computed(
  () => !!me.value?.dealerships.find((d) => d.id === dealershipId.value)?.roles.includes('owner'),
);
