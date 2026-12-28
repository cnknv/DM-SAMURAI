// SPDX-License-Identifier: AGPL-3.0-or-later
import type { Tone } from '../inventory/inventory';

export const INBOUND_STATUS = {
  pending: 'Not here yet', awaiting_from_seller: 'Waiting on seller', awaiting_lien_release: 'Waiting on lien release',
  in_hand: 'In hand', problem: 'Problem',
} as const;
export const OUTBOUND_STATUS = {
  pending: 'Not sent yet', sent_to_dmv: 'Sent to DMV', issued: 'Issued', delivered: 'Given to buyer', problem: 'Problem',
} as const;
export const TITLE_TONE: Record<string, Tone> = {
  pending: 'neutral', awaiting_from_seller: 'warning', awaiting_lien_release: 'warning', sent_to_dmv: 'info',
  in_hand: 'success', issued: 'success', delivered: 'success', problem: 'danger',
};

/** a temp tag's days left as words and a tone: red when expired, amber in its last week */
export function tagLeft(daysLeft: number): { text: string; tone: Tone } {
  if (daysLeft < 0) return { text: `expired ${-daysLeft} day${daysLeft === -1 ? '' : 's'} ago`, tone: 'danger' };
  if (daysLeft === 0) return { text: 'expires today', tone: 'danger' };
  return { text: `${daysLeft} day${daysLeft === 1 ? '' : 's'} left`, tone: daysLeft <= 7 ? 'warning' : 'neutral' };
}
