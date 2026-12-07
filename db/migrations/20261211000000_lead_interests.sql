-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- A lead can be interested in several cars, and a car can have several interested leads.
-- Replaces sales.lead.inventory_unit_id (one car per lead); its values move here.
CREATE TABLE sales.lead_interest (
    lead_id           UUID NOT NULL REFERENCES sales.lead(id) ON DELETE CASCADE,
    inventory_unit_id UUID NOT NULL REFERENCES sales.inventory_unit(id) ON DELETE CASCADE,
    dealership_id     UUID NOT NULL REFERENCES platform.dealership(id),
    added_by          UUID REFERENCES platform.app_user(id),
    created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (lead_id, inventory_unit_id)
);
CREATE INDEX ix_lead_interest_unit ON sales.lead_interest(inventory_unit_id);

ALTER TABLE sales.lead_interest ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON sales.lead_interest
  USING (dealership_id = platform.current_dealership_id()) WITH CHECK (dealership_id = platform.current_dealership_id());
GRANT SELECT, INSERT, UPDATE, DELETE ON sales.lead_interest TO dmsamurai_app;

INSERT INTO sales.lead_interest (lead_id, inventory_unit_id, dealership_id, added_by, created_at)
SELECT id, inventory_unit_id, dealership_id, assigned_user_id, received_at FROM sales.lead WHERE inventory_unit_id IS NOT NULL;

-- interested_in: every car on the person's latest lead, newest first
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
       (SELECT string_agg(concat_ws(' ', v.model_year, v.make, v.model), ', ' ORDER BY li.created_at DESC)
          FROM sales.lead_interest li JOIN sales.inventory_unit iu ON iu.id = li.inventory_unit_id JOIN master.vehicle v ON v.id = iu.vehicle_id
         WHERE li.lead_id = l.id) AS interested_in
  FROM master.customer c
  LEFT JOIN LATERAL (SELECT l.id, l.status, l.source, l.appointment_at, l.received_at FROM sales.lead l WHERE l.customer_id = c.id AND l.status <> 'duplicate'
                      ORDER BY l.received_at DESC LIMIT 1) l ON true
 WHERE c.merged_into_id IS NULL;

ALTER TABLE sales.lead DROP COLUMN inventory_unit_id;

-- migrate:down
ALTER TABLE sales.lead ADD COLUMN inventory_unit_id UUID REFERENCES sales.inventory_unit(id);
UPDATE sales.lead l SET inventory_unit_id = (SELECT li.inventory_unit_id FROM sales.lead_interest li WHERE li.lead_id = l.id
                                              ORDER BY li.created_at LIMIT 1);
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
DROP TABLE sales.lead_interest;
