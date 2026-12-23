// SPDX-License-Identifier: AGPL-3.0-or-later
// Inbox: every texting and email conversation at the rooftop, one per person. A person is a lead or customer; a number that texted
// in but isn't on anyone yet is its own conversation (and joins the person as soon as staff save that number on a lead).
// Replies go through comm.send() like every other message: the worker sends them.
import type { FastifyInstance } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { send } from './comm.js';
import { kysely } from './kysely.js';
import { HttpError, inDealership } from './tenant.js';
import { badInput, calendarDate } from './validate.js';

const UUID = z.guid();
const E164 = z.string().regex(/^\+[1-9]\d{7,14}$/);
/** one conversation: a person, or a number nobody has yet */
const Who = z.object({ customerId: UUID.optional(), number: E164.optional() })
  .refine((v) => !!v.customerId !== !!v.number, 'give customerId or number');

const ListQuery = z.object({
  kind: z.enum(['all', 'lead', 'customer', 'unknown']).default('all'),
  activity: z.enum(['received', 'sent', 'any']).default('any'),
  from: calendarDate.optional(),
  to: calendarDate.optional(),
  q: z.string().trim().max(100).optional(),
  page: z.coerce.number().int().min(1).max(10_000).default(1),
  format: z.enum(['json', 'csv']).default('json'),
});
const PAGE_SIZE = 25;
const HIDDEN = `('staff_invite', 'password_reset')`; // staff emails, not conversations

// each message with the person it belongs to: its own customer, else whoever has that number now
// shortcut: computed on every load from comm.message; add a per-person summary table if a rooftop's message count gets large
const MESSAGES = `
  SELECT msg.*, coalesce(msg.sent_at, msg.queued_at) AS at, coalesce(msg.customer_id, cp.customer_id) AS person_id,
         CASE WHEN msg.direction = 'inbound' THEN msg.from_address ELSE msg.to_address END AS other
    FROM comm.message msg
    LEFT JOIN LATERAL (
      SELECT p.customer_id FROM master.customer_contact_point p JOIN master.customer c ON c.id = p.customer_id
       WHERE msg.customer_id IS NULL AND msg.channel = 'sms' AND p.channel <> 'email'
         AND p.value = CASE WHEN msg.direction = 'inbound' THEN msg.from_address ELSE msg.to_address END
       ORDER BY c.created_at DESC LIMIT 1) cp ON true
   WHERE msg.purpose NOT IN ${HIDDEN}`;

interface Row {
  customer_id: string | null; number: string | null; display_name: string | null; phone: string | null; email: string | null;
  is_customer: boolean | null; last_at: Date; last_reply_at: Date | null; unread: number; total: string;
}

async function list(db: pg.PoolClient, f: z.infer<typeof ListQuery>, all: boolean) {
  const digits = (f.q ?? '').replace(/\D/g, '');
  const { rows } = await db.query<Row>(`
    WITH m AS (
      SELECT x.*, ((x.at >= ($1::date)::timestamp AT TIME ZONE d.timezone OR $1 IS NULL)
               AND (x.at < ($2::date + 1)::timestamp AT TIME ZONE d.timezone OR $2 IS NULL)) AS in_range
        FROM (${MESSAGES}) x, platform.dealership d WHERE d.id = platform.current_dealership_id()
    ), t AS (
      SELECT person_id AS customer_id, CASE WHEN person_id IS NULL THEN other END AS number,
             max(at) AS last_at, max(at) FILTER (WHERE direction = 'inbound') AS last_reply_at,
             bool_or(in_range AND direction = 'inbound') AS received, bool_or(in_range AND direction = 'outbound') AS sent,
             bool_or(in_range) AS active
        FROM m WHERE person_id IS NOT NULL OR channel = 'sms'
       GROUP BY 1, 2
      HAVING person_id IS NOT NULL OR bool_or(direction = 'inbound') -- a number we only sent to (a test text) isn't a conversation
    )
    SELECT t.customer_id, t.number, t.last_at, t.last_reply_at, v.display_name, v.phone, v.email, v.is_customer,
           coalesce((SELECT sum(cv.unread_count) FROM comm.conversation cv
                      WHERE (t.customer_id IS NOT NULL AND (cv.customer_id = t.customer_id OR cv.customer_address = v.phone))
                         OR (t.customer_id IS NULL AND cv.customer_address = t.number)), 0)::int AS unread,
           count(*) OVER () AS total
      FROM t LEFT JOIN master.v_customer_list v ON v.id = t.customer_id
     WHERE CASE $3 WHEN 'received' THEN t.received WHEN 'sent' THEN t.sent ELSE t.active END
       AND CASE $4 WHEN 'lead' THEN v.id IS NOT NULL AND NOT v.is_customer WHEN 'customer' THEN v.is_customer
                   WHEN 'unknown' THEN t.customer_id IS NULL ELSE true END
       AND ($5 = '' OR v.display_name ILIKE $5 OR v.email ILIKE $5 OR ($6 <> '' AND coalesce(v.phone, t.number) LIKE $6))
     ORDER BY t.last_at DESC
     LIMIT $7 OFFSET $8`,
  [f.from ?? null, f.to ?? null, f.activity, f.kind,
    f.q ? `%${f.q.replace(/[\\%_]/g, '\\$&')}%` : '', digits.length >= 4 ? `%${digits}%` : '',
    all ? 5000 : PAGE_SIZE, all ? 0 : (f.page - 1) * PAGE_SIZE]);
  return rows;
}

/** a CSV cell; text a spreadsheet would run as a formula is prefixed with ' (phone numbers are E.164, checked on input) */
const cell = (v: unknown, formulaSafe = true) => {
  let s = v instanceof Date ? v.toISOString() : String(v ?? '');
  if (formulaSafe && /^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return `"${s.replace(/"/g, '""')}"`;
};

/** the messages of one conversation, oldest first (the newest 200) */
async function thread(db: pg.PoolClient, who: z.infer<typeof Who>) {
  const { rows } = await db.query(`
    SELECT m.id, m.direction, m.channel, m.subject, m.body, m.media_urls, m.status, m.blocked_reason, m.error_message, m.purpose,
           m.at, m.scheduled_for, m.other, m.sent_by IS NOT NULL AS by_staff, u.first_name || ' ' || u.last_name AS sent_by_name
      FROM (${MESSAGES}) m LEFT JOIN platform.app_user u ON u.id = m.sent_by
     WHERE ${who.customerId ? 'm.person_id = $1' : `m.person_id IS NULL AND m.channel = 'sms' AND m.other = $1`}
     ORDER BY m.at DESC LIMIT 200`, [who.customerId ?? who.number]);
  return rows.reverse();
}

export function registerInboxRoutes(app: FastifyInstance) {
  app.get('/api/inbox', async (req, reply) => {
    const parsed = ListQuery.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    const f = parsed.data;
    const rows = await inDealership(req, (db) => list(db, f, f.format === 'csv'));
    if (f.format === 'csv') {
      const lines = [['Name', 'Type', 'Phone', 'Email', 'Last message', 'Last reply', 'Unread'].map((h) => cell(h)).join(',')];
      for (const r of rows) {
        lines.push([cell(r.display_name ?? r.number, !!r.display_name), cell(r.customer_id ? (r.is_customer ? 'Customer' : 'Lead') : 'Not saved'),
          cell(r.phone ?? r.number, false), cell(r.email), cell(r.last_at), cell(r.last_reply_at), cell(r.unread)].join(','));
      }
      return reply.type('text/csv').header('content-disposition', 'attachment; filename="inbox.csv"').send(`${lines.join('\r\n')}\r\n`);
    }
    return {
      rows: rows.map(({ total: _, ...r }) => r), total: Number(rows[0]?.total ?? 0), page: f.page, pageSize: PAGE_SIZE,
    };
  });

  // the menu badge: everything unread at the rooftop
  app.get('/api/inbox/unread', (req) => inDealership(req, async (db) => {
    const { rows: [r] } = await db.query<{ n: number }>('SELECT coalesce(sum(unread_count), 0)::int AS n FROM comm.conversation WHERE unread_count > 0');
    return { unread: r!.n };
  }));

  app.get('/api/inbox/thread', async (req, reply) => {
    const parsed = Who.safeParse(req.query);
    if (!parsed.success) return badInput(reply, parsed.error);
    return inDealership(req, async (db) => ({ messages: await thread(db, parsed.data) }));
  });

  // opened: nothing unread any more
  app.post('/api/inbox/read', async (req, reply) => {
    const parsed = Who.safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const who = parsed.data;
    return inDealership(req, async (db) => {
      await db.query(who.customerId
        ? `UPDATE comm.conversation SET unread_count = 0 WHERE unread_count > 0 AND (customer_id = $1 OR customer_address IN
             (SELECT value FROM master.customer_contact_point WHERE customer_id = $1 AND channel <> 'email'))`
        : 'UPDATE comm.conversation SET unread_count = 0 WHERE unread_count > 0 AND customer_id IS NULL AND customer_address = $1',
      [who.customerId ?? who.number]);
      return { ok: true };
    });
  });

  // a reply typed by staff: a text to the number they last texted from (else their mobile), or an email to their email
  app.post('/api/inbox/send', async (req, reply) => {
    const parsed = z.object({ who: Who, channel: z.enum(['sms', 'email']), body: z.string().trim().min(1).max(1600) }).safeParse(req.body);
    if (!parsed.success) return badInput(reply, parsed.error);
    const { who, channel, body } = parsed.data;
    return inDealership(req, async (db, staff) => {
      let to: string | undefined, customerId: string | null = who.customerId ?? null;
      if (who.customerId) {
        const { rows: [c] } = await db.query<{ do_not_contact: boolean; to: string | null }>(
          channel === 'sms'
            ? `SELECT c.do_not_contact, coalesce(
                 (SELECT from_address FROM comm.message WHERE customer_id = c.id AND direction = 'inbound' AND channel = 'sms' ORDER BY sent_at DESC LIMIT 1),
                 (SELECT value FROM master.customer_contact_point WHERE customer_id = c.id AND channel = 'mobile' ORDER BY is_primary DESC LIMIT 1)) AS "to"
                 FROM master.customer c WHERE c.id = $1`
            : `SELECT c.do_not_contact, (SELECT value FROM master.customer_contact_point WHERE customer_id = c.id AND channel = 'email'
                 ORDER BY is_primary DESC LIMIT 1) AS "to" FROM master.customer c WHERE c.id = $1`, [who.customerId]);
        if (!c) throw new HttpError(404, 'not_found');
        if (c.do_not_contact) throw new HttpError(409, 'do_not_contact');
        to = c.to ?? undefined;
      } else if (channel === 'sms') {
        to = who.number;
      }
      if (!to) throw new HttpError(409, 'no_address');
      const { rows: [r] } = await db.query<{ name: string }>('SELECT name FROM platform.dealership WHERE id = $1', [staff.dealershipId]);
      const out = await send(kysely(db), staff.dealershipId, {
        channel, to, purpose: 'manual', category: 'transactional', customerId, sentBy: staff.appUserId, body,
        subject: channel === 'email' ? `Message from ${r!.name}` : undefined,
      });
      return { status: out.status, blockedReason: out.blockedReason };
    });
  });
}
