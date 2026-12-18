// SPDX-License-Identifier: AGPL-3.0-or-later
// comm.send() lives in the shared package so the worker's reminders take the same path; see packages/shared/src/send.ts.
export { send, settingsRow, type SendOutcome, type SendRequest } from '@dmsamurai/shared/send';
