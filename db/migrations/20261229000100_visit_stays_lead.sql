-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- A showroom visit without a signed deal no longer makes a customer: they stay a lead. Sales customer = signed a deal
-- (contracted, funded or finalized); service customer = an RO that isn't voided.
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
        OR EXISTS (SELECT 1 FROM sales.lead l WHERE l.customer_id = c.id AND l.status IN ('shown', 'sold'))
        OR EXISTS (SELECT 1 FROM service.repair_order ro WHERE ro.customer_id = c.id AND ro.status <> 'voided')) AS is_customer,
       l.id AS lead_id, l.status AS lead_status, l.source AS lead_source, l.appointment_at, l.received_at AS lead_received_at,
       (SELECT string_agg(concat_ws(' ', v.model_year, v.make, v.model), ', ' ORDER BY li.created_at DESC)
          FROM sales.lead_interest li JOIN sales.inventory_unit iu ON iu.id = li.inventory_unit_id JOIN master.vehicle v ON v.id = iu.vehicle_id
         WHERE li.lead_id = l.id) AS interested_in,
       CASE WHEN (EXISTS (SELECT 1 FROM sales.deal d WHERE c.id IN (d.buyer_id, d.co_buyer_id) AND d.status IN ('contracted', 'funded', 'finalized'))
                 OR EXISTS (SELECT 1 FROM sales.lead l WHERE l.customer_id = c.id AND l.status IN ('shown', 'sold')))
                 THEN CASE WHEN EXISTS (SELECT 1 FROM service.repair_order ro WHERE ro.customer_id = c.id AND ro.status <> 'voided') THEN 'both' ELSE 'sales' END
            WHEN EXISTS (SELECT 1 FROM service.repair_order ro WHERE ro.customer_id = c.id AND ro.status <> 'voided') THEN 'service' END AS customer_kind
  FROM master.customer c
  LEFT JOIN LATERAL (SELECT l.id, l.status, l.source, l.appointment_at, l.received_at FROM sales.lead l WHERE l.customer_id = c.id AND l.status <> 'duplicate'
                      ORDER BY l.received_at DESC LIMIT 1) l ON true
 WHERE c.merged_into_id IS NULL;
