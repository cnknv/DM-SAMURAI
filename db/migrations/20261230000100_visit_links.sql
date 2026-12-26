-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Showroom visit texts and emails carry the customer's link to change or cancel the visit (/visit/<token>), like the
-- service appointment ones. Only the shared default templates change; a dealer's own copy is left alone.

-- The public visit link names only the lead; this finds its rooftop, nothing more.
CREATE FUNCTION sales.lead_dealership(p_id uuid) RETURNS uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT dealership_id FROM sales.lead WHERE id = p_id $$;
REVOKE EXECUTE ON FUNCTION sales.lead_dealership(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION sales.lead_dealership(uuid) TO dmsamurai_app;

-- The times a customer may move their visit to on a day (rooftop wall clock), every 30 minutes, future only: within
-- the shop hours when the rooftop has set them, otherwise 9:00 to 18:00 Monday to Saturday.
-- shortcut: the showroom has no hours of its own; add showroom hours if they differ from the shop's.
CREATE FUNCTION sales.visit_times(p_day date) RETURNS SETOF timestamp
  LANGUAGE sql STABLE SET search_path = pg_catalog
  AS $$
  WITH tz AS (SELECT timezone FROM platform.dealership WHERE id = platform.current_dealership_id()),
  h AS (SELECT opens, closes FROM service.shop_hours WHERE weekday = extract(isodow FROM p_day)
        UNION ALL
        SELECT time '09:00', time '18:00' WHERE extract(isodow FROM p_day) < 7 AND NOT EXISTS (SELECT 1 FROM service.shop_hours))
  SELECT t FROM h, tz, generate_series(p_day + h.opens, p_day + h.closes - interval '30 minutes', interval '30 minutes') t
   WHERE t AT TIME ZONE tz.timezone > now()
   ORDER BY t
  $$;
GRANT EXECUTE ON FUNCTION sales.visit_times(date) TO dmsamurai_app;

UPDATE comm.message_template t SET body_text = v.body FROM (VALUES
 ('visit_confirmation', 'sms', 'en', 'Hi {{customer.first_name}}, your visit to {{dealership.name}} is set for {{appointment.date}} at {{appointment.time}}. Change or cancel: {{links.appointment}}'),
 ('visit_confirmation', 'sms', 'es', 'Hola {{customer.first_name}}, su visita a {{dealership.name}} es el {{appointment.date}} a las {{appointment.time}}. Cambiar o cancelar: {{links.appointment}}'),
 ('visit_confirmation', 'email', 'en', E'Hi {{customer.first_name}},\n\nYour visit to {{dealership.name}} is set for {{appointment.date}} at {{appointment.time}}. We look forward to seeing you.\n\nNeed to change or cancel it? {{links.appointment}}\nOr call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
 ('visit_confirmation', 'email', 'es', E'Hola {{customer.first_name}},\n\nSu visita a {{dealership.name}} es el {{appointment.date}} a las {{appointment.time}}. Le esperamos.\n\n¿Necesita cambiarla o cancelarla? {{links.appointment}}\nO llámenos al {{dealership.phone}}.\n\n{{dealership.name}}'),
 ('visit_reminder', 'sms', 'en', 'Hi {{customer.first_name}}, a reminder of your visit to {{dealership.name}} on {{appointment.date}} at {{appointment.time}}. Change or cancel: {{links.appointment}}'),
 ('visit_reminder', 'sms', 'es', 'Hola {{customer.first_name}}, le recordamos su visita a {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}. Cambiar o cancelar: {{links.appointment}}'),
 ('visit_reminder', 'email', 'en', E'Hi {{customer.first_name}},\n\nA reminder of your visit to {{dealership.name}} on {{appointment.date}} at {{appointment.time}}.\n\nNeed to change or cancel it? {{links.appointment}}\nOr call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
 ('visit_reminder', 'email', 'es', E'Hola {{customer.first_name}},\n\nLe recordamos su visita a {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}.\n\n¿Necesita cambiarla o cancelarla? {{links.appointment}}\nO llámenos al {{dealership.phone}}.\n\n{{dealership.name}}')
) AS v(code, channel, locale, body)
WHERE t.dealership_id IS NULL AND t.code = v.code AND t.channel = v.channel AND t.locale = v.locale;

-- migrate:down
UPDATE comm.message_template t SET body_text = v.body FROM (VALUES
 ('visit_confirmation', 'sms', 'en', 'Hi {{customer.first_name}}, your visit to {{dealership.name}} is set for {{appointment.date}} at {{appointment.time}}. Need to change it? Call {{dealership.phone}}.'),
 ('visit_confirmation', 'sms', 'es', 'Hola {{customer.first_name}}, su visita a {{dealership.name}} es el {{appointment.date}} a las {{appointment.time}}. ¿Necesita cambiarla? Llame al {{dealership.phone}}.'),
 ('visit_confirmation', 'email', 'en', E'Hi {{customer.first_name}},\n\nYour visit to {{dealership.name}} is set for {{appointment.date}} at {{appointment.time}}. We look forward to seeing you.\n\nNeed to change it? Call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
 ('visit_confirmation', 'email', 'es', E'Hola {{customer.first_name}},\n\nSu visita a {{dealership.name}} es el {{appointment.date}} a las {{appointment.time}}. Le esperamos.\n\n¿Necesita cambiarla? Llámenos al {{dealership.phone}}.\n\n{{dealership.name}}'),
 ('visit_reminder', 'sms', 'en', 'Hi {{customer.first_name}}, a reminder of your visit to {{dealership.name}} on {{appointment.date}} at {{appointment.time}}. Need to change it? Call {{dealership.phone}}.'),
 ('visit_reminder', 'sms', 'es', 'Hola {{customer.first_name}}, le recordamos su visita a {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}. ¿Necesita cambiarla? Llame al {{dealership.phone}}.'),
 ('visit_reminder', 'email', 'en', E'Hi {{customer.first_name}},\n\nA reminder of your visit to {{dealership.name}} on {{appointment.date}} at {{appointment.time}}.\n\nNeed to change it? Call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
 ('visit_reminder', 'email', 'es', E'Hola {{customer.first_name}},\n\nLe recordamos su visita a {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}.\n\n¿Necesita cambiarla? Llámenos al {{dealership.phone}}.\n\n{{dealership.name}}')
) AS v(code, channel, locale, body)
WHERE t.dealership_id IS NULL AND t.code = v.code AND t.channel = v.channel AND t.locale = v.locale;
DROP FUNCTION sales.visit_times(date);
DROP FUNCTION sales.lead_dealership(uuid);
