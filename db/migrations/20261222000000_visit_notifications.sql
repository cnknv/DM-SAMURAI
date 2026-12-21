-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Showroom visit notifications for leads: a confirmation when a visit is scheduled or moved, and a reminder some hours
-- before it (the worker's hourly run). Text and email, switched per channel in comm.settings.auto_notices like the
-- loan notices, on by default. Templates in English and Spanish.
ALTER TABLE comm.settings DROP CONSTRAINT settings_auto_notices_check;
ALTER TABLE comm.settings
  ALTER COLUMN auto_notices SET DEFAULT '{payment_receipt.sms,payment_receipt.email,payment_reminder.sms,payment_reminder.email,past_due_notice.sms,past_due_notice.email,appointment_confirmation.sms,appointment_confirmation.email,appointment_reminder.sms,appointment_reminder.email}',
  ADD CONSTRAINT settings_auto_notices_check CHECK (auto_notices <@ ARRAY['payment_receipt.sms','payment_receipt.email',
    'payment_reminder.sms','payment_reminder.email','past_due_notice.sms','past_due_notice.email',
    'appointment_confirmation.sms','appointment_confirmation.email','appointment_reminder.sms','appointment_reminder.email']),
  ADD COLUMN visit_reminder_hours SMALLINT NOT NULL DEFAULT 24 CHECK (visit_reminder_hours IN (1, 2, 3, 4, 24, 48));
UPDATE comm.settings SET auto_notices = auto_notices
  || '{appointment_confirmation.sms,appointment_confirmation.email,appointment_reminder.sms,appointment_reminder.email}';

-- The worker works one dealership at a time; this tells it which have a showroom visit in the next two days, nothing more.
CREATE FUNCTION sales.dealerships_with_upcoming_visits() RETURNS SETOF uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT DISTINCT dealership_id FROM sales.lead
         WHERE status = 'appointment' AND appointment_at > now() AND appointment_at <= now() + interval '49 hours' $$;
REVOKE EXECUTE ON FUNCTION sales.dealerships_with_upcoming_visits() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION sales.dealerships_with_upcoming_visits() TO dmsamurai_app;

INSERT INTO comm.message_template (code, channel, locale, category, purpose, name, subject, body_text) VALUES
('visit_confirmation','sms','en','transactional','appointment_confirmation','Visit confirmation', NULL,
 'Hi {{customer.first_name}}, your visit to {{dealership.name}} is set for {{appointment.date}} at {{appointment.time}}. Need to change it? Call {{dealership.phone}}.'),
('visit_confirmation','sms','es','transactional','appointment_confirmation','Confirmación de visita', NULL,
 'Hola {{customer.first_name}}, su visita a {{dealership.name}} es el {{appointment.date}} a las {{appointment.time}}. ¿Necesita cambiarla? Llame al {{dealership.phone}}.'),
('visit_confirmation','email','en','transactional','appointment_confirmation','Visit confirmation', 'Your visit to {{dealership.name}}: {{appointment.date}} at {{appointment.time}}',
 E'Hi {{customer.first_name}},\n\nYour visit to {{dealership.name}} is set for {{appointment.date}} at {{appointment.time}}. We look forward to seeing you.\n\nNeed to change it? Call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
('visit_confirmation','email','es','transactional','appointment_confirmation','Confirmación de visita', 'Su visita a {{dealership.name}}: {{appointment.date}} a las {{appointment.time}}',
 E'Hola {{customer.first_name}},\n\nSu visita a {{dealership.name}} es el {{appointment.date}} a las {{appointment.time}}. Le esperamos.\n\n¿Necesita cambiarla? Llámenos al {{dealership.phone}}.\n\n{{dealership.name}}'),
('visit_reminder','sms','en','transactional','appointment_reminder','Visit reminder', NULL,
 'Hi {{customer.first_name}}, a reminder of your visit to {{dealership.name}} on {{appointment.date}} at {{appointment.time}}. Need to change it? Call {{dealership.phone}}.'),
('visit_reminder','sms','es','transactional','appointment_reminder','Recordatorio de visita', NULL,
 'Hola {{customer.first_name}}, le recordamos su visita a {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}. ¿Necesita cambiarla? Llame al {{dealership.phone}}.'),
('visit_reminder','email','en','transactional','appointment_reminder','Visit reminder', 'Reminder: your visit to {{dealership.name}} on {{appointment.date}}',
 E'Hi {{customer.first_name}},\n\nA reminder of your visit to {{dealership.name}} on {{appointment.date}} at {{appointment.time}}.\n\nNeed to change it? Call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
('visit_reminder','email','es','transactional','appointment_reminder','Recordatorio de visita', 'Recordatorio: su visita a {{dealership.name}} el {{appointment.date}}',
 E'Hola {{customer.first_name}},\n\nLe recordamos su visita a {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}.\n\n¿Necesita cambiarla? Llámenos al {{dealership.phone}}.\n\n{{dealership.name}}');

-- migrate:down
DELETE FROM comm.message_template WHERE dealership_id IS NULL AND code IN ('visit_confirmation', 'visit_reminder');
DROP FUNCTION sales.dealerships_with_upcoming_visits();
ALTER TABLE comm.settings DROP COLUMN visit_reminder_hours, DROP CONSTRAINT settings_auto_notices_check;
UPDATE comm.settings SET auto_notices = ARRAY(SELECT n FROM unnest(auto_notices) n WHERE n NOT LIKE 'appointment_%');
ALTER TABLE comm.settings
  ALTER COLUMN auto_notices SET DEFAULT '{payment_receipt.sms,payment_receipt.email,payment_reminder.sms,payment_reminder.email,past_due_notice.sms,past_due_notice.email}',
  ADD CONSTRAINT settings_auto_notices_check CHECK (auto_notices <@ ARRAY['payment_receipt.sms','payment_receipt.email',
    'payment_reminder.sms','payment_reminder.email','past_due_notice.sms','past_due_notice.email']);
