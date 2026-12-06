-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Inventory (build step 2): stock-number counter, automatic price history, and the views behind
-- the inventory screen. The *_tone columns map to design-system badge colors
-- (neutral, success, warning, danger, info), so every screen colors aging the same way.

-- Gap-free running numbers per rooftop (stock #, later deal #, RO #). The row lock is held until
-- the transaction ends, and a rollback gives the number back.
CREATE TABLE platform.document_counter (
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    doc_type        TEXT NOT NULL,
    next_value      BIGINT NOT NULL,
    PRIMARY KEY (dealership_id, doc_type)
);
ALTER TABLE platform.document_counter ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON platform.document_counter
  USING (dealership_id = platform.current_dealership_id())
  WITH CHECK (dealership_id = platform.current_dealership_id());
GRANT SELECT, INSERT, UPDATE ON platform.document_counter TO dmsamurai_app;

-- next number for the current rooftop; numbering starts at 1001
CREATE FUNCTION platform.next_document_number(p_doc_type text) RETURNS bigint
  LANGUAGE sql
AS $$
  INSERT INTO platform.document_counter AS c (dealership_id, doc_type, next_value)
  VALUES (platform.current_dealership_id(), p_doc_type, 1002)
  ON CONFLICT (dealership_id, doc_type) DO UPDATE SET next_value = c.next_value + 1
  RETURNING next_value - 1
$$;

-- Every list-price change is kept, with who made it (the API sets app.user_id per request).
CREATE FUNCTION sales.log_list_price() RETURNS trigger
  LANGUAGE plpgsql
AS $$
BEGIN
  IF NEW.list_price IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.list_price IS DISTINCT FROM OLD.list_price) THEN
    INSERT INTO sales.inventory_price_history (inventory_unit_id, list_price, changed_by)
    VALUES (NEW.id, NEW.list_price, NULLIF(current_setting('app.user_id', true), '')::uuid);
  END IF;
  RETURN NULL;
END $$;
CREATE TRIGGER trg_list_price_history AFTER INSERT OR UPDATE OF list_price ON sales.inventory_unit
  FOR EACH ROW EXECUTE FUNCTION sales.log_list_price();

-- Inventory screen: one row per unit. Age counts from arrival (or purchase, while in transit).
CREATE VIEW sales.v_inventory_list WITH (security_invoker = true) AS
WITH u AS (
  SELECT iu.*, v.vin, v.model_year, v.make, v.model, v.trim, v.exterior_color, v.title_brand,
         a.source AS acquisition_source, a.purchase_date,
         iu.base_cost + iu.pack + COALESCE(c.added, 0) AS total_cost,
         COALESCE(iu.sold_date, CURRENT_DATE)
           - COALESCE(iu.received_date, a.purchase_date, iu.created_at::date) AS days_in_stock
    FROM sales.inventory_unit iu
    JOIN master.vehicle v ON v.id = iu.vehicle_id
    LEFT JOIN sales.vehicle_acquisition a ON a.id = iu.acquisition_id
    LEFT JOIN (SELECT inventory_unit_id, SUM(amount) AS added
                 FROM sales.inventory_cost_entry GROUP BY 1) c ON c.inventory_unit_id = iu.id
)
SELECT id, dealership_id, stock_number, status, sale_class, lot_location, vin, model_year, make, model, trim,
       exterior_color, title_brand, odometer_in, received_date, purchase_date, acquisition_source,
       list_price, min_price, photos_count, buyers_guide_type, buyers_guide_printed_at, sold_date,
       total_cost, list_price - total_cost AS potential_gross, days_in_stock,
       status IN ('in_transit', 'in_recon', 'available', 'hold', 'pending_sale') AS in_stock,
       CASE WHEN status NOT IN ('in_transit', 'in_recon', 'available', 'hold', 'pending_sale') THEN 'neutral'
            WHEN days_in_stock >= 60 THEN 'danger'
            WHEN days_in_stock >= 30 THEN 'warning'
            ELSE 'neutral' END AS age_tone,
       CASE status WHEN 'available' THEN 'success' WHEN 'in_transit' THEN 'info' WHEN 'pending_sale' THEN 'info'
                   WHEN 'in_recon' THEN 'warning' WHEN 'hold' THEN 'warning' ELSE 'neutral' END AS status_tone
  FROM u;

-- Inventory KPI tiles for the current rooftop
CREATE VIEW sales.v_inventory_kpis WITH (security_invoker = true) AS
SELECT dealership_id,
       count(*) FILTER (WHERE in_stock)                                AS in_stock,
       count(*) FILTER (WHERE in_stock AND days_in_stock >= 60)        AS over_60_days,
       count(*) FILTER (WHERE status = 'in_transit')                   AS in_transit,
       count(*) FILTER (WHERE status = 'in_recon')                     AS in_recon,
       COALESCE(sum(total_cost) FILTER (WHERE in_stock), 0)            AS stock_cost,
       round(avg(days_in_stock) FILTER (WHERE in_stock))::int          AS avg_days,
       count(*) FILTER (WHERE status IN ('sold', 'wholesaled') AND sold_date > CURRENT_DATE - 30) AS sold_30_days
  FROM sales.v_inventory_list
 GROUP BY dealership_id;

-- migrate:down
DROP VIEW sales.v_inventory_kpis;
DROP VIEW sales.v_inventory_list;
DROP TRIGGER trg_list_price_history ON sales.inventory_unit;
DROP FUNCTION sales.log_list_price();
DROP FUNCTION platform.next_document_number(text);
DROP TABLE platform.document_counter;
