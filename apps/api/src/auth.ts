// SPDX-License-Identifier: AGPL-3.0-or-later
// Better Auth: who you are (password, two-factor, sessions). What you may do lives in
// platform.user_role — see tenant.ts. Secret and public URL: BETTER_AUTH_SECRET, BETTER_AUTH_URL.
import { betterAuth, type BetterAuthOptions } from 'better-auth';
import { twoFactor } from 'better-auth/plugins';
import { PostgresDialect } from 'kysely';
import { pool } from './db.js';

// people with access to SSNs and loans: longer than Better Auth's default of 8
export const MIN_PASSWORD_LENGTH = 12;

export const authOptions = {
  appName: 'DM Samurai',
  database: { dialect: new PostgresDialect({ pool }), type: 'postgres', schemaName: 'auth' },
  // accounts are created by the /setup wizard and staff invites, never by public sign-up
  emailAndPassword: { enabled: true, disableSignUp: true, minPasswordLength: MIN_PASSWORD_LENGTH },
  plugins: [twoFactor()],
  rateLimit: {
    enabled: true,
    storage: 'database',
    customRules: {
      '/sign-in/email': { window: 60, max: 5 },
      '/two-factor/*': { window: 60, max: 5 },
      '/change-password': { window: 60, max: 5 },
    },
  },
} satisfies BetterAuthOptions;

export const auth = betterAuth(authOptions);
