// SPDX-License-Identifier: AGPL-3.0-or-later
// comm.send() lives in the shared package so the worker's reminders take the same path; see packages/shared/src/send.ts.
export { send, settingsRow, type SendOutcome, type SendRequest } from '@dmsamurai/shared/send';
import type { DB } from '@dmsamurai/shared/db-types';
import type { Kysely } from 'kysely';

/** The newest 50 messages, for a "Texts and emails" list: the caller adds what they're about. */
export const recentMessages = (k: Kysely<DB>) => k.selectFrom('comm.message')
  .select(['id', 'channel', 'purpose', 'to_address', 'status', 'blocked_reason', 'error_message', 'subject', 'body',
    'queued_at', 'scheduled_for', 'sent_at', 'sent_by'])
  .orderBy('queued_at', 'desc').limit(50);
