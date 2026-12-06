-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Vehicle photos. The image files live in the app's storage (a Docker volume by default), named by
-- photo id; this table holds their order and size. sort_order 0 is the main photo.

CREATE TABLE sales.inventory_photo (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    inventory_unit_id UUID NOT NULL REFERENCES sales.inventory_unit(id) ON DELETE CASCADE,
    sort_order      INTEGER NOT NULL,
    width           INTEGER NOT NULL,          -- of the large version
    height          INTEGER NOT NULL,
    bytes           INTEGER NOT NULL,          -- large + thumbnail, for storage totals
    uploaded_by     UUID REFERENCES platform.app_user(id),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ix_inventory_photo_unit ON sales.inventory_photo(inventory_unit_id, sort_order);

ALTER TABLE sales.inventory_photo ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON sales.inventory_photo
  USING (EXISTS (SELECT 1 FROM sales.inventory_unit p WHERE p.id = inventory_unit_id));
GRANT SELECT, INSERT, UPDATE, DELETE ON sales.inventory_photo TO dmsamurai_app;

-- inventory_unit.photos_count follows the photos (listing sites and the inventory list use it)
CREATE FUNCTION sales.sync_photos_count() RETURNS trigger
  LANGUAGE plpgsql
AS $$
DECLARE unit uuid := COALESCE(NEW.inventory_unit_id, OLD.inventory_unit_id);
BEGIN
  UPDATE sales.inventory_unit
     SET photos_count = (SELECT count(*) FROM sales.inventory_photo WHERE inventory_unit_id = unit)
   WHERE id = unit;
  RETURN NULL;
END $$;
CREATE TRIGGER trg_photos_count AFTER INSERT OR DELETE ON sales.inventory_photo
  FOR EACH ROW EXECUTE FUNCTION sales.sync_photos_count();
UPDATE sales.inventory_unit SET photos_count = 0;   -- no photos exist yet

-- the list shows each car's main photo (new column at the end: CREATE OR REPLACE keeps the rest)
CREATE OR REPLACE VIEW sales.v_inventory_list WITH (security_invoker = true) AS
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
                   WHEN 'in_recon' THEN 'warning' WHEN 'hold' THEN 'warning' ELSE 'neutral' END AS status_tone,
       (SELECT p.id FROM sales.inventory_photo p WHERE p.inventory_unit_id = u.id
         ORDER BY p.sort_order LIMIT 1) AS main_photo_id
  FROM u;

-- migrate:down
-- back to the views of 20261205000500_inventory.sql (without main_photo_id)
DROP VIEW sales.v_inventory_kpis;
DROP VIEW sales.v_inventory_list;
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

DROP TRIGGER trg_photos_count ON sales.inventory_photo;
DROP FUNCTION sales.sync_photos_count();
DROP TABLE sales.inventory_photo;
