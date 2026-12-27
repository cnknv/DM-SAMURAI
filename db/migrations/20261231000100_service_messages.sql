-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Service messages:
--  * estimate approval: the advisor sends the customer a link (/estimate/<token>); they approve or decline each job and
--    type their name; the RO opens with what they approved (authorization method "online")
--  * vehicle ready: when a customer RO is completed (Integrations switch, on by default)
--  * maintenance reminder: N months after each customer invoice (comm.settings.maintenance_reminder_months, 0 = off),
--    sent by the worker's hourly run in the daytime, with the online booking link when the rooftop takes bookings
ALTER TABLE service.repair_order DROP CONSTRAINT repair_order_authorization_method_check,
  ADD CONSTRAINT repair_order_authorization_method_check
    CHECK (authorization_method IN ('signature','text','email','phone_recorded','in_person','online')),
  ADD COLUMN authorized_by_name TEXT;   -- the name typed by the customer when approving online

ALTER TABLE comm.settings DROP CONSTRAINT settings_auto_notices_check;
ALTER TABLE comm.settings
  ALTER COLUMN auto_notices SET DEFAULT '{payment_receipt.sms,payment_receipt.email,payment_reminder.sms,payment_reminder.email,past_due_notice.sms,past_due_notice.email,appointment_confirmation.sms,appointment_confirmation.email,appointment_reminder.sms,appointment_reminder.email,vehicle_ready.sms,vehicle_ready.email,maintenance_reminder.sms,maintenance_reminder.email}',
  ADD CONSTRAINT settings_auto_notices_check CHECK (auto_notices <@ ARRAY['payment_receipt.sms','payment_receipt.email',
    'payment_reminder.sms','payment_reminder.email','past_due_notice.sms','past_due_notice.email',
    'appointment_confirmation.sms','appointment_confirmation.email','appointment_reminder.sms','appointment_reminder.email',
    'vehicle_ready.sms','vehicle_ready.email','maintenance_reminder.sms','maintenance_reminder.email']),
  ADD COLUMN maintenance_reminder_months SMALLINT NOT NULL DEFAULT 6 CHECK (maintenance_reminder_months BETWEEN 0 AND 24);
UPDATE comm.settings SET auto_notices = auto_notices || '{vehicle_ready.sms,vehicle_ready.email,maintenance_reminder.sms,maintenance_reminder.email}';

CREATE INDEX ix_service_reminder_due ON service.service_reminder (dealership_id, status, due_date);
CREATE INDEX ix_service_reminder_vehicle ON service.service_reminder (vehicle_id);

-- The customer's estimate link names only the RO; this finds its rooftop, nothing more.
CREATE FUNCTION service.ro_dealership(p_id uuid) RETURNS uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT dealership_id FROM service.repair_order WHERE id = p_id AND ro_type = 'customer' $$;
REVOKE EXECUTE ON FUNCTION service.ro_dealership(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION service.ro_dealership(uuid) TO dmsamurai_app;

-- The worker works one dealership at a time; this tells it which have a maintenance reminder due, nothing more.
CREATE FUNCTION service.dealerships_with_due_reminders() RETURNS SETOF uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT DISTINCT r.dealership_id FROM service.service_reminder r
         WHERE r.status = 'pending' AND r.reminder_type = 'maintenance_due' AND r.due_date <= CURRENT_DATE + 1 $$;
REVOKE EXECUTE ON FUNCTION service.dealerships_with_due_reminders() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION service.dealerships_with_due_reminders() TO dmsamurai_app;

INSERT INTO comm.message_template (code, channel, locale, category, purpose, name, subject, body_text) VALUES
('ro_estimate_approval','sms','en','service','ro_estimate_approval','Estimate for approval', NULL,
 'Hi {{customer.first_name}}, your estimate for the {{vehicle.name}} at {{dealership.name}} is ready: {{estimate.amount}}. Review and approve it here: {{links.estimate}}'),
('ro_estimate_approval','sms','es','service','ro_estimate_approval','Presupuesto para aprobar', NULL,
 'Hola {{customer.first_name}}, su presupuesto para el {{vehicle.name}} en {{dealership.name}} está listo: {{estimate.amount}}. Revíselo y apruébelo aquí: {{links.estimate}}'),
('ro_estimate_approval','email','en','service','ro_estimate_approval','Estimate for approval', 'Your estimate from {{dealership.name}}: {{estimate.amount}}',
 E'Hi {{customer.first_name}},\n\nYour estimate for the {{vehicle.name}} (repair order {{ro.number}}) is ready: {{estimate.amount}}.\n\nSee each job and approve the ones you want here: {{links.estimate}}\n\nQuestions? Call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
('ro_estimate_approval','email','es','service','ro_estimate_approval','Presupuesto para aprobar', 'Su presupuesto de {{dealership.name}}: {{estimate.amount}}',
 E'Hola {{customer.first_name}},\n\nSu presupuesto para el {{vehicle.name}} (orden {{ro.number}}) está listo: {{estimate.amount}}.\n\nVea cada trabajo y apruebe los que desee aquí: {{links.estimate}}\n\n¿Preguntas? Llámenos al {{dealership.phone}}.\n\n{{dealership.name}}'),
('vehicle_ready','sms','en','service','vehicle_ready','Vehicle ready', NULL,
 'Hi {{customer.first_name}}, your {{vehicle.name}} is ready at {{dealership.name}}. Total due: {{ro.balance}}. Questions? Call {{dealership.phone}}.'),
('vehicle_ready','sms','es','service','vehicle_ready','Vehículo listo', NULL,
 'Hola {{customer.first_name}}, su {{vehicle.name}} está listo en {{dealership.name}}. Total a pagar: {{ro.balance}}. ¿Preguntas? Llame al {{dealership.phone}}.'),
('vehicle_ready','email','en','service','vehicle_ready','Vehicle ready', 'Your {{vehicle.name}} is ready',
 E'Hi {{customer.first_name}},\n\nYour {{vehicle.name}} is ready to pick up at {{dealership.name}} (repair order {{ro.number}}).\n\nTotal due: {{ro.balance}}\n\nQuestions? Call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
('vehicle_ready','email','es','service','vehicle_ready','Vehículo listo', 'Su {{vehicle.name}} está listo',
 E'Hola {{customer.first_name}},\n\nSu {{vehicle.name}} está listo para recoger en {{dealership.name}} (orden {{ro.number}}).\n\nTotal a pagar: {{ro.balance}}\n\n¿Preguntas? Llámenos al {{dealership.phone}}.\n\n{{dealership.name}}'),
('maintenance_reminder','sms','en','service','maintenance_reminder','Maintenance reminder (book online)', NULL,
 'Hi {{customer.first_name}}, it''s time for service on your {{vehicle.name}} at {{dealership.name}}. Book a time: {{links.book}}'),
('maintenance_reminder','sms','es','service','maintenance_reminder','Recordatorio de mantenimiento (en línea)', NULL,
 'Hola {{customer.first_name}}, ya toca el servicio de su {{vehicle.name}} en {{dealership.name}}. Reserve una hora: {{links.book}}'),
('maintenance_reminder','email','en','service','maintenance_reminder','Maintenance reminder (book online)', 'Time for service on your {{vehicle.name}}',
 E'Hi {{customer.first_name}},\n\nIt''s been a while since your {{vehicle.name}} was in at {{dealership.name}}, and it''s time for its next service.\n\nBook a time that suits you: {{links.book}}\nOr call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
('maintenance_reminder','email','es','service','maintenance_reminder','Recordatorio de mantenimiento (en línea)', 'Ya toca el servicio de su {{vehicle.name}}',
 E'Hola {{customer.first_name}},\n\nYa pasó un tiempo desde que su {{vehicle.name}} vino a {{dealership.name}}, y le toca su próximo servicio.\n\nReserve la hora que le convenga: {{links.book}}\nO llámenos al {{dealership.phone}}.\n\n{{dealership.name}}'),
('maintenance_reminder_call','sms','en','service','maintenance_reminder','Maintenance reminder (call)', NULL,
 'Hi {{customer.first_name}}, it''s time for service on your {{vehicle.name}} at {{dealership.name}}. Call {{dealership.phone}} to book a time.'),
('maintenance_reminder_call','sms','es','service','maintenance_reminder','Recordatorio de mantenimiento (llamar)', NULL,
 'Hola {{customer.first_name}}, ya toca el servicio de su {{vehicle.name}} en {{dealership.name}}. Llame al {{dealership.phone}} para reservar.'),
('maintenance_reminder_call','email','en','service','maintenance_reminder','Maintenance reminder (call)', 'Time for service on your {{vehicle.name}}',
 E'Hi {{customer.first_name}},\n\nIt''s been a while since your {{vehicle.name}} was in at {{dealership.name}}, and it''s time for its next service.\n\nCall us at {{dealership.phone}} to book a time.\n\n{{dealership.name}}'),
('maintenance_reminder_call','email','es','service','maintenance_reminder','Recordatorio de mantenimiento (llamar)', 'Ya toca el servicio de su {{vehicle.name}}',
 E'Hola {{customer.first_name}},\n\nYa pasó un tiempo desde que su {{vehicle.name}} vino a {{dealership.name}}, y le toca su próximo servicio.\n\nLlámenos al {{dealership.phone}} para reservar.\n\n{{dealership.name}}')
-- the first schema seeded placeholder copies of some of these (with values nothing fills in): these replace them
ON CONFLICT (code, channel, locale) WHERE dealership_id IS NULL
  DO UPDATE SET name = EXCLUDED.name, subject = EXCLUDED.subject, body_text = EXCLUDED.body_text, category = EXCLUDED.category, purpose = EXCLUDED.purpose;

-- migrate:down
DELETE FROM comm.message_template WHERE dealership_id IS NULL AND code IN ('ro_estimate_approval', 'vehicle_ready', 'maintenance_reminder', 'maintenance_reminder_call');
DROP FUNCTION service.dealerships_with_due_reminders();
DROP FUNCTION service.ro_dealership(uuid);
DROP INDEX service.ix_service_reminder_vehicle;
DROP INDEX service.ix_service_reminder_due;
UPDATE comm.settings SET auto_notices = array(SELECT unnest(auto_notices) EXCEPT SELECT unnest('{vehicle_ready.sms,vehicle_ready.email,maintenance_reminder.sms,maintenance_reminder.email}'::text[]));
ALTER TABLE comm.settings DROP COLUMN maintenance_reminder_months, DROP CONSTRAINT settings_auto_notices_check;
ALTER TABLE comm.settings
  ALTER COLUMN auto_notices SET DEFAULT '{payment_receipt.sms,payment_receipt.email,payment_reminder.sms,payment_reminder.email,past_due_notice.sms,past_due_notice.email,appointment_confirmation.sms,appointment_confirmation.email,appointment_reminder.sms,appointment_reminder.email}',
  ADD CONSTRAINT settings_auto_notices_check CHECK (auto_notices <@ ARRAY['payment_receipt.sms','payment_receipt.email',
    'payment_reminder.sms','payment_reminder.email','past_due_notice.sms','past_due_notice.email',
    'appointment_confirmation.sms','appointment_confirmation.email','appointment_reminder.sms','appointment_reminder.email']);
UPDATE service.repair_order SET authorization_method = 'in_person' WHERE authorization_method = 'online';
ALTER TABLE service.repair_order DROP COLUMN authorized_by_name, DROP CONSTRAINT repair_order_authorization_method_check,
  ADD CONSTRAINT repair_order_authorization_method_check
    CHECK (authorization_method IN ('signature','text','email','phone_recorded','in_person'));
