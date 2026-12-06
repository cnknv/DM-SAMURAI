// SPDX-License-Identifier: AGPL-3.0-or-later
export interface Issue { path: string; message: string }

export class ApiError extends Error {
  /** body: the whole error response, for errors that carry more than a code (e.g. `history`) */
  constructor(public status: number, public code: string, public issues: Issue[] = [], public body: Record<string, unknown> = {}) {
    super(code);
  }
}

/** JSON call to our API. Pass dealershipId for rooftop-scoped routes (sent as X-Dealership-Id). */
export async function api<T>(path: string, opts: { body?: unknown; dealershipId?: string } = {}): Promise<T> {
  const headers: Record<string, string> = {};
  const form = opts.body instanceof FormData; // file uploads: the browser sets the multipart header
  if (opts.body !== undefined && !form) headers['content-type'] = 'application/json';
  if (opts.dealershipId) headers['x-dealership-id'] = opts.dealershipId;
  const res = await fetch(path, {
    method: opts.body === undefined ? 'GET' : 'POST',
    headers,
    body: opts.body === undefined ? undefined : form ? (opts.body as FormData) : JSON.stringify(opts.body),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new ApiError(res.status, data.error ?? 'request_failed', data.issues, data);
  return data as T;
}
