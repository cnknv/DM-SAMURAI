// SPDX-License-Identifier: AGPL-3.0-or-later
// Same origin as the API, so the session lives in an httpOnly cookie: nothing in localStorage.
import { twoFactorClient } from 'better-auth/client/plugins';
import { createAuthClient } from 'better-auth/vue';

export const authClient = createAuthClient({ plugins: [twoFactorClient()] });

/** Better Auth error → a sentence for the screen. */
export function authErrorMessage(error: { status?: number; message?: string } | null): string {
  if (!error) return '';
  if (error.status === 429) return 'Too many attempts. Wait a minute and try again.';
  return error.message || 'Something went wrong. Try again.';
}
