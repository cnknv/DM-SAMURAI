#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# E2E test of service appointments on a throwaway "ZZ Appt" org: shop and technician hours, free times, staff booking,
# online booking (off until turned on), the customer's signed link to move or cancel, and opening the RO from an
# appointment. No messaging is connected, so notices are recorded as blocked (not_configured): we check they were written.
set -u
cd "$(dirname "$0")/../.."; source .env
PSQL="docker compose exec -T postgres psql -U $POSTGRES_USER -d $POSTGRES_DB -At -v ON_ERROR_STOP=1"
B=https://localhost; J='content-type: application/json'
ORG=00000000-0000-0000-0000-0000000a9901; D=00000000-0000-0000-0000-0000000a99d1
OWN=00000000-0000-0000-0000-0000000a990a; ADV=00000000-0000-0000-0000-0000000a990b; TEC=00000000-0000-0000-0000-0000000a990c
tok() { openssl rand -base64 32 | tr '+/' '-_' | tr -d '=\n'; }
PW1=$(tok); PW2=$(tok); PW3=$(tok); T1=$(tok); T2=$(tok); T3=$(tok)
W=$(mktemp -d); CJ=$W/owner; CJA=$W/advisor; CJT=$W/tech
cleanup() {
  $PSQL >/dev/null <<SQL
DELETE FROM auth."user" WHERE email LIKE '%@a99.example';
DELETE FROM auth."rateLimit" WHERE key LIKE '%/sign-in/%';
DELETE FROM comm.message WHERE dealership_id = '$D';
DELETE FROM platform.outbox_event WHERE dealership_id = '$D';
DELETE FROM service.ro_job WHERE repair_order_id IN (SELECT id FROM service.repair_order WHERE dealership_id = '$D');
DELETE FROM service.repair_order WHERE dealership_id = '$D';
DELETE FROM service.service_appointment WHERE dealership_id = '$D';
DELETE FROM service.technician_hours WHERE dealership_id = '$D';
DELETE FROM service.shop_hours WHERE dealership_id = '$D';
DELETE FROM service.technician WHERE dealership_id = '$D';
DELETE FROM sales.lead WHERE dealership_id = '$D';
DELETE FROM master.vehicle_ownership WHERE customer_id IN (SELECT id FROM master.customer WHERE dealership_id = '$D');
DELETE FROM master.customer WHERE dealership_id = '$D';
DELETE FROM master.vehicle WHERE vin LIKE 'ZZA%';
DELETE FROM platform.document_counter WHERE dealership_id = '$D';
DELETE FROM platform.audit_log WHERE dealership_id = '$D' OR user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.password_link WHERE user_id IN (SELECT id FROM platform.app_user WHERE organization_id = '$ORG');
DELETE FROM platform.user_role WHERE dealership_id = '$D';
DELETE FROM platform.app_user WHERE organization_id = '$ORG';
DELETE FROM comm.settings WHERE dealership_id = '$D';
DELETE FROM platform.dealership WHERE id = '$D';
DELETE FROM platform.organization WHERE id = '$ORG';
SQL
  rm -rf "$W"
}
trap cleanup EXIT
c() { R=$(curl -sk -w ' [%{http_code}]' "$@"); }
H="x-dealership-id: $D"
post() { c -b $1 -H "$H" -X POST -H "$J" -d "$2" "$B$3"; }
get() { c -b $1 -H "$H" "$B$2"; }
pub() { if [ $# -gt 1 ]; then c -X POST -H "$J" -d "$2" "$B$1"; else c "$B$1"; fi; }
id() { sed 's/.*"id":"\([^"]*\)".*/\1/' <<<"$R"; }
field() { grep -o "\"$1\":\"[^\"]*\"" <<<"$R" | head -1 | cut -d'"' -f4; }
times() { grep -o '"time":"[0-9:]*"' <<<"$R" | cut -d'"' -f4 | paste -sd, -; }
code() { grep -o '\[[0-9]*\]$' <<<"$R"; }
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], want [$3]"; fails=$((fails+1)); fi; }
q() { $PSQL -c "$1"; }

$PSQL >/dev/null <<SQL
INSERT INTO platform.organization (id, name) VALUES ('$ORG', 'ZZ Appt');
INSERT INTO platform.dealership (id, organization_id, name, timezone, state, default_doc_fee, sales_tax_rate, phone)
  VALUES ('$D', '$ORG', 'ZZ Appt Auto', 'America/Chicago', 'TX', 150, 8.25, '+15125550100');
INSERT INTO platform.app_user (id, organization_id, email, first_name, last_name) VALUES
  ('$OWN', '$ORG', 'owner@a99.example', 'Olive', 'Owner'), ('$ADV', '$ORG', 'adv@a99.example', 'Avery', 'Advisor'),
  ('$TEC', '$ORG', 'tech@a99.example', 'Toni', 'Tech');
INSERT INTO platform.user_role SELECT '$OWN', '$D', id FROM platform.role WHERE code = 'owner';
INSERT INTO platform.user_role SELECT '$ADV', '$D', id FROM platform.role WHERE code = 'service_advisor';
INSERT INTO platform.user_role SELECT '$TEC', '$D', id FROM platform.role WHERE code = 'technician';
INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at) VALUES
  ('$OWN', 'invite', sha256(convert_to('$T1', 'UTF8')), now() + interval '1 hour'),
  ('$ADV', 'invite', sha256(convert_to('$T2', 'UTF8')), now() + interval '1 hour'),
  ('$TEC', 'invite', sha256(convert_to('$T3', 'UTF8')), now() + interval '1 hour');
SQL
for p in "$T1 $PW1" "$T2 $PW2" "$T3 $PW3"; do set -- $p; curl -sk -o /dev/null -X POST -H "$J" -d "{\"token\":\"$1\",\"password\":\"$2\"}" $B/api/password-link/use; done
for p in "$CJ owner $PW1" "$CJA adv $PW2" "$CJT tech $PW3"; do set -- $p
  curl -sk -o /dev/null -c $1 -X POST -H "$J" -H "origin: $B" -d "{\"email\":\"$2@a99.example\",\"password\":\"$3\"}" $B/api/auth/sign-in/email; done

q "UPDATE auth.\"user\" SET \"twoFactorEnabled\" = true WHERE email = 'owner@a99.example'" >/dev/null # owners need 2FA

MON=$(q "SELECT (date_trunc('week', now() AT TIME ZONE 'America/Chicago')::date + 7)::text")
TUE=$(q "SELECT '$MON'::date + 1"); SAT=$(q "SELECT '$MON'::date + 5")
WEEK='[1,2,3,4,5]'
HOURS=$(sed 's/\([0-9]\)/{"weekday":\1,"opens":"08:00","closes":"17:00"}/g' <<<"$WEEK")
TECH=$(sed 's/\([0-9]\)/{"weekday":\1,"starts":"08:00","ends":"12:00"}/g' <<<"$WEEK")

echo "-- settings"
post $CJA "{\"hours\":$HOURS,\"technicians\":[],\"onlineBooking\":false}" /api/service/schedule; check "advisors can't set hours" "$(code)" "[403]"
post $CJ '{"hours":[{"weekday":1,"opens":"17:00","closes":"08:00"}],"technicians":[],"onlineBooking":false}' /api/service/schedule
check "closing before opening refused" "$(code)" "[400]"
post $CJ "{\"hours\":$HOURS,\"technicians\":[{\"id\":\"$ADV\",\"hours\":$TECH}],\"onlineBooking\":false}" /api/service/schedule
check "only technicians get hours" "$(code)" "[400]"
post $CJ "{\"hours\":$HOURS,\"technicians\":[{\"id\":\"$TEC\",\"hours\":$TECH}],\"onlineBooking\":false}" /api/service/schedule; check "hours saved" "$(code)" "[200]"
get $CJT /api/service/schedule; check "the tech's hours come back" "$(grep -o '"starts":"08:00","ends":"12:00"' <<<"$R" | wc -l | tr -d ' ')" "5"

echo "-- free times"
get $CJA "/api/service/availability?date=$MON&hours=1"; check "Monday, 1 hour jobs: the tech's morning" "$(times)" "08:00,08:30,09:00,09:30,10:00,10:30,11:00"
get $CJA "/api/service/availability?date=$MON&hours=4"; check "a 4-hour job fits only at 8" "$(times)" "08:00"
get $CJA "/api/service/availability?date=$SAT&hours=1"; check "Saturday is closed" "$(grep -o '"open":false' <<<"$R")$(times)" '"open":false'

echo "-- staff booking"
NEWC='{"firstName":"Rita","lastName":"Appt","phone":"(512) 555-0141"}'
post $CJA "{\"newCustomer\":$NEWC,\"vehicleDescription\":\"2016 Honda Civic\",\"startsAt\":\"${MON}T09:00\",\"concern\":\"Oil change\"}" /api/service/appointments
check "advisor books Rita at 9" "$(code)" "[200]"; A1=$(id)
check "the free tech was given the job" "$(q "SELECT technician_id FROM service.service_appointment WHERE id = '$A1'")" "$TEC"
check "a confirmation was written, with her link" "$(q "SELECT count(*) FROM comm.message WHERE related_id = '$A1' AND purpose = 'appointment_confirmation' AND body LIKE '%/appointment/$A1.%'")" "1"
get $CJA "/api/service/availability?date=$MON&hours=1"; check "9 to 10 is taken now" "$(times)" "08:00,10:00,10:30,11:00"
post $CJT "{\"customerId\":\"x\"}" /api/service/appointments; check "a bad body is refused first" "$(code)" "[400]"
CID=$(q "SELECT customer_id FROM service.service_appointment WHERE id = '$A1'")
post $CJT "{\"customerId\":\"$CID\",\"vehicleDescription\":\"Civic\",\"startsAt\":\"${MON}T10:00\",\"concern\":\"x\"}" /api/service/appointments
check "technicians can't book" "$(code)" "[403]"
post $CJA "{\"customerId\":\"$CID\",\"startsAt\":\"${MON}T10:00\",\"concern\":\"x\"}" /api/service/appointments; check "needs a car" "$(code)" "[400]"

echo "-- online booking"
pub /api/public/book/$D; check "off until turned on" "$(code)" "[404]"
post $CJ "{\"hours\":$HOURS,\"technicians\":[{\"id\":\"$TEC\",\"hours\":$TECH}],\"onlineBooking\":true}" /api/service/schedule
pub /api/public/book/$D; check "the booking page shows the shop" "$(field name)" "ZZ Appt Auto"
pub "/api/public/book/$D/slots?date=$MON"; check "online sees the same free times" "$(times)" "08:00,10:00,10:30,11:00"
check "no technician names online" "$(grep -c technician <<<"$R")" "0"
SAM='"firstName":"Sam","lastName":"Online","phone":"512-555-0142","vehicle":"2012 Ford F-150","concern":"Brakes squeak"'
pub /api/public/book/$D "{$SAM,\"startsAt\":\"${MON}T09:00\"}"; check "a taken time is refused" "$(code)" "[409]"
pub /api/public/book/$D "{${SAM/512-555-0142/12},\"startsAt\":\"${MON}T08:00\"}"; check "a bad phone is refused" "$(code)" "[400]"
pub /api/public/book/$D "{$SAM,\"startsAt\":\"${MON}T08:00\"}"; check "Sam books 8 online" "$(code)" "[200]"; TOKEN=$(field token)
A2=${TOKEN%%.*}
check "booked online, with a car description" "$(q "SELECT source || ' ' || vehicle_description FROM service.service_appointment WHERE id = '$A2'")" "online 2012 Ford F-150"
pub /api/public/book/$D "{${SAM/Online/Other},\"startsAt\":\"${MON}T11:00\"}"; A3=$(q "SELECT id FROM service.service_appointment WHERE dealership_id = '$D' ORDER BY created_at DESC LIMIT 1")
check "same phone, another name: the same customer, nothing about them shown" "$(q "SELECT count(DISTINCT customer_id) FROM service.service_appointment WHERE source = 'online' AND dealership_id = '$D'") $(grep -c 'Sam\|C10' <<<"$R")" "1 0"
pub /api/public/book/$D "{$SAM,\"startsAt\":\"${TUE}T08:00\"}"
pub /api/public/book/$D "{$SAM,\"startsAt\":\"${TUE}T09:00\"}"; check "4th online booking in a day from one number refused" "$(code)" "[429]"
check "Sam is one customer" "$(q "SELECT count(*) FROM master.customer WHERE dealership_id = '$D' AND last_name = 'Online'")" "1"

echo "-- the customer's link"
pub /api/public/appointments/$TOKEN; check "the link opens it" "$(field status) $(field startsAt)" "scheduled ${MON}T08:00"
check "no phone numbers but the shop's" "$(grep -o '555014[12]' <<<"$R" | wc -l | tr -d ' ')" "0"
pub /api/public/appointments/$A2.AAAAAAAAAAAAAAAAAAAAAA; check "a forged link is 404" "$(code)" "[404]"
pub "/api/public/appointments/$TOKEN/slots?date=$MON"; check "moving it: its own time counts as free" "$(times)" "08:00,10:00"
pub /api/public/appointments/$TOKEN/reschedule "{\"startsAt\":\"${MON}T09:00\"}"; check "can't move onto Rita" "$(code)" "[409]"
pub /api/public/appointments/$TOKEN/reschedule "{\"startsAt\":\"${MON}T10:00\"}"; check "moved to 10" "$(field startsAt)" "${MON}T10:00"
check "a new confirmation went out" "$(q "SELECT count(*) FROM comm.message WHERE related_id = '$A2' AND purpose = 'appointment_confirmation'")" "2"
pub /api/public/appointments/$TOKEN/cancel '{}'; check "cancelled" "$(field status)" "cancelled"
check "with a cancellation notice" "$(q "SELECT count(*) FROM comm.message m JOIN comm.message_template t ON t.id = m.template_id WHERE m.related_id = '$A2' AND t.code = 'service_appt_cancelled'")" "1"
pub /api/public/appointments/$TOKEN/cancel '{}'; check "can't cancel twice" "$(code)" "[409]"
q "UPDATE service.service_appointment SET status = 'no_show' WHERE customer_id = (SELECT customer_id FROM service.service_appointment WHERE id = '$A2') AND id <> '$A2'" >/dev/null
check "cancelled and missed bookings don't make a customer" "$(q "SET app.dealership_id = '$D'; SELECT is_customer FROM master.v_customer_list WHERE last_name = 'Online'" | tail -1)" "f"
check "a booked one is a service customer" "$(q "SET app.dealership_id = '$D'; SELECT customer_kind FROM master.v_customer_list WHERE id = '$CID'" | tail -1)" "service"

echo "-- the calendar and changes"
get $CJT "/api/service/appointments?from=$MON&to=$(q "SELECT '$MON'::date + 6")"; check "techs see the week" "$(grep -o '"status":"[a-z_]*"' <<<"$R" | wc -l | tr -d ' ')" "4"
# showroom visits share the calendar (CRM → Appointments)
VAT=$(q "SELECT to_char(('$MON 15:00'::timestamp AT TIME ZONE timezone) AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') FROM platform.dealership WHERE id = '$D'")
post $CJ "{\"customer\":{\"firstName\":\"Vic\",\"lastName\":\"Visit\",\"phone\":\"512 555 0149\"},\"lead\":{\"source\":\"walk_in\",\"appointmentAt\":\"$VAT\"}}" /api/leads
get $CJT "/api/sales/visits?from=$MON&to=$(q "SELECT '$MON'::date + 6")"; check "showroom visits for the same week" "$(grep -o '"status":"appointment","customer_id":"[^"]*","starts_at":"[^"]*"' <<<"$R" | grep -o 'starts_at":"[^"]*' | cut -d'"' -f3) $(grep -o '"customer_name":"[^"]*"' <<<"$R" | cut -d'"' -f4)" "${MON}T15:00 Vic Visit"
get $CJT "/api/sales/visits?from=$MON&to=$(q "SELECT '$MON'::date + 60")"; check "visits: six weeks at most" "$(code)" "[400]"
get $CJA /api/service/appointments/$A1; check "staff get her link" "$(grep -c "/appointment/$A1\." <<<"$R")" "1"
post $CJA "{\"startsAt\":\"${TUE}T11:00\"}" /api/service/appointments/$A1; check "moved to Tuesday" "$(q "SELECT to_char(scheduled_at AT TIME ZONE 'America/Chicago', 'YYYY-MM-DD\"T\"HH24:MI') FROM service.service_appointment WHERE id = '$A1'")" "${TUE}T11:00"
check "she's told" "$(q "SELECT count(*) FROM comm.message WHERE related_id = '$A1' AND purpose = 'appointment_confirmation'")" "2"
post $CJA '{"status":"arrived"}' /api/service/appointments/$A1; check "checked in" "$(code)" "[200]"
post $CJA "{\"roType\":\"customer\",\"customerId\":\"$CID\",\"vehicle\":{\"vin\":\"ZZA00000000000001\",\"modelYear\":2016,\"make\":\"Honda\",\"model\":\"Civic\"},\"concern\":\"Oil change\",\"appointmentId\":\"$A1\"}" /api/service/ros
check "RO opened from it" "$(code)" "[200]"; RO=$(id)
check "the appointment is done, with the car" "$(q "SELECT a.status || ' ' || (a.vehicle_id IS NOT NULL) || ' ' || (r.appointment_id = a.id) FROM service.service_appointment a, service.repair_order r WHERE a.id = '$A1' AND r.id = '$RO'")" "converted true true"
post $CJA '{"status":"cancelled"}' /api/service/appointments/$A1; check "a converted appointment can't change" "$(code)" "[409]"
post $CJA "{\"roType\":\"customer\",\"customerId\":\"$CID\",\"vehicleId\":\"$(q "SELECT vehicle_id FROM service.service_appointment WHERE id = '$A1'")\",\"concern\":\"x\",\"appointmentId\":\"$A1\"}" /api/service/ros
check "not twice" "$(code)" "[409]"

echo "-- reminders"
q "UPDATE service.service_appointment SET scheduled_at = now() + interval '3 hours', status = 'scheduled' WHERE id = '$A3'" >/dev/null
check "the worker's run finds the rooftop" "$(q "SELECT count(*) FROM sales.dealerships_with_upcoming_visits() d WHERE d = '$D'")" "1"
# the worker's hourly run also goes once when it starts. Booked days ago: its confirmation is old, so a reminder is due
q "UPDATE comm.message SET queued_at = now() - interval '3 days' WHERE related_id = '$A3'" >/dev/null
docker compose restart worker >/dev/null 2>&1
for _ in $(seq 20); do n=$(q "SELECT count(*) FROM comm.message WHERE related_id = '$A3' AND purpose = 'appointment_reminder'"); [ "$n" != 0 ] && break; sleep 1; done
check "a reminder with the link was written" "$(q "SELECT count(*) FROM comm.message WHERE related_id = '$A3' AND purpose = 'appointment_reminder' AND body LIKE '%/appointment/$A3.%'")" "1"

echo; [ $fails = 0 ] && echo "all checks passed" || { echo "$fails failed"; exit 1; }
