-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Service appointments: the shop's weekly hours, each technician's weekly hours, and online booking.
-- An appointment takes one technician for its estimated hours (1 when not given). A time is free when a technician
-- who works the whole of it has nothing else booked then (appointments booked with no technician count against
-- everyone). Customers booking online may not know their VIN, so an appointment can carry a description of the car
-- instead; the advisor adds the VIN when the RO is opened.

CREATE TABLE service.shop_hours (
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    weekday         SMALLINT NOT NULL CHECK (weekday BETWEEN 1 AND 7),   -- ISO: 1 = Monday … 7 = Sunday; no row = closed
    opens           TIME NOT NULL,
    closes          TIME NOT NULL CHECK (closes > opens),
    PRIMARY KEY (dealership_id, weekday)
);
CREATE TABLE service.technician_hours (
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    technician_id   UUID NOT NULL REFERENCES platform.app_user(id),
    weekday         SMALLINT NOT NULL CHECK (weekday BETWEEN 1 AND 7),
    starts          TIME NOT NULL,
    ends            TIME NOT NULL CHECK (ends > starts),
    PRIMARY KEY (dealership_id, technician_id, weekday)
);
DO $$ BEGIN
  EXECUTE 'ALTER TABLE service.shop_hours ENABLE ROW LEVEL SECURITY';
  EXECUTE 'CREATE POLICY tenant ON service.shop_hours USING (dealership_id = platform.current_dealership_id()) WITH CHECK (dealership_id = platform.current_dealership_id())';
  EXECUTE 'ALTER TABLE service.technician_hours ENABLE ROW LEVEL SECURITY';
  EXECUTE 'CREATE POLICY tenant ON service.technician_hours USING (dealership_id = platform.current_dealership_id()) WITH CHECK (dealership_id = platform.current_dealership_id())';
END $$;

-- off until the rooftop turns it on: the public page at /book/<rooftop id> takes bookings from anyone
ALTER TABLE platform.dealership ADD COLUMN online_booking BOOLEAN NOT NULL DEFAULT false;

ALTER TABLE service.service_appointment
  ALTER COLUMN vehicle_id DROP NOT NULL,
  ADD COLUMN vehicle_description TEXT,
  ADD COLUMN technician_id UUID REFERENCES platform.app_user(id),
  ADD COLUMN updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  ADD CONSTRAINT service_appointment_vehicle CHECK (vehicle_id IS NOT NULL OR vehicle_description IS NOT NULL);
CREATE INDEX ix_appointment_when ON service.service_appointment (dealership_id, scheduled_at);
CREATE INDEX ix_appointment_customer ON service.service_appointment (customer_id);

-- The free start times on a day (the rooftop's wall clock), every 30 minutes, for a job of p_minutes, and the
-- technicians free for the whole of it. Runs as the caller, so row-level security keeps it to the current rooftop.
CREATE FUNCTION service.free_slots(p_day date, p_minutes int, p_skip uuid DEFAULT NULL)
  RETURNS TABLE (starts_at timestamp, technician_ids uuid[])
  LANGUAGE sql STABLE SET search_path = pg_catalog
  AS $$
  WITH tz AS (SELECT timezone FROM platform.dealership WHERE id = platform.current_dealership_id()),
  slot AS (
    SELECT gs AS local_start, gs + make_interval(mins => p_minutes) AS local_end
      FROM service.shop_hours h,
           generate_series(p_day + h.opens, p_day + h.closes - make_interval(mins => p_minutes), interval '30 minutes') gs
     WHERE h.weekday = extract(isodow FROM p_day)),
  booked AS (
    SELECT a.technician_id, tstzrange(a.scheduled_at, a.scheduled_at + coalesce(a.estimated_hours, 1) * interval '1 hour') AS span
      FROM service.service_appointment a
     WHERE a.status IN ('scheduled', 'confirmed', 'arrived') AND a.id IS DISTINCT FROM p_skip
       AND a.scheduled_at < (p_day + 2) AT TIME ZONE (SELECT timezone FROM tz)
       AND a.scheduled_at > (p_day - 2) AT TIME ZONE (SELECT timezone FROM tz))
  SELECT s.local_start, f.ids
    FROM slot s, tz,
         LATERAL (SELECT tstzrange(s.local_start AT TIME ZONE tz.timezone, s.local_end AT TIME ZONE tz.timezone) AS span) r,
         LATERAL (SELECT coalesce(array_agg(th.technician_id ORDER BY u.first_name, u.last_name), '{}') AS ids
                    FROM service.technician_hours th JOIN platform.app_user u ON u.id = th.technician_id AND u.is_active
                   WHERE th.weekday = extract(isodow FROM p_day)
                     AND th.starts <= s.local_start::time AND th.ends >= s.local_end::time AND s.local_end::date = p_day
                     AND EXISTS (SELECT 1 FROM platform.user_role ur JOIN platform.role ro ON ro.id = ur.role_id
                                  WHERE ur.user_id = th.technician_id AND ur.dealership_id = th.dealership_id AND ro.code = 'technician')
                     AND NOT EXISTS (SELECT 1 FROM booked b WHERE b.technician_id = th.technician_id AND b.span && r.span)) f
   WHERE s.local_start AT TIME ZONE tz.timezone > now()
     AND cardinality(f.ids) > (SELECT count(*) FROM booked b WHERE b.technician_id IS NULL AND b.span && r.span)
   ORDER BY s.local_start
  $$;
GRANT EXECUTE ON FUNCTION service.free_slots(date, int, uuid) TO dmsamurai_app;

-- The customer's link (/appointment/<token>) names only the appointment; this finds its rooftop, nothing more.
CREATE FUNCTION service.appointment_dealership(p_id uuid) RETURNS uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT dealership_id FROM service.service_appointment WHERE id = p_id $$;
REVOKE EXECUTE ON FUNCTION service.appointment_dealership(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION service.appointment_dealership(uuid) TO dmsamurai_app;

-- The public booking page names the rooftop; this says whether it takes online bookings, nothing more.
CREATE FUNCTION service.books_online(p_id uuid) RETURNS boolean
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT coalesce((SELECT online_booking AND has_service AND is_active FROM platform.dealership WHERE id = p_id), false) $$;
REVOKE EXECUTE ON FUNCTION service.books_online(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION service.books_online(uuid) TO dmsamurai_app;

-- the worker's hourly reminder run: showroom visits and now service appointments
CREATE OR REPLACE FUNCTION sales.dealerships_with_upcoming_visits() RETURNS SETOF uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT dealership_id FROM sales.lead
         WHERE status = 'appointment' AND appointment_at > now() AND appointment_at <= now() + interval '49 hours'
        UNION
        SELECT dealership_id FROM service.service_appointment
         WHERE status IN ('scheduled', 'confirmed') AND scheduled_at > now() AND scheduled_at <= now() + interval '49 hours' $$;

-- Service appointment texts and emails, with the customer's link to change or cancel
INSERT INTO comm.message_template (code, channel, locale, category, purpose, name, subject, body_text) VALUES
('service_appt_confirmation','sms','en','service','appointment_confirmation','Service appointment confirmation', NULL,
 'Hi {{customer.first_name}}, your {{vehicle.name}} is booked at {{dealership.name}} on {{appointment.date}} at {{appointment.time}}. Change or cancel: {{links.appointment}}'),
('service_appt_confirmation','sms','es','service','appointment_confirmation','Confirmación de cita de servicio', NULL,
 'Hola {{customer.first_name}}, su {{vehicle.name}} tiene cita en {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}. Cambiar o cancelar: {{links.appointment}}'),
('service_appt_confirmation','email','en','service','appointment_confirmation','Service appointment confirmation', 'Your service appointment at {{dealership.name}}: {{appointment.date}} at {{appointment.time}}',
 E'Hi {{customer.first_name}},\n\nYour {{vehicle.name}} is booked at {{dealership.name}} on {{appointment.date}} at {{appointment.time}}.\n\nNeed to change or cancel it? {{links.appointment}}\nOr call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
('service_appt_confirmation','email','es','service','appointment_confirmation','Confirmación de cita de servicio', 'Su cita de servicio en {{dealership.name}}: {{appointment.date}} a las {{appointment.time}}',
 E'Hola {{customer.first_name}},\n\nSu {{vehicle.name}} tiene cita en {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}.\n\n¿Necesita cambiarla o cancelarla? {{links.appointment}}\nO llámenos al {{dealership.phone}}.\n\n{{dealership.name}}'),
('service_appt_reminder','sms','en','service','appointment_reminder','Service appointment reminder', NULL,
 'Hi {{customer.first_name}}, a reminder: your {{vehicle.name}} is booked at {{dealership.name}} on {{appointment.date}} at {{appointment.time}}. Change or cancel: {{links.appointment}}'),
('service_appt_reminder','sms','es','service','appointment_reminder','Recordatorio de cita de servicio', NULL,
 'Hola {{customer.first_name}}, le recordamos: su {{vehicle.name}} tiene cita en {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}. Cambiar o cancelar: {{links.appointment}}'),
('service_appt_reminder','email','en','service','appointment_reminder','Service appointment reminder', 'Reminder: your service appointment on {{appointment.date}}',
 E'Hi {{customer.first_name}},\n\nA reminder: your {{vehicle.name}} is booked at {{dealership.name}} on {{appointment.date}} at {{appointment.time}}.\n\nNeed to change or cancel it? {{links.appointment}}\nOr call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
('service_appt_reminder','email','es','service','appointment_reminder','Recordatorio de cita de servicio', 'Recordatorio: su cita de servicio el {{appointment.date}}',
 E'Hola {{customer.first_name}},\n\nLe recordamos: su {{vehicle.name}} tiene cita en {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}.\n\n¿Necesita cambiarla o cancelarla? {{links.appointment}}\nO llámenos al {{dealership.phone}}.\n\n{{dealership.name}}'),
('service_appt_cancelled','sms','en','service','appointment_confirmation','Service appointment cancelled', NULL,
 'Hi {{customer.first_name}}, your service appointment at {{dealership.name}} on {{appointment.date}} at {{appointment.time}} is cancelled. Book again: {{links.book}}'),
('service_appt_cancelled','sms','es','service','appointment_confirmation','Cita de servicio cancelada', NULL,
 'Hola {{customer.first_name}}, su cita de servicio en {{dealership.name}} el {{appointment.date}} a las {{appointment.time}} está cancelada. Reserve otra: {{links.book}}'),
('service_appt_cancelled','email','en','service','appointment_confirmation','Service appointment cancelled', 'Your service appointment on {{appointment.date}} is cancelled',
 E'Hi {{customer.first_name}},\n\nYour service appointment at {{dealership.name}} on {{appointment.date}} at {{appointment.time}} is cancelled.\n\nBook again any time: {{links.book}}\nOr call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
('service_appt_cancelled','email','es','service','appointment_confirmation','Cita de servicio cancelada', 'Su cita de servicio del {{appointment.date}} está cancelada',
 E'Hola {{customer.first_name}},\n\nSu cita de servicio en {{dealership.name}} el {{appointment.date}} a las {{appointment.time}} está cancelada.\n\nReserve otra cuando quiera: {{links.book}}\nO llámenos al {{dealership.phone}}.\n\n{{dealership.name}}');

-- a booked appointment makes a service customer (a cancelled or missed one doesn't)
CREATE OR REPLACE VIEW master.v_customer_list WITH (security_invoker = true) AS
SELECT c.id, c.dealership_id, c.customer_number, c.customer_type, c.first_name, c.last_name, c.business_name,
       CASE WHEN c.customer_type = 'business' THEN c.business_name
            ELSE concat_ws(' ', c.first_name, c.middle_name, c.last_name, c.suffix) END AS display_name,
       (SELECT value FROM master.customer_contact_point p WHERE p.customer_id = c.id AND p.channel <> 'email'
         ORDER BY p.is_primary DESC, p.id LIMIT 1) AS phone,
       (SELECT value FROM master.customer_contact_point p WHERE p.customer_id = c.id AND p.channel = 'email'
         ORDER BY p.is_primary DESC, p.id LIMIT 1) AS email,
       (SELECT concat_ws(', ', a.city, a.state) FROM master.customer_address a WHERE a.customer_id = c.id
         ORDER BY a.is_primary DESC, a.id LIMIT 1) AS city,
       (SELECT count(*) FROM sales.deal d WHERE d.buyer_id = c.id AND d.status = 'finalized') AS cars_bought,
       c.do_not_contact, c.created_at,
       (EXISTS (SELECT 1 FROM sales.deal d WHERE c.id IN (d.buyer_id, d.co_buyer_id) AND d.status IN ('contracted', 'funded', 'finalized'))
        OR (EXISTS (SELECT 1 FROM service.repair_order ro WHERE ro.customer_id = c.id AND ro.status <> 'voided')
            OR EXISTS (SELECT 1 FROM service.service_appointment a WHERE a.customer_id = c.id AND a.status IN ('scheduled', 'confirmed', 'arrived', 'converted')))) AS is_customer,
       l.id AS lead_id, l.status AS lead_status, l.source AS lead_source, l.appointment_at, l.received_at AS lead_received_at,
       (SELECT string_agg(concat_ws(' ', v.model_year, v.make, v.model), ', ' ORDER BY li.created_at DESC)
          FROM sales.lead_interest li JOIN sales.inventory_unit iu ON iu.id = li.inventory_unit_id JOIN master.vehicle v ON v.id = iu.vehicle_id
         WHERE li.lead_id = l.id) AS interested_in,
       CASE WHEN (EXISTS (SELECT 1 FROM sales.deal d WHERE c.id IN (d.buyer_id, d.co_buyer_id) AND d.status IN ('contracted', 'funded', 'finalized')))
                 THEN CASE WHEN (EXISTS (SELECT 1 FROM service.repair_order ro WHERE ro.customer_id = c.id AND ro.status <> 'voided')
            OR EXISTS (SELECT 1 FROM service.service_appointment a WHERE a.customer_id = c.id AND a.status IN ('scheduled', 'confirmed', 'arrived', 'converted'))) THEN 'both' ELSE 'sales' END
            WHEN (EXISTS (SELECT 1 FROM service.repair_order ro WHERE ro.customer_id = c.id AND ro.status <> 'voided')
            OR EXISTS (SELECT 1 FROM service.service_appointment a WHERE a.customer_id = c.id AND a.status IN ('scheduled', 'confirmed', 'arrived', 'converted'))) THEN 'service' END AS customer_kind
  FROM master.customer c
  LEFT JOIN LATERAL (SELECT l.id, l.status, l.source, l.appointment_at, l.received_at FROM sales.lead l WHERE l.customer_id = c.id AND l.status <> 'duplicate'
                      ORDER BY l.received_at DESC LIMIT 1) l ON true
 WHERE c.merged_into_id IS NULL;

-- migrate:down
CREATE OR REPLACE VIEW master.v_customer_list WITH (security_invoker = true) AS
SELECT c.id, c.dealership_id, c.customer_number, c.customer_type, c.first_name, c.last_name, c.business_name,
       CASE WHEN c.customer_type = 'business' THEN c.business_name
            ELSE concat_ws(' ', c.first_name, c.middle_name, c.last_name, c.suffix) END AS display_name,
       (SELECT value FROM master.customer_contact_point p WHERE p.customer_id = c.id AND p.channel <> 'email'
         ORDER BY p.is_primary DESC, p.id LIMIT 1) AS phone,
       (SELECT value FROM master.customer_contact_point p WHERE p.customer_id = c.id AND p.channel = 'email'
         ORDER BY p.is_primary DESC, p.id LIMIT 1) AS email,
       (SELECT concat_ws(', ', a.city, a.state) FROM master.customer_address a WHERE a.customer_id = c.id
         ORDER BY a.is_primary DESC, a.id LIMIT 1) AS city,
       (SELECT count(*) FROM sales.deal d WHERE d.buyer_id = c.id AND d.status = 'finalized') AS cars_bought,
       c.do_not_contact, c.created_at,
       (EXISTS (SELECT 1 FROM sales.deal d WHERE c.id IN (d.buyer_id, d.co_buyer_id) AND d.status IN ('contracted', 'funded', 'finalized'))
        OR EXISTS (SELECT 1 FROM service.repair_order ro WHERE ro.customer_id = c.id AND ro.status <> 'voided')) AS is_customer,
       l.id AS lead_id, l.status AS lead_status, l.source AS lead_source, l.appointment_at, l.received_at AS lead_received_at,
       (SELECT string_agg(concat_ws(' ', v.model_year, v.make, v.model), ', ' ORDER BY li.created_at DESC)
          FROM sales.lead_interest li JOIN sales.inventory_unit iu ON iu.id = li.inventory_unit_id JOIN master.vehicle v ON v.id = iu.vehicle_id
         WHERE li.lead_id = l.id) AS interested_in,
       CASE WHEN (EXISTS (SELECT 1 FROM sales.deal d WHERE c.id IN (d.buyer_id, d.co_buyer_id) AND d.status IN ('contracted', 'funded', 'finalized')))
                 THEN CASE WHEN EXISTS (SELECT 1 FROM service.repair_order ro WHERE ro.customer_id = c.id AND ro.status <> 'voided') THEN 'both' ELSE 'sales' END
            WHEN EXISTS (SELECT 1 FROM service.repair_order ro WHERE ro.customer_id = c.id AND ro.status <> 'voided') THEN 'service' END AS customer_kind
  FROM master.customer c
  LEFT JOIN LATERAL (SELECT l.id, l.status, l.source, l.appointment_at, l.received_at FROM sales.lead l WHERE l.customer_id = c.id AND l.status <> 'duplicate'
                      ORDER BY l.received_at DESC LIMIT 1) l ON true
 WHERE c.merged_into_id IS NULL;

DELETE FROM comm.message_template WHERE dealership_id IS NULL AND code IN ('service_appt_confirmation', 'service_appt_reminder', 'service_appt_cancelled');
CREATE OR REPLACE FUNCTION sales.dealerships_with_upcoming_visits() RETURNS SETOF uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT DISTINCT dealership_id FROM sales.lead
         WHERE status = 'appointment' AND appointment_at > now() AND appointment_at <= now() + interval '49 hours' $$;
DROP FUNCTION service.books_online(uuid);
DROP FUNCTION service.appointment_dealership(uuid);
DROP FUNCTION service.free_slots(date, int, uuid);
DROP INDEX service.ix_appointment_customer;
DROP INDEX service.ix_appointment_when;
ALTER TABLE service.service_appointment DROP CONSTRAINT service_appointment_vehicle,
  DROP COLUMN updated_at, DROP COLUMN technician_id, DROP COLUMN vehicle_description;
ALTER TABLE platform.dealership DROP COLUMN online_booking;
DROP TABLE service.technician_hours;
DROP TABLE service.shop_hours;
