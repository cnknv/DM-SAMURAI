// SPDX-License-Identifier: AGPL-3.0-or-later
// Unread texts and emails at the picked rooftop, for the "Inbox" menu badge. The menu checks every 30 s; the inbox asks for a
// fresh count as soon as a conversation is read.
import { ref } from 'vue';
import { api } from './api';
import { dealershipId } from './session';

export const unread = ref(0);

export async function refreshUnread() {
  const id = dealershipId.value;
  if (!id) { unread.value = 0; return; }
  try {
    const res = await api<{ unread: number }>('/api/inbox/unread', { dealershipId: id });
    if (id === dealershipId.value) unread.value = res.unread;
  } catch {
    // keep the last count: a missed check isn't worth an error on every page
  }
}
