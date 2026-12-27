// SPDX-License-Identifier: AGPL-3.0-or-later
// The customer's links: a service appointment (/appointment/<id>.<signature>), a showroom visit (/visit/<lead id>.<signature>)
// and a repair estimate to approve (/estimate/<RO id>.<signature>).
// The signature is an HMAC of the kind and id with DS_MASTER_KEY, so the API and the worker can both build it and
// nothing is stored; one kind's token never opens the other.
// shortcut: rotating DS_MASTER_KEY breaks links already sent; store a per-appointment token if that matters.
import { createHmac, timingSafeEqual } from 'node:crypto';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

type Kind = 'service-appointment' | 'showroom-visit' | 'ro-estimate';

function sign(kind: Kind, id: string, env: NodeJS.ProcessEnv) {
  const key = env.DS_MASTER_KEY;
  if (!key) throw new Error('DS_MASTER_KEY is not set');
  return createHmac('sha256', Buffer.from(key, 'base64')).update(`${kind}:${id}`).digest('base64url').slice(0, 22);
}

const token = (kind: Kind, id: string, env: NodeJS.ProcessEnv) => `${id}.${sign(kind, id, env)}`;

/** the id, or null when the token is malformed or its signature is wrong */
function fromToken(kind: Kind, token: string, env: NodeJS.ProcessEnv): string | null {
  const [id, sig] = token.split('.');
  if (!id || !sig || !UUID.test(id)) return null;
  const want = Buffer.from(sign(kind, id, env));
  const got = Buffer.from(sig);
  return got.length === want.length && timingSafeEqual(got, want) ? id : null;
}

export const appointmentToken = (id: string, env: NodeJS.ProcessEnv = process.env) => token('service-appointment', id, env);
export const appointmentFromToken = (t: string, env: NodeJS.ProcessEnv = process.env) => fromToken('service-appointment', t, env);
export const visitToken = (leadId: string, env: NodeJS.ProcessEnv = process.env) => token('showroom-visit', leadId, env);
export const visitFromToken = (t: string, env: NodeJS.ProcessEnv = process.env) => fromToken('showroom-visit', t, env);
export const estimateToken = (roId: string, env: NodeJS.ProcessEnv = process.env) => token('ro-estimate', roId, env);
export const estimateFromToken = (t: string, env: NodeJS.ProcessEnv = process.env) => fromToken('ro-estimate', t, env);

const base = (env: NodeJS.ProcessEnv) => (env.PUBLIC_URL ?? '').replace(/\/$/, '');
export const appointmentUrl = (id: string, env: NodeJS.ProcessEnv = process.env) => `${base(env)}/appointment/${appointmentToken(id, env)}`;
export const bookingUrl = (dealershipId: string, env: NodeJS.ProcessEnv = process.env) => `${base(env)}/book/${dealershipId}`;
export const visitUrl = (leadId: string, env: NodeJS.ProcessEnv = process.env) => `${base(env)}/visit/${visitToken(leadId, env)}`;
export const estimateUrl = (roId: string, env: NodeJS.ProcessEnv = process.env) => `${base(env)}/estimate/${estimateToken(roId, env)}`;
