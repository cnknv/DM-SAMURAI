-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Customers and the deal desk (build step 3, first part: cash and outside-finance deals).

-- a car can be on one open deal at a time
CREATE UNIQUE INDEX ux_deal_open_unit ON sales.deal(inventory_unit_id) WHERE status NOT IN ('cancelled', 'unwound');

-- Customer search & list: name, primary phone/email, home city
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

-- Deal list: one row per deal with the car and the buyer
CREATE VIEW sales.v_deal_list WITH (security_invoker = true) AS
SELECT d.id, d.dealership_id, d.deal_number, d.deal_type, d.status, d.contract_date, d.created_at, d.finalized_at,
       d.selling_price, d.discount, d.front_gross, d.back_gross, d.amount_financed,
       iu.id AS inventory_unit_id, iu.stock_number, v.vin, v.model_year, v.make, v.model, v.trim,
       c.id AS buyer_id, c.customer_number,
       CASE WHEN c.customer_type = 'business' THEN c.business_name ELSE concat_ws(' ', c.first_name, c.last_name) END AS buyer_name,
       concat_ws(' ', s.first_name, s.last_name) AS salesperson
  FROM sales.deal d
  JOIN sales.inventory_unit iu ON iu.id = d.inventory_unit_id
  JOIN master.vehicle v ON v.id = iu.vehicle_id
  JOIN master.customer c ON c.id = d.buyer_id
  LEFT JOIN platform.app_user s ON s.id = d.salesperson_id;

-- migrate:down
DROP VIEW sales.v_deal_list;
DROP VIEW master.v_customer_list;
DROP INDEX sales.ux_deal_open_unit;
