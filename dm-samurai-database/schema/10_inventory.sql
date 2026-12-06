-- =============================================================================
-- DM Samurai DMS — 10 Inventory: vehicles, stock units, pricing, recon, transfers
-- =============================================================================

-- A physical vehicle, identified by VIN. Exists once no matter how many times
-- it is bought, sold, serviced or traded.
CREATE TABLE inv.vehicle (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  vin              char(17) NOT NULL UNIQUE
                   CHECK (vin ~ '^[A-HJ-NPR-Z0-9]{17}$'),   -- no I, O, Q
  model_year       smallint NOT NULL CHECK (model_year BETWEEN 1950 AND 2100),
  make             text NOT NULL,
  model            text NOT NULL,
  trim             text,
  body_style       text CHECK (body_style IN ('sedan','coupe','hatchback','wagon','suv','crossover','pickup','van','minivan','convertible','chassis','other')),
  cab_style        text,
  drivetrain       text CHECK (drivetrain IN ('FWD','RWD','AWD','4WD')),
  engine           text,
  transmission     text,
  fuel_type        text CHECK (fuel_type IN ('gas','diesel','hybrid','plug_in_hybrid','electric','flex','other')),
  exterior_color   text,
  interior_color   text,
  doors            smallint,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX vehicle_vin_last8_idx ON inv.vehicle (right(vin, 8));
CREATE INDEX vehicle_ymm_idx ON inv.vehicle (make, model, model_year);
COMMENT ON TABLE inv.vehicle IS 'Vehicle master by VIN. Inventory units, trade-ins and customer-owned vehicles all point here.';
COMMENT ON COLUMN inv.vehicle.vin IS '17 characters, uppercase, no I/O/Q. Check-digit validation is left to the application (it differs outside North America).';

-- A stock record: one acquisition of a vehicle by a rooftop.
CREATE TABLE inv.inventory_unit (
  id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id          bigint NOT NULL REFERENCES core.rooftop(id),
  vehicle_id          bigint NOT NULL REFERENCES inv.vehicle(id),
  stock_number        text   NOT NULL,
  condition           text   NOT NULL CHECK (condition IN ('new','used','cpo')),
  status              text   NOT NULL DEFAULT 'available'
                      CHECK (status IN ('ordered','in_transit','in_recon','available','hold','sold','delivered','wholesaled','transferred')),
  acquisition_source  text   NOT NULL CHECK (acquisition_source IN ('factory','trade_in','auction','street_purchase','lease_return','dealer_trade','transfer')),
  acquired_on         date,                     -- purchased / invoiced
  in_stock_on         date,                     -- received on the lot; aging counts from here
  odometer            integer CHECK (odometer >= 0),
  msrp                numeric(12,2) CHECK (msrp >= 0),
  invoice_amount      numeric(12,2) CHECK (invoice_amount >= 0),
  holdback            numeric(12,2) NOT NULL DEFAULT 0 CHECK (holdback >= 0),
  acquisition_cost    numeric(12,2) NOT NULL DEFAULT 0 CHECK (acquisition_cost >= 0),
  list_price          numeric(12,2) CHECK (list_price >= 0),
  internet_price      numeric(12,2) CHECK (internet_price >= 0),
  floorplan_lender_id bigint REFERENCES core.lender(id),
  floorplan_amount    numeric(12,2) CHECK (floorplan_amount >= 0),
  floorplan_paid_on   date,
  lot_location        text,
  key_tag             text,
  is_demo             boolean NOT NULL DEFAULT false,
  sold_on             date,
  notes               text,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),
  UNIQUE (rooftop_id, stock_number),
  CHECK (in_stock_on IS NULL OR acquired_on IS NULL OR in_stock_on >= acquired_on)
);
CREATE INDEX inventory_unit_status_idx ON inv.inventory_unit (rooftop_id, status);
CREATE INDEX inventory_unit_vehicle_idx ON inv.inventory_unit (vehicle_id);
-- A vehicle can only be in active stock at one place at a time.
CREATE UNIQUE INDEX inventory_unit_one_active_uq ON inv.inventory_unit (vehicle_id)
  WHERE status IN ('ordered','in_transit','in_recon','available','hold');
COMMENT ON TABLE inv.inventory_unit IS 'One stock record per acquisition. Cost here is the purchase; recon is added from inv.recon_item. Aging counts from in_stock_on.';

CREATE TABLE inv.unit_option (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  inventory_unit_id  bigint NOT NULL REFERENCES inv.inventory_unit(id) ON DELETE CASCADE,
  option_code        text,
  description        text NOT NULL,
  msrp               numeric(10,2) CHECK (msrp >= 0),
  invoice            numeric(10,2) CHECK (invoice >= 0)
);

CREATE TABLE inv.unit_photo (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  inventory_unit_id  bigint NOT NULL REFERENCES inv.inventory_unit(id) ON DELETE CASCADE,
  url                text NOT NULL,
  sort_order         int  NOT NULL DEFAULT 0,
  is_primary         boolean NOT NULL DEFAULT false,
  taken_at           timestamptz
);
CREATE UNIQUE INDEX unit_photo_primary_uq ON inv.unit_photo (inventory_unit_id) WHERE is_primary;

CREATE TABLE inv.price_change (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  inventory_unit_id  bigint NOT NULL REFERENCES inv.inventory_unit(id) ON DELETE CASCADE,
  price_field        text NOT NULL CHECK (price_field IN ('list_price','internet_price')),
  old_price          numeric(12,2),
  new_price          numeric(12,2),
  reason             text,
  changed_by         bigint REFERENCES core.app_user(id),
  changed_at         timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE inv.price_change IS 'Price history, written automatically by trigger when list or internet price changes.';

-- Reconditioning work on a unit (internal RO, sublet, or outside vendor).
CREATE TABLE inv.recon_item (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  inventory_unit_id  bigint NOT NULL REFERENCES inv.inventory_unit(id) ON DELETE CASCADE,
  description        text NOT NULL,
  vendor_id          bigint REFERENCES core.vendor(id),
  repair_order_id    bigint,   -- FK added in 40_service.sql (internal RO)
  status             text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','in_progress','done','declined')),
  estimated_cost     numeric(10,2) CHECK (estimated_cost >= 0),
  actual_cost        numeric(10,2) CHECK (actual_cost >= 0),
  completed_on       date,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX recon_item_unit_idx ON inv.recon_item (inventory_unit_id);
COMMENT ON TABLE inv.recon_item IS 'Reconditioning costs. Done items add actual_cost to the unit''s total cost (see inv.v_unit_cost).';

CREATE TABLE inv.unit_transfer (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  inventory_unit_id  bigint NOT NULL REFERENCES inv.inventory_unit(id),
  transfer_type      text NOT NULL CHECK (transfer_type IN ('internal','dealer_trade_out','dealer_trade_in','wholesale')),
  from_rooftop_id    bigint REFERENCES core.rooftop(id),
  to_rooftop_id      bigint REFERENCES core.rooftop(id),
  other_dealer_name  text,
  amount             numeric(12,2) CHECK (amount >= 0),
  transferred_on     date NOT NULL DEFAULT current_date,
  created_by         bigint REFERENCES core.app_user(id),
  notes              text,
  CHECK (from_rooftop_id IS DISTINCT FROM to_rooftop_id)
);
COMMENT ON TABLE inv.unit_transfer IS 'Moves between your stores, dealer trades with other dealers, and wholesale disposals.';
