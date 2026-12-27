#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of loan notifications: a receipt with each payment, the hourly run's payment reminder and past-due notice
# (once a day each), "send now" from the loan page, text consent, and the settings. Email goes to a fake SMTP server
# inside the worker container; texting is left unset, so every text is recorded as "not sent: not set up". Never
# contacts Twilio, SendGrid or a real mail server.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000e4001; D=00000000-0000-0000-0000-0000000e40d1; OWN=00000000-0000-0000-0000-0000000e400a
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW=$(tok); T1=$(tok); CJ=$(mktemp)
SINK_LOG=/tmp/e2e-notify-sink.txt
SINK=$(cat <<'JS'
const fs = require('fs');
require('net').createServer((s) => {
  let data = false, buf = '';
  s.write('220 sink\r\n');
  s.on('data', (d) => {
    buf += d;
    if (data) {
      const end = buf.indexOf('\r\n.\r\n');
      if (end < 0) return;
      fs.appendFileSync(process.argv[1], buf.slice(0, end) + '\n=====\n');
      buf = buf.slice(end + 5); data = false; s.write('250 OK queued\r\n');
    }
    let i;
    while (!data && (i = buf.indexOf('\r\n')) >= 0) {
      const line = buf.slice(0, i); buf = buf.slice(i + 2);
      const cmd = line.slice(0, 4).toUpperCase();
      if (cmd === 'EHLO') s.write('250-sink\r\n250 8BITMIME\r\n');
      else if (cmd === 'DATA') { data = true; s.write('354 go\r\n'); }
      else if (cmd === 'QUIT') { s.end('221 bye\r\n'); }
      else s.write('250 OK\r\n');
    }
  });
}).listen(2526, '127.0.0.1');
JS
)
sink_stop() { docker compose exec -T worker sh -c "for p in /proc/[0-9]*; do tr '\\0' ' ' < \$p/cmdline 2>/dev/null | grep -q '$SINK_LOG' && [ \${p#/proc/} != \$\$ ] && kill \${p#/proc/}; done; true"; }
sink_start() { sink_stop; docker compose exec -T worker rm -f $SINK_LOG; docker compose exec -d worker node -e "$SINK" "$SINK_LOG"; sleep 1; }
sink_mail() { docker compose exec -T worker sh -c "cat $SINK_LOG 2>/dev/null" | perl -0pe 's/=\r?\n//g'; }

cleanup() {
  sink_stop
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@e40.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
SET session_replication_role = replica;
DELETE FROM bhph.loan_ledger WHERE loan_account_id IN (SELECT id FROM bhph.loan_account WHERE dealership_id = '$D');
SET session_replication_role = origin;
DELETE FROM bhph.loan_payment WHERE loan_account_id IN (SELECT id FROM bhph.loan_account WHERE dealership_id = '$D');
DELETE FROM bhph.loan_account WHERE dealership_id = '$D';
DELETE FROM comm.message WHERE dealership_id = '$D';
UPDATE comm.settings SET default_sms_sender_id = NULL, default_email_sender_id = NULL WHERE dealership_id = '$D';
DELETE FROM comm.sender_identity WHERE dealership_id = '$D';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM platform.integration_credential WHERE dealership_id = '$D';
DELETE FROM platform.accounting_line WHERE entry_id IN (SELECT id FROM platform.accounting_entry WHERE dealership_id = '$D');
DELETE FROM platform.accounting_entry WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM sales.lead_interest WHERE dealership_id = '$D';
DELETE FROM sales.lead WHERE dealership_id = '$D';
DELETE FROM sales.deal WHERE dealership_id = '$D';
DELETE FROM sales.inventory_price_history WHERE inventory_unit_id IN (SELECT id FROM sales.inventory_unit WHERE dealership_id = '$D');
DELETE FROM sales.inventory_unit WHERE dealership_id = '$D';
DELETE FROM sales.vehicle_acquisition WHERE dealership_id = '$D';
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin = 'ZZN00000000000001';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D';
DELETE FROM platform.password_link WHERE user_id = '$OWN';
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM platform.dealership WHERE organization_id = '$ORG';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -f "$CJ"
}
cleanup
trap cleanup EXIT
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); }
H="x-dealership-id: $D"
post() { c -b $CJ -H "$H" -X POST -H "$J" -d "$1" "$B$2"; }
get() { c -b $CJ -H "$H" "$B$1"; }
id() { sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"; }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }
q() { $PSQL -c "$1"; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails+1)); fi; }
# the worker sends queued mail every 5 s
wait_sent() { for _ in $(seq 1 30); do [ "$(q "SELECT count(*) FROM comm.message WHERE dealership_id = '$D' AND channel = 'email' AND status IN ('queued','sending')")" = 0 ] && break; sleep 1; done; }
# the hourly run's notices for this rooftop, now (as the worker does it, in the worker container)
notices() { run_notices queueLoanNotices; }
visit_reminders() { run_notices queueVisitReminders; }
run_notices() {
  docker compose exec -T -w /app/worker worker node --input-type=module -e "
    import pg from 'pg'; import { kysely } from '@dmsamurai/shared/kysely'; import { $1 } from '@dmsamurai/shared/notify';
    pg.types.setTypeParser(pg.types.builtins.DATE, (v) => v);
    const c = new pg.Client({ connectionString: process.env.DATABASE_URL }); await c.connect();
    await c.query('BEGIN'); await c.query(\"SELECT set_config('app.dealership_id', '$D', true)\");
    const r = await $1(kysely(c), '$D'); await c.query('COMMIT'); await c.end();
    console.log(r.queued + ' ' + r.errors.length);"
}
msgs() { q "SELECT string_agg(channel||':'||purpose||':'||status||coalesce(':'||blocked_reason, ''), ',' ORDER BY channel, purpose, queued_at) FROM comm.message WHERE dealership_id = '$D' AND purpose = '$1'"; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Notify');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, phone, default_doc_fee, sales_tax_rate)
  VALUES ('$D', '$ORG', 'ZZ Notify Motors', 'America/Chicago', 'TX', '+15125550199', 150, 6.25);
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES ('$OWN', '$ORG', 'owner@e40.example', 'Olive', 'Owner');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour');
SQL
curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$T1\",\"password\":\"$PW\"}" $B/api/password-link/use
curl -sk -o /dev/null -c $CJ -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"owner@e40.example\",\"password\":\"$PW\"}" $B/api/auth/sign-in/email
q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@e40.example'" >/dev/null
TODAY=$(q "SELECT (now() AT TIME ZONE 'America/Chicago')::date")

# --- settings ---
get /api/admin/integrations
check "notification defaults: every notice, both channels" "$(grep -o '"auto":\[[^]]*\],"reminderDays":[0-9]*,"pastDueDays":\[[0-9,]*\]' <<<"$R")" '"auto":["payment_receipt.sms","payment_receipt.email","payment_reminder.sms","payment_reminder.email","past_due_notice.sms","past_due_notice.email","appointment_confirmation.sms","appointment_confirmation.email","appointment_reminder.sms","appointment_reminder.email","vehicle_ready.sms","vehicle_ready.email","maintenance_reminder.sms","maintenance_reminder.email"],"reminderDays":2,"pastDueDays":[3,10]'
ALL='"payment_receipt.sms","payment_receipt.email","payment_reminder.sms","payment_reminder.email","past_due_notice.sms","past_due_notice.email","appointment_confirmation.sms","appointment_confirmation.email","appointment_reminder.sms","appointment_reminder.email"'
post "{\"auto\":[$ALL],\"reminderDays\":3,\"visitReminderHours\":24,\"pastDueDays\":[10,3,99]}" /api/admin/integrations/notifications; check "past-due day not on the list refused" "$(code)" "[400]"
post '{"auto":["payment_receipt.fax"],"reminderDays":3,"visitReminderHours":24,"pastDueDays":[3]}' /api/admin/integrations/notifications; check "unknown channel refused" "$(code)" "[400]"
post "{\"auto\":[$ALL],\"reminderDays\":3,\"visitReminderHours\":24,\"pastDueDays\":[10,3]}" /api/admin/integrations/notifications; check "settings saved" "$(code)" "[200]"
check "stored sorted" "$(q "SELECT payment_reminder_days||' '||past_due_notice_days::text FROM comm.settings WHERE dealership_id = '$D'")" "3 {3,10}"
# no quiet hours and every day allowed, so the test gives the same answer at any hour
q "UPDATE comm.settings SET quiet_hours_start = '00:00', quiet_hours_end = '00:00', collections_allowed_days = '{1,2,3,4,5,6,7}' WHERE dealership_id = '$D'" >/dev/null
sink_start
post '{"enabled":true,"provider":"smtp","fromName":"ZZ Notify","fromEmail":"office@zz.example","smtp":{"host":"127.0.0.1","port":2526,"security":"none","user":""}}' /api/admin/integrations/email
check "email set up (fake SMTP)" "$(code)" "[200]"

# --- a loan: first payment due in 3 days (weekly) ---
post '{"vin":"ZZN00000000000001","modelYear":2016,"make":"Honda","model":"Civic","odometer":120400,"source":"auction","purchaseDate":"2026-10-01","status":"available","listPrice":"9000","purchasePrice":"5000","paidStatus":"paid"}' /api/inventory; U=$(id)
post "{\"inventoryUnitId\":\"$U\",\"dealType\":\"bhph\",\"newBuyer\":{\"firstName\":\"Bo\",\"lastName\":\"Borrower\",\"phone\":\"512 555 0171\",\"email\":\"bo@e40.example\"}}" /api/deals; DL=$(id)
post "{\"dealType\":\"bhph\",\"sellingPrice\":\"9000\",\"taxRatePercent\":\"6.25\",\"fees\":[{\"code\":\"doc_fee\",\"amount\":\"150\"}],\"downPayment\":\"1000\",\"paymentMethod\":\"cash\",\"contractDate\":\"$(q "SELECT '$TODAY'::date - 4")\",\"odometerOut\":120450,\"bhph\":{\"apr\":\"24.99\",\"payments\":78,\"frequency\":\"weekly\",\"firstDueDate\":\"$(q "SELECT '$TODAY'::date + 3")\"}}" /api/deals/$DL
post '{}' /api/deals/$DL/finalize; check "loan opened" "$(code)" "[200]"
L=$(q "SELECT id FROM bhph.loan_account WHERE deal_id = '$DL'")

# --- the hourly run: a reminder 3 days before; texts not set up, so the text is recorded as not sent ---
check "run queues the reminder email" "$(notices)" "1 0"
check "reminder: email queued, text not set up" "$(msgs payment_reminder)" "email:payment_reminder:queued,sms:payment_reminder:blocked:not_configured"
check "run again the same day: nothing new" "$(notices)" "0 0"
wait_sent
MAIL=$(sink_mail)
check "reminder email arrived" "$(grep -c '^To: bo@e40.example' <<<"$MAIL") $(grep -c 'Subject: Your payment to ZZ Notify Motors is due' <<<"$MAIL") $(grep -c 'Questions? Call us at +15125550199' <<<"$MAIL")" "1 1 1"

# --- a past-due notice on day 10 (days past due set directly: the run's own math is tested in loans.sh) ---
q "UPDATE bhph.loan_account SET days_past_due = 10 WHERE id = '$L'" >/dev/null
check "run queues the past-due notice" "$(notices)" "1 0"
check "past-due: email queued" "$(msgs past_due_notice | cut -d, -f1)" "email:past_due_notice:queued"
q "UPDATE bhph.loan_account SET days_past_due = 0 WHERE id = '$L'" >/dev/null

# --- a payment sends a receipt, on the ticked channels only (here: email, not text) ---
post '{"auto":["payment_receipt.email","payment_reminder.sms","payment_reminder.email","past_due_notice.sms","past_due_notice.email"],"reminderDays":3,"visitReminderHours":24,"pastDueDays":[3,10]}' /api/admin/integrations/notifications
post '{"amount":"150","method":"cash"}' /api/loans/$L/payments; check "payment taken" "$(code)" "[200]"
RCPT=$(grep -o '"receiptNumber":"[^"]*"' <<<"$R" | cut -d'"' -f4)
check "receipt by email only (text unticked)" "$(msgs payment_receipt)" "email:payment_receipt:queued"
wait_sent
check "receipt email arrived" "$(sink_mail | grep -c "Receipt number: $RCPT")" "1"
check "nothing failed to send" "$(q "SELECT count(*) FROM comm.message WHERE dealership_id = '$D' AND status = 'failed'")" "0"

# --- the loan page: messages, consent, send now ---
get /api/loans/$L
get /api/loans/$L/messages; check "loan messages on their own (for re-checking)" "$(grep -o '"purpose":"' <<<"$R" | wc -l | tr -d ' ')" "5"
get /api/loans/$L
check "loan shows its messages" "$(grep -o '"messages":\[.*\],"textConsent"' <<<"$R" | grep -o '"purpose":"' | wc -l | tr -d ' ')" "5"
check "no answer on texts yet; reachable both ways" "$(grep -o '"textConsent":null,"reachable":{"sms":true,"email":true}' <<<"$R" | wc -l | tr -d ' ')" "1"
post '{"granted":true}' /api/loans/$L/text-consent; check "consent saved" "$(code)" "[200]"
get /api/loans/$L; check "consent shows" "$(grep -o '"textConsent":{"granted":true' <<<"$R" | wc -l | tr -d ' ')" "1"
post '{"notice":"payment_reminder"}' /api/loans/$L/notify
check "send now: text not set up, email on its way" "$(grep -o '"channel":"[a-z]*","status":"[a-z]*","blockedReason":[a-z_"]*' <<<"$R" | tr '\n' ' ')" '"channel":"sms","status":"blocked","blockedReason":"not_configured" "channel":"email","status":"queued","blockedReason":null '
post '{"notice":"payment_reminder","channels":["email"]}' /api/loans/$L/notify
check "send now, email ticked only" "$(grep -o '"channel":"[a-z]*"' <<<"$R" | tr '\n' ' ')" '"channel":"email" '
post '{"notice":"payment_reminder","channels":[]}' /api/loans/$L/notify; check "nothing ticked refused" "$(code)" "[400]"
check "sent by staff is recorded" "$(q "SELECT count(*) FROM comm.message WHERE dealership_id = '$D' AND purpose = 'payment_reminder' AND sent_by = '$OWN'")" "3"
post '{"notice":"bogus"}' /api/loans/$L/notify; check "unknown notice refused" "$(code)" "[400]"
q "UPDATE platform.dealership SET phone = NULL WHERE id = '$D'" >/dev/null
get /api/loans/$L; check "loan page warns: rooftop has no phone" "$(grep -o '"rooftopPhone":false' <<<"$R")" '"rooftopPhone":false'
post '{"notice":"past_due_notice"}' /api/loans/$L/notify; check "rooftop without a phone: says which value is missing" "$(grep -o '"error":"[a-z_]*","missing":"[a-z_.]*"' <<<"$R") $(code)" '"error":"template_incomplete","missing":"dealership.phone" [409]'
post '{"amount":"150","method":"cash"}' /api/loans/$L/payments
check "a receipt that can't be written never stops the payment" "$(code) $(msgs payment_receipt | tr ',' '\n' | wc -l | tr -d ' ')" "[200] 1"
q "UPDATE platform.dealership SET phone = '+15125550199' WHERE id = '$D'" >/dev/null
# --- showroom visits: confirmation when scheduled or moved, reminder N hours before, send now ---
post "{\"auto\":[$ALL],\"reminderDays\":3,\"visitReminderHours\":2,\"pastDueDays\":[3,10]}" /api/admin/integrations/notifications
check "visit reminder hours saved" "$(code) $(q "SELECT visit_reminder_hours FROM comm.settings WHERE dealership_id = '$D'")" "[200] 2"
at() { q "SELECT to_char((now() + interval '$1') AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:00\"Z\"')"; }
vmsgs() { q "SELECT string_agg(channel||':'||purpose||':'||status||coalesce(':'||blocked_reason, ''), ',' ORDER BY queued_at, channel) FROM comm.message WHERE dealership_id = '$D' AND related_type = 'lead'"; }
post "{\"customer\":{\"firstName\":\"Vi\",\"lastName\":\"Visitor\",\"phone\":\"512 555 0172\",\"email\":\"vi@e40.example\"},\"lead\":{\"source\":\"walk_in\",\"appointmentAt\":\"$(at '90 minutes')\"}}" /api/leads
V=$(id); check "lead with a visit" "$(code)" "[200]"
check "visit confirmed on its own (text not set up)" "$(vmsgs)" "email:appointment_confirmation:queued,sms:appointment_confirmation:blocked:not_configured"
SAME=$(q "SELECT to_char(appointment_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') FROM sales.lead WHERE customer_id = '$V'")
post "{\"status\":\"appointment\",\"appointmentAt\":\"$SAME\"}" /api/customers/$V/lead
check "same time again: no new confirmation" "$(code) $(vmsgs | tr ',' '\n' | wc -l | tr -d ' ')" "[200] 2"
check "run: visit confirmed at short notice, no reminder" "$(visit_reminders)" "0 0"
post "{\"status\":\"appointment\",\"appointmentAt\":\"$(at '100 minutes')\"}" /api/customers/$V/lead
check "visit moved: confirmed again" "$(vmsgs | tr ',' '\n' | grep -c appointment_confirmation)" "4"
q "UPDATE comm.message SET queued_at = queued_at - interval '5 hours' WHERE dealership_id = '$D' AND related_type = 'lead'" >/dev/null
check "run: reminder 2 hours before" "$(visit_reminders)" "1 0"
check "reminder: email queued, text not set up" "$(vmsgs | tr ',' '\n' | grep appointment_reminder | sort | tr '\n' ' ')" "email:appointment_reminder:queued sms:appointment_reminder:blocked:not_configured "
check "run again: nothing new" "$(visit_reminders)" "0 0"
post '{"notice":"appointment_reminder","channels":["email"]}' /api/customers/$V/notify
check "send now: visit reminder by email" "$(grep -o '"channel":"[a-z]*","status":"[a-z]*"' <<<"$R")" '"channel":"email","status":"queued"'
get /api/customers/$V
check "lead page shows its visit messages" "$(grep -o '"notify":{"messages":\[.*\],"reachable":{"sms":true,"email":true}' <<<"$R" | grep -o '"purpose":"' | wc -l | tr -d ' ')" "7"
get /api/customers/$V/messages; check "visit messages on their own (for re-checking)" "$(grep -o '"purpose":"' <<<"$R" | wc -l | tr -d ' ')" "7"
wait_sent
check "visit emails arrived" "$(sink_mail | grep -c 'Subject: Your visit to ZZ Notify Motors') $(sink_mail | grep -c 'Subject: Reminder: your visit to ZZ Notify Motors')" "2 2"
# the customer's link in those emails: see, move or cancel the visit (no sign-in)
pub() { if [ $# -gt 1 ]; then c -X POST -H "$J" -d "$2" "$B$1"; else c "$B$1"; fi; }
VT=$(sink_mail | grep -o '/visit/[0-9a-f-]*\.[A-Za-z0-9_-]*' | head -1 | cut -d/ -f3)
check "visit emails carry the change link" "${VT%%.*}" "$(q "SELECT id FROM sales.lead WHERE customer_id = '$V'")"
pub /api/public/visits/$VT; check "the link opens the visit" "$(grep -o '"status":"appointment","canChange":true' <<<"$R")" '"status":"appointment","canChange":true'
check "the link shows nothing about the person" "$(grep -c 'Visitor\|vi@e40\|5550172' <<<"$R")" "0"
pub /api/public/visits/${VT%%.*}.AAAAAAAAAAAAAAAAAAAAAA; check "a forged visit link is 404" "$(code)" "[404]"
pub /api/public/appointments/$VT; check "a visit link doesn't open a service appointment" "$(code)" "[404]"
MON=$(q "SELECT (date_trunc('week', now() AT TIME ZONE timezone)::date + 7) FROM platform.dealership WHERE id = '$D'")
pub "/api/public/visits/$VT/slots?date=$MON"; check "times: 9 to 5:30 without shop hours" "$(grep -o '"time":"[0-9:]*"' <<<"$R" | cut -d'"' -f4 | sed -n '1p;$p' | paste -sd, -) $(grep -o '"time"' <<<"$R" | wc -l | tr -d ' ')" "09:00,17:30 18"
pub "/api/public/visits/$VT/slots?date=$(q "SELECT '$MON'::date - 1")"; check "closed Sunday" "$R" '{"slots":[]} [200]'
pub /api/public/visits/$VT/reschedule "{\"startsAt\":\"${MON}T08:00\"}"; check "before opening refused" "$(code)" "[409]"
pub /api/public/visits/$VT/reschedule "{\"startsAt\":\"${MON}T10:00\"}"; check "customer moves it" "$(grep -o '"startsAt":"[^"]*"' <<<"$R")" "\"startsAt\":\"${MON}T10:00\""
check "moved by the customer: confirmed again" "$(vmsgs | tr ',' '\n' | grep -c appointment_confirmation)" "6"
pub /api/public/visits/$VT/cancel '{}'; check "customer cancels: back to contacted" "$(grep -o '"startsAt":null,"status":"contacted","canChange":false' <<<"$R")" '"startsAt":null,"status":"contacted","canChange":false'
pub /api/public/visits/$VT/cancel '{}'; check "can't cancel twice" "$(code)" "[409]"
post "{\"status\":\"appointment\",\"appointmentAt\":\"$(at '3 hours')\"}" /api/customers/$V/lead
q "UPDATE sales.lead SET appointment_at = now() - interval '1 hour' WHERE customer_id = '$V'" >/dev/null
post '{"notice":"appointment_confirmation"}' /api/customers/$V/notify; check "visit passed: refused" "$(grep -o '"error":"[a-z_]*"' <<<"$R")" '"error":"visit_passed"'
post "{\"status\":\"contacted\"}" /api/customers/$V/lead
post '{"notice":"appointment_confirmation"}' /api/customers/$V/notify; check "no visit: refused" "$(grep -o '"error":"[a-z_]*"' <<<"$R")" '"error":"no_visit"'

q "DELETE FROM master.customer_contact_point WHERE channel = 'email' AND customer_id = (SELECT borrower_id FROM bhph.loan_account WHERE id = '$L')" >/dev/null
post '{"notice":"payment_reminder","channels":["email"]}' /api/loans/$L/notify
check "no email on file: that channel says so" "$(grep -o '"channel":"email","status":"blocked","blockedReason":"[a-z_]*"' <<<"$R")" '"channel":"email","status":"blocked","blockedReason":"no_address"'
q "UPDATE master.customer SET do_not_contact = true WHERE id = (SELECT borrower_id FROM bhph.loan_account WHERE id = '$L')" >/dev/null
post '{"notice":"payment_reminder"}' /api/loans/$L/notify; check "do-not-contact: nothing sent" "$(grep -o '"error":"[a-z_]*"' <<<"$R") $(code)" '"error":"do_not_contact" [409]'
get /api/loans/$L; check "loan page knows: do not contact" "$(grep -o '"doNotContact":true' <<<"$R")" '"doNotContact":true'

echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
