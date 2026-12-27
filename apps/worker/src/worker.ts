// SPDX-License-Identifier: AGPL-3.0-or-later
// The worker: sends the messages comm.send() queued (Twilio, SendGrid or SMTP), and runs the BHPH loan run
// (late fees, days past due: bhph.assess_loans, then the day's payment reminders and past-due notices) every hour; the run is safe to repeat, so a restart never double-charges.
// It connects as the app role and works one dealership at a time (SET LOCAL app.dealership_id), so
// row-level security applies to it like to any request. Provider calls happen outside transactions.
import { createLocalCipher } from '@dmsamurai/shared/crypto';
import { kysely } from '@dmsamurai/shared/kysely';
import { queueLoanNotices, queueMaintenanceReminders, queueVisitReminders } from '@dmsamurai/shared/notify';
import { sendSendgridEmail, sendTwilioSms, serverDefault, type SendResult } from '@dmsamurai/shared/providers';
import { replyAddress } from '@dmsamurai/shared/webhooks';
import nodemailer from 'nodemailer';
import pg from 'pg';

// calendar dates stay 'YYYY-MM-DD' strings (CLAUDE.md rule 2), as in the API
pg.types.setTypeParser(pg.types.builtins.DATE, (v) => v);

const cipher = createLocalCipher(); // refuse to start without a valid DS_MASTER_KEY

const databaseUrl = process.env.DATABASE_URL;
if (!databaseUrl) throw new Error('DATABASE_URL is not set');
const pool = new pg.Pool({ connectionString: databaseUrl });
await pool.query('SELECT 1'); // crash (and get restarted) if the database is unreachable

const BATCH = 20;          // messages per dealership per round
const MAX_ATTEMPTS = 5;    // then the message is failed
const POLL_MS = 5_000;
// password links in invite and reset emails are kept only until the email is sent (the DB keeps their hash)
const LINK_PURPOSES = ['staff_invite', 'password_reset'];
const REDACT = `regexp_replace(body, '#[A-Za-z0-9_-]{20,}', '#(link removed after sending)', 'g')`;

interface Message {
  id: string; channel: 'sms' | 'email'; provider: 'twilio' | 'sendgrid' | 'smtp'; purpose: string; attempts: number;
  from_address: string; to_address: string; subject: string | null; body: string;
  customer_id: string | null; display_name: string | null; reply_to: string | null; messaging_service_sid: string | null;
}
type Creds = Map<string, { config: Record<string, unknown>; secret: string } | null>;

async function inDealership<T>(dealershipId: string, fn: (db: pg.PoolClient) => Promise<T>): Promise<T> {
  const db = await pool.connect();
  try {
    await db.query('BEGIN');
    await db.query("SELECT set_config('app.dealership_id', $1, true)", [dealershipId]);
    const out = await fn(db);
    await db.query('COMMIT');
    return out;
  } catch (err) {
    await db.query('ROLLBACK').catch(() => {});
    throw err;
  } finally {
    db.release();
  }
}

/** Claims the dealership's due messages (status → sending) and reads what sending them needs. */
function claim(dealershipId: string) {
  return inDealership(dealershipId, async (db) => {
    // a crash mid-send leaves a message "sending": fail it rather than risk sending it twice
    await db.query(`UPDATE comm.message SET status = 'failed', error_message = 'The worker stopped while sending this. Not retried, so it is not sent twice.'
                     WHERE status = 'sending' AND scheduled_for < now() - interval '10 minutes'`);
    // a STOP or bounce since it was queued wins
    await db.query(`UPDATE comm.message m SET status = 'blocked', blocked_reason = 'suppressed'
                     WHERE status IN ('queued', 'scheduled') AND EXISTS (SELECT 1 FROM comm.suppression s
                       WHERE s.channel = m.channel AND s.address = m.to_address AND s.lifted_at IS NULL AND s.scope IN ('all', m.category))`);
    const { rows } = await db.query<Message>(
      `WITH due AS (SELECT id FROM comm.message WHERE direction = 'outbound' AND status IN ('queued', 'scheduled')
                      AND coalesce(scheduled_for, queued_at) <= now()
                    ORDER BY coalesce(scheduled_for, queued_at) LIMIT ${BATCH} FOR UPDATE SKIP LOCKED),
            claimed AS (UPDATE comm.message m SET status = 'sending', attempts = attempts + 1, scheduled_for = now()
                          FROM due WHERE m.id = due.id RETURNING m.*)
       SELECT c.id, c.customer_id, c.channel, c.provider, c.purpose, c.attempts, c.from_address, c.to_address, c.subject, c.body,
              si.display_name, si.reply_to, si.twilio_messaging_service_sid AS messaging_service_sid
         FROM claimed c LEFT JOIN comm.sender_identity si ON si.id = c.sender_identity_id`);
    const creds: Creds = new Map();
    for (const p of new Set(rows.map((r) => r.provider))) {
      const own = await db.query<{ config: Record<string, unknown>; secret_encrypted: Buffer; status: string }>(
        'SELECT config, secret_encrypted, status FROM platform.integration_credential WHERE provider = $1', [p]);
      const row = own.rows[0];
      creds.set(p, row
        ? (row.status === 'disabled' ? null : { config: row.config, secret: (JSON.parse(cipher.decrypt(row.secret_encrypted)) as { secret: string }).secret })
        : serverDefault(p));
    }
    return { rows, creds };
  });
}

async function deliver(m: Message, creds: Creds): Promise<SendResult> {
  const c = creds.get(m.provider);
  // a customer's reply comes back into the inbox when a reply domain is set up; else to the sender's own reply-to
  const replyTo = (m.customer_id ? replyAddress(m.id, process.env.INBOUND_EMAIL_DOMAIN || undefined) : null) ?? m.reply_to;
  if (!c) return { ok: false, error: `${m.provider} isn't set up for this rooftop any more.`, retry: false };
  if (m.provider === 'twilio') {
    return sendTwilioSms(String(c.config.accountSid), c.secret, {
      to: m.to_address, from: m.from_address, body: m.body,
      messagingServiceSid: m.messaging_service_sid ?? (c.config.messagingServiceSid as string | null) ?? null,
      statusCallback: process.env.PUBLIC_URL ? `${process.env.PUBLIC_URL.replace(/\/$/, '')}/webhooks/twilio/status` : undefined,
    });
  }
  if (m.provider === 'sendgrid') {
    return sendSendgridEmail(c.secret, {
      to: m.to_address, from: { email: m.from_address, name: m.display_name }, replyTo,
      subject: m.subject ?? '', text: m.body, messageId: m.id,
    });
  }
  const s = c.config as { host: string; port: number; security: string; user: string };
  const transport = nodemailer.createTransport({
    host: s.host, port: s.port, secure: s.security === 'tls', requireTLS: s.security === 'starttls', ignoreTLS: s.security === 'none',
    auth: s.user ? { user: s.user, pass: c.secret } : undefined, connectionTimeout: 15_000, greetingTimeout: 15_000, socketTimeout: 30_000,
  });
  try {
    const info = await transport.sendMail({
      from: m.display_name ? { name: m.display_name, address: m.from_address } : m.from_address,
      to: m.to_address, replyTo: replyTo ?? undefined, subject: m.subject ?? '', text: m.body,
    });
    return { ok: true, providerMessageId: info.messageId, retry: false };
  } catch (err) {
    const e = err as { responseCode?: number; code?: string; message: string };
    // 5xx from the mail server is a final "no"; anything else (4xx, connection trouble) may pass later
    return { ok: false, error: e.message, errorCode: String(e.responseCode ?? e.code ?? ''), retry: !(e.responseCode && e.responseCode >= 500) };
  } finally {
    transport.close();
  }
}

function record(dealershipId: string, results: { m: Message; r: SendResult }[]) {
  return inDealership(dealershipId, async (db) => {
    for (const { m, r } of results) {
      const redact = LINK_PURPOSES.includes(m.purpose);
      if (r.ok) {
        await db.query(`UPDATE comm.message SET status = 'sent', sent_at = now(), provider_message_id = $2, segments = $3,
                          error_code = NULL, error_message = NULL${redact ? `, body = ${REDACT}` : ''} WHERE id = $1`,
          [m.id, r.providerMessageId ?? null, r.segments ?? null]);
      } else if (r.retry && m.attempts < MAX_ATTEMPTS) {
        // back off: 1, 4, 9, 16 minutes
        await db.query(`UPDATE comm.message SET status = 'queued', scheduled_for = now() + make_interval(mins => $2), error_code = $3, error_message = $4
                         WHERE id = $1`, [m.id, m.attempts * m.attempts, r.errorCode ?? null, r.error ?? null]);
      } else {
        await db.query(`UPDATE comm.message SET status = 'failed', error_code = $2, error_message = $3${redact ? `, body = ${REDACT}` : ''} WHERE id = $1`,
          [m.id, r.errorCode ?? null, r.error ?? null]);
      }
    }
  });
}

async function sendDue() {
  const { rows } = await pool.query<{ id: string }>('SELECT comm.dealerships_with_due_messages() AS id');
  for (const { id } of rows) {
    try {
      const { rows: messages, creds } = await claim(id);
      const results = [];
      // each result is saved as soon as it's known: the provider's first delivery update can follow within a second,
      // and it finds the message by the id saved here
      for (const m of messages) {
        const r = await deliver(m, creds);
        results.push({ m, r });
        await record(id, [{ m, r }]);
      }
      const sent = results.filter((x) => x.r.ok).length;
      if (results.length) console.log(`messages: dealership ${id}: ${sent} sent, ${results.length - sent} not sent`);
    } catch (err) {
      // never log message bodies or addresses; one dealership's trouble doesn't stop the others
      console.error(`messages: dealership ${id}: ${(err as Error).message}`);
    }
  }
}

const LOAN_RUN_MS = 60 * 60 * 1000;

async function assessLoans() {
  const { rows } = await pool.query<{ id: string }>('SELECT bhph.dealerships_with_active_loans() AS id');
  for (const { id } of rows) {
    try {
      const { fees, notices } = await inDealership(id, async (db) => {
        // a promise to pay with nothing paid by its day is broken (payments mark them kept as they come in)
        await db.query(`UPDATE bhph.promise_to_pay SET status = 'broken' WHERE status = 'open'
          AND promised_date < (SELECT (now() AT TIME ZONE timezone)::date FROM platform.dealership WHERE id = platform.current_dealership_id())`);
        const fees = (await db.query<{ n: number }>('SELECT bhph.assess_loans() AS n')).rows[0]!.n;
        // reminders and past-due notices go through comm.send() like everything else; this loop sends them seconds later
        return { fees, notices: await queueLoanNotices(kysely(db), id) };
      });
      if (fees) console.log(`loans: dealership ${id}: ${fees} late fee(s) charged`);
      if (notices.queued) console.log(`loans: dealership ${id}: ${notices.queued} notice(s) queued`);
      for (const e of notices.errors) console.error(`loans: dealership ${id}: notice not sent: ${e}`);
    } catch (err) {
      console.error(`loans: dealership ${id}: ${(err as Error).message}`);
    }
  }
}

// showroom visit reminders, N hours before the visit (Integrations), with the hourly loan run
async function remindVisits() {
  const { rows } = await pool.query<{ id: string }>('SELECT sales.dealerships_with_upcoming_visits() AS id');
  for (const { id } of rows) {
    try {
      const r = await inDealership(id, (db) => queueVisitReminders(kysely(db), id));
      if (r.queued) console.log(`visits: dealership ${id}: ${r.queued} reminder(s) queued`);
      for (const e of r.errors) console.error(`visits: dealership ${id}: reminder not sent: ${e}`);
    } catch (err) {
      console.error(`visits: dealership ${id}: ${(err as Error).message}`);
    }
  }
}

// maintenance reminders whose day has come (the API books them when a customer RO is invoiced)
async function remindMaintenance() {
  const { rows } = await pool.query<{ id: string }>('SELECT service.dealerships_with_due_reminders() AS id');
  for (const { id } of rows) {
    try {
      const r = await inDealership(id, (db) => queueMaintenanceReminders(kysely(db), id));
      if (r.queued) console.log(`maintenance: dealership ${id}: ${r.queued} reminder(s) queued`);
      for (const e of r.errors) console.error(`maintenance: dealership ${id}: reminder not sent: ${e}`);
    } catch (err) {
      console.error(`maintenance: dealership ${id}: ${(err as Error).message}`);
    }
  }
}

// shortcut: polls the message table every 5 s instead of pg-boss jobs; move to pg-boss (or LISTEN/NOTIFY)
// when the worker has jobs that need scheduling, retries and dashboards of their own.
let stopping = false;
let running: Promise<void> = Promise.resolve();
const timer = setInterval(() => {
  running = running.then(() => (stopping ? undefined : sendDue())).catch((err) => console.error('messages:', (err as Error).message));
}, POLL_MS);
// the loan run shares the queue with sending, so the two never overlap
const queueLoanRun = () => {
  running = running.then(() => (stopping ? undefined : assessLoans())).catch((err) => console.error('loans:', (err as Error).message))
    .then(() => (stopping ? undefined : remindVisits())).catch((err) => console.error('visits:', (err as Error).message))
    .then(() => (stopping ? undefined : remindMaintenance())).catch((err) => console.error('maintenance:', (err as Error).message));
};
queueLoanRun();
const loanTimer = setInterval(queueLoanRun, LOAN_RUN_MS);
console.log('dmsamurai worker: ready, sending queued messages and running loans hourly');

for (const signal of ['SIGTERM', 'SIGINT'] as const) {
  process.once(signal, async () => {
    stopping = true;
    clearInterval(timer);
    clearInterval(loanTimer);
    await running;
    await pool.end();
  });
}
