-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Leads vs customers. A person is one master.customer row either way; what they are is derived:
-- a customer signed or bought (deal contracted, funded or finalized) or came in for a showroom visit
-- (a lead marked shown); everyone else is a lead.
ALTER TABLE sales.lead ADD COLUMN appointment_at TIMESTAMPTZ;  -- the scheduled showroom visit

CREATE INDEX ix_lead_customer ON sales.lead(customer_id, received_at DESC);

-- same columns as before, then the new ones (CREATE OR REPLACE VIEW may only append)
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
        OR EXISTS (SELECT 1 FROM sales.lead l WHERE l.customer_id = c.id AND l.status IN ('shown', 'sold'))) AS is_customer,
       l.id AS lead_id, l.status AS lead_status, l.source AS lead_source, l.appointment_at, l.received_at AS lead_received_at,
       (SELECT concat_ws(' ', v.model_year, v.make, v.model) FROM sales.inventory_unit iu JOIN master.vehicle v ON v.id = iu.vehicle_id
         WHERE iu.id = l.inventory_unit_id) AS interested_in
  FROM master.customer c
  LEFT JOIN LATERAL (SELECT * FROM sales.lead l WHERE l.customer_id = c.id AND l.status <> 'duplicate'
                      ORDER BY l.received_at DESC LIMIT 1) l ON true
 WHERE c.merged_into_id IS NULL;

-- migrate:down
DROP VIEW master.v_customer_list;
CREATE VIEW master.v_customer_list WITH (security_invoker = true) AS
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
       c.do_not_contact, c.created_at
  FROM master.customer c
 WHERE c.merged_into_id IS NULL;
DROP INDEX sales.ix_lead_customer;
ALTER TABLE sales.lead DROP COLUMN appointment_at;
