-- DM Samurai DMS — complete schema in one file (same as install.sql + schema/*.sql).
-- psql -d dm_samurai -v ON_ERROR_STOP=1 -f dm_samurai_schema.sql
BEGIN;

-- >>> schema/00_core.sql
-- =============================================================================
-- DM Samurai DMS — 00 Core: schemas, helpers, organisation, security, lookups
-- PostgreSQL 16+
-- =============================================================================

CREATE SCHEMA IF NOT EXISTS core;   -- organisation, users, roles, shared lookups
CREATE SCHEMA IF NOT EXISTS inv;    -- vehicles and inventory
CREATE SCHEMA IF NOT EXISTS crm;    -- customers, leads, BDC, appointments
CREATE SCHEMA IF NOT EXISTS parts;  -- parts catalog, purchasing, counter sales
CREATE SCHEMA IF NOT EXISTS svc;    -- service: repair orders, technicians, warranty
CREATE SCHEMA IF NOT EXISTS sales;  -- deals, desking, credit, lenders, F&I
CREATE SCHEMA IF NOT EXISTS acct;   -- general ledger, AR/AP, periods
CREATE SCHEMA IF NOT EXISTS hr;     -- employees, time, commissions, payroll
CREATE SCHEMA IF NOT EXISTS audit;  -- change history

-- -----------------------------------------------------------------------------
-- Helpers
-- -----------------------------------------------------------------------------

-- Keeps updated_at current. Attached to every table with an updated_at column
-- by the block at the end of 90_triggers.sql.
CREATE OR REPLACE FUNCTION core.touch_updated_at() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END $$;

-- The application sets these per transaction/connection:
--   SET app.user_id = '42';            -- who is acting (audit)
--   SET app.rooftop_ids = '1,2';       -- which stores they may see (row-level security)
CREATE OR REPLACE FUNCTION core.current_user_id() RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT nullif(current_setting('app.user_id', true), '')::bigint
$$;

-- -----------------------------------------------------------------------------
-- Organisation
-- -----------------------------------------------------------------------------

CREATE TABLE core.dealer_group (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name          text NOT NULL,
  legal_name    text,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
COMMENT ON TABLE core.dealer_group IS 'The tenant: an auto group that owns one or more rooftops (stores).';

CREATE TABLE core.tax_jurisdiction (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name          text NOT NULL,
  state         char(2) NOT NULL,
  county        text,
  city          text,
  motor_vehicle_tax_rate numeric(6,5) NOT NULL CHECK (motor_vehicle_tax_rate >= 0),
  general_sales_tax_rate numeric(6,5) NOT NULL CHECK (general_sales_tax_rate >= 0),
  trade_in_credit boolean NOT NULL DEFAULT true,
  doc_fee_taxable boolean NOT NULL DEFAULT false,
  effective_from date NOT NULL DEFAULT current_date,
  effective_to  date,
  CHECK (effective_to IS NULL OR effective_to > effective_from)
);
COMMENT ON TABLE core.tax_jurisdiction IS 'Tax rates by place. Vehicle tax and general sales tax (parts/labor) are separate; trade_in_credit says whether trade allowance reduces the vehicle tax base.';

CREATE TABLE core.rooftop (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  dealer_group_id  bigint NOT NULL REFERENCES core.dealer_group(id),
  code             text NOT NULL,
  name             text NOT NULL,
  legal_name       text,
  franchise_makes  text[] NOT NULL DEFAULT '{}',
  address_line1    text,
  address_line2    text,
  city             text,
  state            char(2),
  postal_code      text,
  phone            text,
  timezone         text NOT NULL DEFAULT 'America/Chicago',
  dealer_license_no text,
  tax_jurisdiction_id bigint REFERENCES core.tax_jurisdiction(id),
  default_doc_fee  numeric(10,2) NOT NULL DEFAULT 0 CHECK (default_doc_fee >= 0),
  default_labor_rate numeric(10,2) NOT NULL DEFAULT 0 CHECK (default_labor_rate >= 0),
  is_active        boolean NOT NULL DEFAULT true,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (dealer_group_id, code)
);
COMMENT ON TABLE core.rooftop IS 'A single dealership store. Almost every operational row belongs to a rooftop.';

CREATE TABLE core.department (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id  bigint NOT NULL REFERENCES core.rooftop(id),
  code        text NOT NULL CHECK (code IN ('NEW','USED','FI','SERVICE','PARTS','BODY','BDC','ACCOUNTING','ADMIN')),
  name        text NOT NULL,
  UNIQUE (rooftop_id, code)
);
COMMENT ON TABLE core.department IS 'Departments within a rooftop; used for GL reporting and staff assignment.';

-- Per-rooftop running numbers for deals, ROs, POs, stock numbers, etc.
CREATE TABLE core.document_counter (
  rooftop_id  bigint NOT NULL REFERENCES core.rooftop(id),
  doc_type    text   NOT NULL,   -- 'DEAL', 'RO', 'PO', 'COUNTER', 'JE'
  prefix      text   NOT NULL DEFAULT '',
  next_value  bigint NOT NULL DEFAULT 1 CHECK (next_value > 0),
  pad_width   int    NOT NULL DEFAULT 5,
  PRIMARY KEY (rooftop_id, doc_type)
);
COMMENT ON TABLE core.document_counter IS 'Gap-free running numbers per rooftop and document type (D-24121, RO-58821…).';

CREATE OR REPLACE FUNCTION core.next_document_number(p_rooftop_id bigint, p_doc_type text)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  v_prefix text; v_value bigint; v_pad int;
BEGIN
  UPDATE core.document_counter
     SET next_value = next_value + 1
   WHERE rooftop_id = p_rooftop_id AND doc_type = p_doc_type
  RETURNING prefix, next_value - 1, pad_width INTO v_prefix, v_value, v_pad;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No document counter for rooftop % and type %', p_rooftop_id, p_doc_type;
  END IF;
  RETURN v_prefix || lpad(v_value::text, v_pad, '0');
END $$;
COMMENT ON FUNCTION core.next_document_number IS 'Returns the next number, e.g. D-24122. Row lock on the counter keeps it gap-free under concurrency.';

-- -----------------------------------------------------------------------------
-- Users, roles, permissions
-- -----------------------------------------------------------------------------

CREATE TABLE core.app_user (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  dealer_group_id  bigint NOT NULL REFERENCES core.dealer_group(id),
  email            text NOT NULL,
  first_name       text NOT NULL,
  last_name        text NOT NULL,
  display_name     text GENERATED ALWAYS AS (left(first_name, 1) || '. ' || last_name) STORED,
  phone            text,
  auth_subject     text UNIQUE,          -- id from your identity provider; no passwords stored here
  status           text NOT NULL DEFAULT 'active' CHECK (status IN ('invited','active','suspended','deactivated')),
  default_rooftop_id bigint REFERENCES core.rooftop(id),
  preferred_theme  text NOT NULL DEFAULT 'light' CHECK (preferred_theme IN ('light','dark')),
  last_login_at    timestamptz,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX app_user_email_uq ON core.app_user (dealer_group_id, lower(email));
COMMENT ON TABLE core.app_user IS 'A person who signs in. Authentication lives in the identity provider (auth_subject); this table holds profile and access.';

CREATE TABLE core.role (
  id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code   text NOT NULL UNIQUE,
  name   text NOT NULL
);

CREATE TABLE core.permission (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  code         text NOT NULL UNIQUE,   -- e.g. 'deal.void', 'inventory.price.edit', 'gl.post'
  description  text NOT NULL
);

CREATE TABLE core.role_permission (
  role_id        bigint NOT NULL REFERENCES core.role(id) ON DELETE CASCADE,
  permission_id  bigint NOT NULL REFERENCES core.permission(id) ON DELETE CASCADE,
  PRIMARY KEY (role_id, permission_id)
);

CREATE TABLE core.user_rooftop_role (
  user_id     bigint NOT NULL REFERENCES core.app_user(id) ON DELETE CASCADE,
  rooftop_id  bigint NOT NULL REFERENCES core.rooftop(id),
  role_id     bigint NOT NULL REFERENCES core.role(id),
  PRIMARY KEY (user_id, rooftop_id, role_id)
);
COMMENT ON TABLE core.user_rooftop_role IS 'What a user can do at each store. A desk manager at one store can be a salesperson at another.';

-- -----------------------------------------------------------------------------
-- Shared counterparties
-- -----------------------------------------------------------------------------

CREATE TABLE core.lender (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  dealer_group_id  bigint NOT NULL REFERENCES core.dealer_group(id),
  name             text NOT NULL,
  short_name       text,
  is_retail        boolean NOT NULL DEFAULT true,
  is_lease         boolean NOT NULL DEFAULT false,
  is_floorplan     boolean NOT NULL DEFAULT false,
  is_captive       boolean NOT NULL DEFAULT false,
  routing_id       text,            -- RouteOne / Dealertrack lender id
  max_reserve_points numeric(5,3), -- max APR markup over buy rate
  phone            text,
  funding_address  text,
  is_active        boolean NOT NULL DEFAULT true,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (dealer_group_id, name)
);
COMMENT ON TABLE core.lender IS 'Finance sources: retail/lease lenders for deals and floorplan lenders for inventory.';

CREATE TABLE core.vendor (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  dealer_group_id  bigint NOT NULL REFERENCES core.dealer_group(id),
  name             text NOT NULL,
  vendor_type      text NOT NULL CHECK (vendor_type IN ('parts','sublet','recon','auction','fi_provider','utility','other')),
  account_number   text,
  phone            text,
  email            text,
  address          text,
  payment_terms_days int NOT NULL DEFAULT 30 CHECK (payment_terms_days >= 0),
  is_1099          boolean NOT NULL DEFAULT false,
  is_active        boolean NOT NULL DEFAULT true,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (dealer_group_id, name)
);
COMMENT ON TABLE core.vendor IS 'Suppliers: parts manufacturers, sublet shops, recon vendors, auctions, F&I product providers.';

-- >>> schema/10_inventory.sql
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

-- >>> schema/20_crm.sql
-- =============================================================================
-- DM Samurai DMS — 20 CRM: customers, consent, owned vehicles, leads, BDC, appointments
-- =============================================================================

CREATE TABLE crm.customer (
  id                bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  dealer_group_id   bigint NOT NULL REFERENCES core.dealer_group(id),
  customer_number   text,
  customer_type     text NOT NULL DEFAULT 'individual' CHECK (customer_type IN ('individual','business')),
  first_name        text,
  middle_name       text,
  last_name         text,
  suffix            text,
  business_name     text,
  email             text,
  phone_mobile      text,
  phone_home        text,
  phone_work        text,
  date_of_birth     date,
  drivers_license_no text,
  drivers_license_state char(2),
  preferred_contact text CHECK (preferred_contact IN ('phone','text','email')),
  preferred_language text NOT NULL DEFAULT 'en',
  -- Communication consent (TCPA / CAN-SPAM). Null = never given.
  consent_call_at   timestamptz,
  consent_text_at   timestamptz,
  consent_email_at  timestamptz,
  do_not_contact    boolean NOT NULL DEFAULT false,
  primary_rooftop_id bigint REFERENCES core.rooftop(id),
  notes             text,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (customer_type = 'individual' AND last_name IS NOT NULL) OR
    (customer_type = 'business'   AND business_name IS NOT NULL)
  ),
  UNIQUE (dealer_group_id, customer_number)
);
CREATE INDEX customer_name_idx  ON crm.customer (dealer_group_id, lower(last_name), lower(first_name));
CREATE INDEX customer_email_idx ON crm.customer (dealer_group_id, lower(email));
CREATE INDEX customer_phone_idx ON crm.customer (dealer_group_id, phone_mobile);
COMMENT ON TABLE crm.customer IS 'People and businesses who buy or service vehicles. Shared across the group''s rooftops. Sensitive credit data lives in sales.credit_application, not here.';

CREATE TABLE crm.customer_address (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  customer_id    bigint NOT NULL REFERENCES crm.customer(id) ON DELETE CASCADE,
  address_type   text NOT NULL CHECK (address_type IN ('home','mailing','garaging','business','previous')),
  line1          text NOT NULL,
  line2          text,
  city           text NOT NULL,
  state          char(2) NOT NULL,
  postal_code    text NOT NULL,
  county         text,
  months_at_address int CHECK (months_at_address >= 0),
  is_current     boolean NOT NULL DEFAULT true
);
CREATE INDEX customer_address_customer_idx ON crm.customer_address (customer_id);

-- Vehicles a customer owns (for service history, equity mining, recalls).
CREATE TABLE crm.customer_vehicle (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  customer_id   bigint NOT NULL REFERENCES crm.customer(id) ON DELETE CASCADE,
  vehicle_id    bigint NOT NULL REFERENCES inv.vehicle(id),
  owned_from    date,
  owned_to      date,
  purchased_here boolean NOT NULL DEFAULT false,
  last_odometer integer CHECK (last_odometer >= 0),
  lienholder    text,
  payoff_estimate numeric(12,2),
  UNIQUE (customer_id, vehicle_id, owned_from)
);
CREATE INDEX customer_vehicle_vehicle_idx ON crm.customer_vehicle (vehicle_id);

CREATE TABLE crm.lead_source (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  dealer_group_id  bigint NOT NULL REFERENCES core.dealer_group(id),
  name             text NOT NULL,               -- 'Website', 'Cars.com', 'Walk-in', 'Phone', 'Referral', 'Service drive'
  channel          text NOT NULL CHECK (channel IN ('internet','third_party','walk_in','phone','referral','service','event','other')),
  monthly_cost     numeric(10,2) NOT NULL DEFAULT 0,
  UNIQUE (dealer_group_id, name)
);

CREATE TABLE crm.lead (
  id                   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id           bigint NOT NULL REFERENCES core.rooftop(id),
  customer_id          bigint NOT NULL REFERENCES crm.customer(id),
  lead_source_id       bigint REFERENCES crm.lead_source(id),
  source_detail        text,
  interest_condition   text CHECK (interest_condition IN ('new','used','cpo','any')),
  interest_unit_id     bigint REFERENCES inv.inventory_unit(id),
  interest_description text,             -- '2025 RAV4 hybrid, under $40k'
  has_trade            boolean,
  status               text NOT NULL DEFAULT 'new'
                       CHECK (status IN ('new','contacted','appointment_set','showed','working','sold','lost','duplicate')),
  lost_reason          text,
  salesperson_id       bigint REFERENCES core.app_user(id),
  bdc_rep_id           bigint REFERENCES core.app_user(id),
  first_response_at    timestamptz,
  received_at          timestamptz NOT NULL DEFAULT now(),
  closed_at            timestamptz,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CHECK (status <> 'lost' OR lost_reason IS NOT NULL)
);
CREATE INDEX lead_rooftop_status_idx ON crm.lead (rooftop_id, status, received_at DESC);
CREATE INDEX lead_customer_idx ON crm.lead (customer_id);
COMMENT ON TABLE crm.lead IS 'Sales opportunities, from first contact to sold or lost. first_response_at drives BDC response-time reporting.';

CREATE TABLE crm.activity (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id     bigint NOT NULL REFERENCES core.rooftop(id),
  customer_id    bigint NOT NULL REFERENCES crm.customer(id),
  lead_id        bigint REFERENCES crm.lead(id) ON DELETE SET NULL,
  user_id        bigint REFERENCES core.app_user(id),
  activity_type  text NOT NULL CHECK (activity_type IN ('call','text','email','note','visit','video','task')),
  direction      text CHECK (direction IN ('inbound','outbound')),
  outcome        text,             -- 'left voicemail', 'appointment set', …
  body           text,
  due_at         timestamptz,      -- for tasks
  completed_at   timestamptz,
  occurred_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX activity_customer_idx ON crm.activity (customer_id, occurred_at DESC);
CREATE INDEX activity_open_tasks_idx ON crm.activity (user_id, due_at) WHERE activity_type = 'task' AND completed_at IS NULL;
COMMENT ON TABLE crm.activity IS 'Every touch with a customer: calls, texts, emails, notes, visits, and follow-up tasks.';

CREATE TABLE crm.appointment (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id       bigint NOT NULL REFERENCES core.rooftop(id),
  customer_id      bigint NOT NULL REFERENCES crm.customer(id),
  appointment_type text NOT NULL CHECK (appointment_type IN ('sales','test_drive','delivery','service','body_shop')),
  lead_id          bigint REFERENCES crm.lead(id) ON DELETE SET NULL,
  vehicle_id       bigint REFERENCES inv.vehicle(id),     -- service: the customer's car; sales: the car to show
  assigned_user_id bigint REFERENCES core.app_user(id),
  starts_at        timestamptz NOT NULL,
  ends_at          timestamptz,
  status           text NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled','confirmed','arrived','no_show','cancelled','completed')),
  transport        text CHECK (transport IN ('waiter','drop_off','loaner','shuttle','pickup_delivery')),
  notes            text,
  created_by       bigint REFERENCES core.app_user(id),
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE INDEX appointment_day_idx ON crm.appointment (rooftop_id, starts_at);

-- >>> schema/30_parts.sql
-- =============================================================================
-- DM Samurai DMS — 30 Parts: catalog, stock ledger, purchasing, counter sales
-- =============================================================================

CREATE TABLE parts.part (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id      bigint NOT NULL REFERENCES core.rooftop(id),
  manufacturer    text NOT NULL,              -- 'TOY', 'HON', 'ACDelco'…
  part_number     text NOT NULL,
  description     text NOT NULL,
  source_code     text,                       -- OEM stocking group
  bin_location    text,
  qty_on_hand     numeric(10,2) NOT NULL DEFAULT 0,   -- maintained by trigger from parts.stock_movement
  qty_on_order    numeric(10,2) NOT NULL DEFAULT 0 CHECK (qty_on_order >= 0),
  min_qty         numeric(10,2) NOT NULL DEFAULT 0 CHECK (min_qty >= 0),
  max_qty         numeric(10,2) CHECK (max_qty IS NULL OR max_qty >= min_qty),
  unit_cost       numeric(10,2) NOT NULL DEFAULT 0 CHECK (unit_cost >= 0),   -- current average cost
  list_price      numeric(10,2) NOT NULL DEFAULT 0 CHECK (list_price >= 0),
  core_charge     numeric(10,2) NOT NULL DEFAULT 0 CHECK (core_charge >= 0),
  is_taxable      boolean NOT NULL DEFAULT true,
  last_sold_on    date,
  last_received_on date,
  is_active       boolean NOT NULL DEFAULT true,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (rooftop_id, manufacturer, part_number)
);
CREATE INDEX part_number_idx ON parts.part (rooftop_id, part_number);
COMMENT ON TABLE parts.part IS 'Parts catalog and stock per rooftop. Never update qty_on_hand directly; insert a parts.stock_movement.';

-- Every change in quantity on hand, signed (+ in, − out).
CREATE TABLE parts.stock_movement (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  part_id         bigint NOT NULL REFERENCES parts.part(id),
  movement_type   text NOT NULL CHECK (movement_type IN ('receipt','ro_issue','ro_return','counter_sale','counter_return','adjustment','transfer_in','transfer_out','vendor_return','physical_count')),
  quantity        numeric(10,2) NOT NULL CHECK (quantity <> 0),
  unit_cost       numeric(10,2) NOT NULL CHECK (unit_cost >= 0),
  reference_type  text CHECK (reference_type IN ('po_line','ro_part','counter_line','adjustment','transfer')),
  reference_id    bigint,
  reason          text,
  user_id         bigint REFERENCES core.app_user(id),
  occurred_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX stock_movement_part_idx ON parts.stock_movement (part_id, occurred_at DESC);
COMMENT ON TABLE parts.stock_movement IS 'Perpetual inventory ledger for parts. A trigger applies each row to parts.part.qty_on_hand.';

CREATE TABLE parts.purchase_order (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id    bigint NOT NULL REFERENCES core.rooftop(id),
  po_number     text NOT NULL,
  vendor_id     bigint NOT NULL REFERENCES core.vendor(id),
  order_type    text NOT NULL DEFAULT 'stock' CHECK (order_type IN ('stock','emergency','special_order','sublet')),
  status        text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','submitted','partially_received','received','cancelled')),
  ordered_at    timestamptz,
  expected_on   date,
  created_by    bigint REFERENCES core.app_user(id),
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  UNIQUE (rooftop_id, po_number)
);

CREATE TABLE parts.purchase_order_line (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  purchase_order_id bigint NOT NULL REFERENCES parts.purchase_order(id) ON DELETE CASCADE,
  part_id        bigint NOT NULL REFERENCES parts.part(id),
  qty_ordered    numeric(10,2) NOT NULL CHECK (qty_ordered > 0),
  qty_received   numeric(10,2) NOT NULL DEFAULT 0 CHECK (qty_received >= 0),
  unit_cost      numeric(10,2) NOT NULL CHECK (unit_cost >= 0),
  special_order_customer_id bigint REFERENCES crm.customer(id),
  CHECK (qty_received <= qty_ordered)
);
CREATE INDEX po_line_po_idx ON parts.purchase_order_line (purchase_order_id);

-- Over-the-counter and wholesale parts sales (not on a repair order).
CREATE TABLE parts.counter_ticket (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id     bigint NOT NULL REFERENCES core.rooftop(id),
  ticket_number  text NOT NULL,
  customer_id    bigint REFERENCES crm.customer(id),
  sale_type      text NOT NULL DEFAULT 'retail' CHECK (sale_type IN ('retail','wholesale','internal')),
  counter_person_id bigint REFERENCES core.app_user(id),
  status         text NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed','voided')),
  tax_amount     numeric(10,2) NOT NULL DEFAULT 0 CHECK (tax_amount >= 0),
  closed_at      timestamptz,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (rooftop_id, ticket_number)
);

CREATE TABLE parts.counter_ticket_line (
  id                bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  counter_ticket_id bigint NOT NULL REFERENCES parts.counter_ticket(id) ON DELETE CASCADE,
  part_id           bigint NOT NULL REFERENCES parts.part(id),
  quantity          numeric(10,2) NOT NULL CHECK (quantity <> 0),
  unit_cost         numeric(10,2) NOT NULL CHECK (unit_cost >= 0),
  unit_price        numeric(10,2) NOT NULL CHECK (unit_price >= 0)
);

-- >>> schema/40_service.sql
-- =============================================================================
-- DM Samurai DMS — 40 Service: op codes, repair orders, jobs, tech time,
--                  parts on ROs, sublet, inspections, warranty claims
-- =============================================================================

CREATE TABLE svc.op_code (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id      bigint NOT NULL REFERENCES core.rooftop(id),
  code            text NOT NULL,                -- '01TOZ5', 'LOF', 'ROTATE'
  description     text NOT NULL,
  default_hours   numeric(6,2) NOT NULL DEFAULT 0 CHECK (default_hours >= 0),
  default_pay_type text NOT NULL DEFAULT 'customer' CHECK (default_pay_type IN ('customer','warranty','internal')),
  is_menu_item    boolean NOT NULL DEFAULT false,
  menu_price      numeric(10,2) CHECK (menu_price >= 0),
  is_active       boolean NOT NULL DEFAULT true,
  UNIQUE (rooftop_id, code)
);
COMMENT ON TABLE svc.op_code IS 'Labor operations with default flag hours; menu items have a fixed price.';

CREATE TABLE svc.repair_order (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id       bigint NOT NULL REFERENCES core.rooftop(id),
  ro_number        text NOT NULL,
  ro_type          text NOT NULL DEFAULT 'customer' CHECK (ro_type IN ('customer','internal','warranty','body_shop')),
  customer_id      bigint REFERENCES crm.customer(id),
  vehicle_id       bigint NOT NULL REFERENCES inv.vehicle(id),
  inventory_unit_id bigint REFERENCES inv.inventory_unit(id),   -- internal/recon ROs
  appointment_id   bigint REFERENCES crm.appointment(id),
  advisor_id       bigint REFERENCES core.app_user(id),
  status           text NOT NULL DEFAULT 'open'
                   CHECK (status IN ('estimate','open','in_progress','waiting_parts','waiting_approval','ready','closed','voided')),
  tag_number       text,
  odometer_in      integer CHECK (odometer_in >= 0),
  odometer_out     integer,
  promised_at      timestamptz,
  opened_at        timestamptz NOT NULL DEFAULT now(),
  closed_at        timestamptz,
  labor_rate       numeric(10,2) NOT NULL CHECK (labor_rate >= 0),
  shop_supplies    numeric(10,2) NOT NULL DEFAULT 0 CHECK (shop_supplies >= 0),
  hazmat_fee       numeric(10,2) NOT NULL DEFAULT 0 CHECK (hazmat_fee >= 0),
  discount_amount  numeric(10,2) NOT NULL DEFAULT 0 CHECK (discount_amount >= 0),
  tax_amount       numeric(10,2) NOT NULL DEFAULT 0 CHECK (tax_amount >= 0),
  customer_notes   text,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (rooftop_id, ro_number),
  CHECK (odometer_out IS NULL OR odometer_in IS NULL OR odometer_out >= odometer_in),
  CHECK (ro_type <> 'customer' OR customer_id IS NOT NULL),
  CHECK (status <> 'closed' OR closed_at IS NOT NULL)
);
CREATE INDEX repair_order_open_idx ON svc.repair_order (rooftop_id, status) WHERE status NOT IN ('closed','voided');
CREATE INDEX repair_order_vehicle_idx ON svc.repair_order (vehicle_id, opened_at DESC);
CREATE INDEX repair_order_customer_idx ON svc.repair_order (customer_id);
COMMENT ON TABLE svc.repair_order IS 'Repair orders. Customer-pay, warranty and internal (recon) work. Totals are computed in svc.v_ro_totals.';

ALTER TABLE inv.recon_item
  ADD CONSTRAINT recon_item_repair_order_fk FOREIGN KEY (repair_order_id) REFERENCES svc.repair_order(id);

-- A job (line) on an RO: one complaint → cause → correction.
CREATE TABLE svc.ro_job (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  repair_order_id  bigint NOT NULL REFERENCES svc.repair_order(id) ON DELETE CASCADE,
  line_code        char(1) NOT NULL,            -- A, B, C…
  op_code_id       bigint REFERENCES svc.op_code(id),
  pay_type         text NOT NULL CHECK (pay_type IN ('customer','warranty','internal')),
  complaint        text NOT NULL,
  cause            text,
  correction       text,
  technician_id    bigint,                      -- FK to hr.employee added in 70_payroll.sql
  status           text NOT NULL DEFAULT 'pending'
                   CHECK (status IN ('pending','approved','declined','in_progress','completed')),
  hours_sold       numeric(6,2) NOT NULL DEFAULT 0 CHECK (hours_sold >= 0),   -- flag hours billed
  labor_amount     numeric(10,2) NOT NULL DEFAULT 0 CHECK (labor_amount >= 0),
  declined_reason  text,
  UNIQUE (repair_order_id, line_code)
);
COMMENT ON TABLE svc.ro_job IS 'RO lines. Declined jobs are kept for follow-up marketing (declined-service campaigns).';

-- Technician clock time on a job (actual hours, for efficiency).
CREATE TABLE svc.tech_time (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ro_job_id     bigint NOT NULL REFERENCES svc.ro_job(id) ON DELETE CASCADE,
  technician_id bigint NOT NULL,               -- FK to hr.employee added in 70_payroll.sql
  clock_in      timestamptz NOT NULL,
  clock_out     timestamptz,
  CHECK (clock_out IS NULL OR clock_out > clock_in)
);
CREATE INDEX tech_time_job_idx ON svc.tech_time (ro_job_id);

CREATE TABLE svc.ro_part (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ro_job_id     bigint NOT NULL REFERENCES svc.ro_job(id) ON DELETE CASCADE,
  part_id       bigint NOT NULL REFERENCES parts.part(id),
  quantity      numeric(10,2) NOT NULL CHECK (quantity <> 0),
  unit_cost     numeric(10,2) NOT NULL CHECK (unit_cost >= 0),
  unit_price    numeric(10,2) NOT NULL CHECK (unit_price >= 0),
  issued_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ro_part_job_idx ON svc.ro_part (ro_job_id);

CREATE TABLE svc.ro_sublet (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ro_job_id     bigint NOT NULL REFERENCES svc.ro_job(id) ON DELETE CASCADE,
  vendor_id     bigint NOT NULL REFERENCES core.vendor(id),
  description   text NOT NULL,
  vendor_invoice_number text,
  cost          numeric(10,2) NOT NULL CHECK (cost >= 0),
  price         numeric(10,2) NOT NULL CHECK (price >= 0)
);

-- Multi-point inspection results.
CREATE TABLE svc.inspection_item (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  repair_order_id  bigint NOT NULL REFERENCES svc.repair_order(id) ON DELETE CASCADE,
  category         text NOT NULL,            -- 'Brakes', 'Tires', 'Fluids'…
  item             text NOT NULL,            -- 'Front pads', 'LF tread depth'
  result           text NOT NULL CHECK (result IN ('ok','attention_soon','needs_now','not_checked')),
  measurement      text,                     -- '4/32"', '3 mm'
  notes            text,
  photo_url        text
);
CREATE INDEX inspection_ro_idx ON svc.inspection_item (repair_order_id);

CREATE TABLE svc.warranty_claim (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ro_job_id      bigint NOT NULL UNIQUE REFERENCES svc.ro_job(id),
  claim_number   text,
  claim_type     text NOT NULL CHECK (claim_type IN ('factory','extended','goodwill','recall','policy')),
  status         text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','submitted','approved','paid','rejected','resubmitted')),
  amount_claimed numeric(10,2) CHECK (amount_claimed >= 0),
  amount_paid    numeric(10,2) CHECK (amount_paid >= 0),
  submitted_at   timestamptz,
  paid_at        timestamptz,
  rejection_reason text
);
COMMENT ON TABLE svc.warranty_claim IS 'Claims to the manufacturer or service-contract provider for warranty-pay jobs.';

-- >>> schema/50_sales.sql
-- =============================================================================
-- DM Samurai DMS — 50 Sales & F&I: deals, desking, trades, fees, rebates,
--                  credit applications, lender submissions, F&I products,
--                  documents, we-owes
-- =============================================================================

CREATE TABLE sales.deal (
  id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id          bigint NOT NULL REFERENCES core.rooftop(id),
  deal_number         text   NOT NULL,
  deal_type           text   NOT NULL CHECK (deal_type IN ('cash','finance','lease','wholesale')),
  sale_type           text   NOT NULL DEFAULT 'retail' CHECK (sale_type IN ('retail','fleet','wholesale','internal')),
  -- Matches the stage stepper in the app.
  stage               text   NOT NULL DEFAULT 'desking'
                      CHECK (stage IN ('desking','credit_app','fi','contracting','funded','delivered','unwound','voided')),
  inventory_unit_id   bigint NOT NULL REFERENCES inv.inventory_unit(id),
  buyer_id            bigint NOT NULL REFERENCES crm.customer(id),
  co_buyer_id         bigint REFERENCES crm.customer(id),
  lead_id             bigint REFERENCES crm.lead(id),
  salesperson_id      bigint REFERENCES core.app_user(id),
  salesperson2_id     bigint REFERENCES core.app_user(id),       -- split deal
  sales_manager_id    bigint REFERENCES core.app_user(id),
  fi_manager_id       bigint REFERENCES core.app_user(id),

  -- Price structure (inputs). Totals are derived in sales.v_deal_summary.
  selling_price       numeric(12,2) NOT NULL CHECK (selling_price >= 0),
  dealer_discount     numeric(12,2) NOT NULL DEFAULT 0 CHECK (dealer_discount >= 0),
  cash_down           numeric(12,2) NOT NULL DEFAULT 0 CHECK (cash_down >= 0),
  tax_rate            numeric(6,5)  NOT NULL DEFAULT 0 CHECK (tax_rate >= 0),
  tax_amount          numeric(12,2) NOT NULL DEFAULT 0 CHECK (tax_amount >= 0),   -- set by the tax engine; see sales.calc_vehicle_tax
  -- Finance / lease terms
  lender_id           bigint REFERENCES core.lender(id),
  term_months         smallint CHECK (term_months BETWEEN 1 AND 120),
  apr                 numeric(6,3) CHECK (apr >= 0),         -- contract rate, %
  buy_rate            numeric(6,3) CHECK (buy_rate >= 0),    -- lender rate, %
  payment_amount      numeric(10,2) CHECK (payment_amount >= 0),
  payment_frequency   text NOT NULL DEFAULT 'monthly' CHECK (payment_frequency IN ('monthly','biweekly','weekly')),
  first_payment_on    date,
  finance_reserve     numeric(10,2) NOT NULL DEFAULT 0,      -- dealer participation from the lender
  -- Lifecycle
  contract_date       date,
  delivered_at        timestamptz,
  funded_at           timestamptz,
  funded_amount       numeric(12,2) CHECK (funded_amount >= 0),
  booked_at           timestamptz,             -- posted to accounting
  voided_at           timestamptz,
  void_reason         text,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),
  UNIQUE (rooftop_id, deal_number),
  CHECK (co_buyer_id IS DISTINCT FROM buyer_id),
  CHECK (deal_type IN ('cash','wholesale') OR (term_months IS NOT NULL)),
  CHECK (apr IS NULL OR buy_rate IS NULL OR apr >= buy_rate),
  CHECK (stage <> 'voided' OR (voided_at IS NOT NULL AND void_reason IS NOT NULL)),
  CHECK (stage <> 'funded' OR deal_type IN ('cash','wholesale') OR funded_at IS NOT NULL)
);
CREATE INDEX deal_pipeline_idx ON sales.deal (rooftop_id, stage, created_at DESC);
CREATE INDEX deal_buyer_idx ON sales.deal (buyer_id);
CREATE INDEX deal_unit_idx ON sales.deal (inventory_unit_id);
-- One live deal per unit; voided/unwound deals don't block a new one.
CREATE UNIQUE INDEX deal_one_live_per_unit_uq ON sales.deal (inventory_unit_id) WHERE stage NOT IN ('voided','unwound');
COMMENT ON TABLE sales.deal IS 'A vehicle sale from desking to funded and delivered. Money inputs live here and in child tables; computed totals and gross are in sales.v_deal_summary.';
COMMENT ON COLUMN sales.deal.finance_reserve IS 'Dealer reserve paid by the lender for the APR markup over buy rate. Counts toward back gross.';

-- Lease-only terms.
CREATE TABLE sales.deal_lease (
  deal_id            bigint PRIMARY KEY REFERENCES sales.deal(id) ON DELETE CASCADE,
  residual_percent   numeric(6,3) NOT NULL CHECK (residual_percent > 0 AND residual_percent < 100),
  residual_value     numeric(12,2) NOT NULL CHECK (residual_value > 0),
  money_factor       numeric(8,6) NOT NULL CHECK (money_factor >= 0),
  buy_money_factor   numeric(8,6) CHECK (buy_money_factor >= 0),
  miles_per_year     integer NOT NULL CHECK (miles_per_year > 0),
  excess_mile_charge numeric(6,3),
  acquisition_fee    numeric(10,2) NOT NULL DEFAULT 0,
  security_deposit   numeric(10,2) NOT NULL DEFAULT 0
);

-- Desking scenarios shown to the customer ("pencils").
CREATE TABLE sales.deal_quote (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id         bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  term_months     smallint NOT NULL CHECK (term_months BETWEEN 1 AND 120),
  apr             numeric(6,3) NOT NULL CHECK (apr >= 0),
  cash_down       numeric(12,2) NOT NULL DEFAULT 0,
  amount_financed numeric(12,2) NOT NULL,
  payment_amount  numeric(10,2) NOT NULL,
  is_selected     boolean NOT NULL DEFAULT false,
  created_by      bigint REFERENCES core.app_user(id),
  created_at      timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX deal_quote_selected_uq ON sales.deal_quote (deal_id) WHERE is_selected;

CREATE TABLE sales.deal_trade (
  id                bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id           bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  vehicle_id        bigint NOT NULL REFERENCES inv.vehicle(id),
  odometer          integer CHECK (odometer >= 0),
  allowance         numeric(12,2) NOT NULL CHECK (allowance >= 0),   -- what the customer is credited
  acv               numeric(12,2) NOT NULL CHECK (acv >= 0),         -- actual cash value (appraisal)
  payoff_amount     numeric(12,2) NOT NULL DEFAULT 0 CHECK (payoff_amount >= 0),
  payoff_lender     text,
  payoff_good_through date,
  appraised_by      bigint REFERENCES core.app_user(id),
  appraised_at      timestamptz,
  inventory_unit_id bigint REFERENCES inv.inventory_unit(id),   -- the stock record created when the deal books
  UNIQUE (deal_id, vehicle_id)
);
COMMENT ON TABLE sales.deal_trade IS 'Trade-ins. allowance − acv is over-allowance, which reduces front gross.';

CREATE TABLE sales.deal_fee (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id     bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  fee_type    text NOT NULL CHECK (fee_type IN ('doc','title','registration','license_plate','inspection','tire','emissions','other_government','other_dealer')),
  description text,
  amount      numeric(10,2) NOT NULL CHECK (amount >= 0),
  is_taxable  boolean NOT NULL DEFAULT false,
  is_government boolean GENERATED ALWAYS AS (fee_type IN ('title','registration','license_plate','inspection','tire','emissions','other_government')) STORED
);
CREATE INDEX deal_fee_deal_idx ON sales.deal_fee (deal_id);

CREATE TABLE sales.deal_rebate (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id       bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  program_code  text,
  description   text NOT NULL,
  amount        numeric(10,2) NOT NULL CHECK (amount > 0),
  rebate_type   text NOT NULL CHECK (rebate_type IN ('customer_cash','dealer_cash','loyalty','conquest','finance_bonus','other')),
  is_taxable    boolean NOT NULL DEFAULT true
);

-- Dealer-installed accessories and add-ons (tint, mats, ceramic coating…).
CREATE TABLE sales.deal_addon (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id     bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  description text NOT NULL,
  cost        numeric(10,2) NOT NULL DEFAULT 0 CHECK (cost >= 0),
  price       numeric(10,2) NOT NULL CHECK (price >= 0),
  is_taxable  boolean NOT NULL DEFAULT true
);

-- Credit applications. SSN is stored encrypted by the application layer;
-- only the last four digits are kept in clear text.
CREATE TABLE sales.credit_application (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id            bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  customer_id        bigint NOT NULL REFERENCES crm.customer(id),
  applicant_role     text NOT NULL CHECK (applicant_role IN ('buyer','co_buyer')),
  ssn_encrypted      bytea,
  ssn_last4          char(4) CHECK (ssn_last4 ~ '^[0-9]{4}$'),
  housing_status     text CHECK (housing_status IN ('own','rent','family','other')),
  monthly_housing_payment numeric(10,2),
  employer_name      text,
  job_title          text,
  employment_months  integer CHECK (employment_months >= 0),
  gross_monthly_income numeric(12,2) CHECK (gross_monthly_income >= 0),
  other_monthly_income numeric(12,2),
  consent_at         timestamptz NOT NULL,       -- customer authorised the credit pull
  credit_score       smallint CHECK (credit_score BETWEEN 300 AND 900),
  credit_pulled_at   timestamptz,
  created_at         timestamptz NOT NULL DEFAULT now(),
  UNIQUE (deal_id, applicant_role)
);
COMMENT ON COLUMN sales.credit_application.ssn_encrypted IS 'Ciphertext from the application''s KMS key; never plaintext.';
COMMENT ON TABLE sales.credit_application IS 'Sensitive (GLBA). Restrict with column privileges/RLS; ssn_encrypted is ciphertext from the application''s KMS key.';

CREATE TABLE sales.lender_submission (
  id                    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id               bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  lender_id             bigint NOT NULL REFERENCES core.lender(id),
  submitted_at          timestamptz NOT NULL DEFAULT now(),
  submitted_by          bigint REFERENCES core.app_user(id),
  decision              text NOT NULL DEFAULT 'pending' CHECK (decision IN ('pending','approved','conditioned','countered','declined','withdrawn')),
  decision_at           timestamptz,
  approved_amount       numeric(12,2),
  buy_rate              numeric(6,3),
  max_term_months       smallint,
  stipulations          text[] NOT NULL DEFAULT '{}',
  external_reference    text,        -- RouteOne / Dealertrack application id
  contract_status       text CHECK (contract_status IN ('not_sent','sent','received','rejected','funded')),
  contract_rejection_reason text
);
CREATE INDEX lender_submission_deal_idx ON sales.lender_submission (deal_id, submitted_at DESC);

-- F&I product menu per rooftop.
CREATE TABLE sales.fi_product (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id     bigint NOT NULL REFERENCES core.rooftop(id),
  provider_id    bigint REFERENCES core.vendor(id),
  product_type   text NOT NULL CHECK (product_type IN ('service_contract','gap','tire_wheel','appearance','key_replacement','maintenance','theft','dent','windshield','other')),
  name           text NOT NULL,
  default_cost   numeric(10,2) NOT NULL DEFAULT 0 CHECK (default_cost >= 0),
  default_price  numeric(10,2) NOT NULL DEFAULT 0 CHECK (default_price >= 0),
  max_price      numeric(10,2),
  is_taxable     boolean NOT NULL DEFAULT false,
  is_active      boolean NOT NULL DEFAULT true,
  UNIQUE (rooftop_id, name)
);

CREATE TABLE sales.deal_fi_product (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id          bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  fi_product_id    bigint NOT NULL REFERENCES sales.fi_product(id),
  term_months      smallint,
  term_miles       integer,
  deductible       numeric(10,2),
  cost             numeric(10,2) NOT NULL CHECK (cost >= 0),
  price            numeric(10,2) NOT NULL CHECK (price >= 0),
  contract_number  text,
  status           text NOT NULL DEFAULT 'quoted' CHECK (status IN ('quoted','sold','declined','cancelled')),
  cancelled_on     date,
  refund_amount    numeric(10,2),
  chargeback_amount numeric(10,2)
);
CREATE INDEX deal_fi_product_deal_idx ON sales.deal_fi_product (deal_id);
COMMENT ON TABLE sales.deal_fi_product IS 'Products offered in the F&I menu. status = declined keeps menu-penetration reporting honest.';

CREATE TABLE sales.deal_document (
  id                bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id           bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  doc_type          text NOT NULL,   -- 'buyers_order','retail_installment_contract','odometer_statement','title_application','proof_of_income','proof_of_residence','insurance','co_buyer_signature',…
  status            text NOT NULL DEFAULT 'required' CHECK (status IN ('required','generated','sent_for_signature','signed','received','rejected','waived')),
  required_by_lender_id bigint REFERENCES core.lender(id),
  file_url          text,
  signed_at         timestamptz,
  notes             text,
  updated_at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX deal_document_deal_idx ON sales.deal_document (deal_id);
COMMENT ON TABLE sales.deal_document IS 'Paperwork and lender stipulations. Open required/rejected items block funding.';

CREATE TABLE sales.we_owe (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id       bigint NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
  description   text NOT NULL,
  cost          numeric(10,2) NOT NULL DEFAULT 0,
  due_on        date,
  repair_order_id bigint REFERENCES svc.repair_order(id),
  completed_at  timestamptz
);
COMMENT ON TABLE sales.we_owe IS 'Promises made at sale (second key, touch-up, accessory install). Cost is charged to the deal.';

-- -----------------------------------------------------------------------------
-- Desking maths
-- -----------------------------------------------------------------------------

-- Standard amortised payment. apr is a percentage (6.49 = 6.49%).
CREATE OR REPLACE FUNCTION sales.calc_payment(p_amount numeric, p_apr numeric, p_term_months int)
RETURNS numeric LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN p_term_months IS NULL OR p_term_months <= 0 THEN NULL
    WHEN coalesce(p_apr, 0) = 0 THEN round(p_amount / p_term_months, 2)
    ELSE round(p_amount * (p_apr / 1200) / (1 - power(1 + p_apr / 1200, -p_term_months)), 2)
  END
$$;
COMMENT ON FUNCTION sales.calc_payment IS 'Monthly payment for an amount financed at an APR (percent) over a term in months.';

-- Vehicle tax for a deal from its rooftop's jurisdiction:
-- base = selling price − dealer discount + taxable add-ons + taxable fees − (trade allowance if the state gives trade credit)
CREATE OR REPLACE FUNCTION sales.calc_vehicle_tax(p_deal_id bigint)
RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT round(greatest(0,
           d.selling_price - d.dealer_discount
         + coalesce((SELECT sum(price)  FROM sales.deal_addon a WHERE a.deal_id = d.id AND a.is_taxable), 0)
         + coalesce((SELECT sum(amount) FROM sales.deal_fee   f WHERE f.deal_id = d.id AND f.is_taxable), 0)
         - CASE WHEN tj.trade_in_credit
                THEN coalesce((SELECT sum(allowance) FROM sales.deal_trade t WHERE t.deal_id = d.id), 0)
                ELSE 0 END
         ) * tj.motor_vehicle_tax_rate, 2)
  FROM sales.deal d
  JOIN core.rooftop r ON r.id = d.rooftop_id
  JOIN core.tax_jurisdiction tj ON tj.id = r.tax_jurisdiction_id
  WHERE d.id = p_deal_id
$$;
COMMENT ON FUNCTION sales.calc_vehicle_tax IS 'A simple default tax calculation. Real deployments usually call a tax engine and store the result in sales.deal.tax_amount.';

-- >>> schema/60_accounting.sql
-- =============================================================================
-- DM Samurai DMS — 60 Accounting: chart of accounts, periods, journals,
--                  double-entry postings, cash receipts, accounts payable
-- =============================================================================

CREATE TABLE acct.gl_account (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id      bigint NOT NULL REFERENCES core.rooftop(id),
  account_number  text NOT NULL,                 -- follows your OEM / NADA chart, e.g. '231', '4010'
  name            text NOT NULL,
  account_type    text NOT NULL CHECK (account_type IN ('asset','liability','equity','revenue','cost_of_sales','expense','other_income')),
  normal_balance  text NOT NULL CHECK (normal_balance IN ('debit','credit')),
  department_id   bigint REFERENCES core.department(id),
  is_control      boolean NOT NULL DEFAULT false,  -- requires a control number (stock #, deal #, customer #) on every line
  is_active       boolean NOT NULL DEFAULT true,
  parent_id       bigint REFERENCES acct.gl_account(id),
  UNIQUE (rooftop_id, account_number)
);
COMMENT ON TABLE acct.gl_account IS 'Chart of accounts per rooftop. Control accounts (inventory, contracts in transit, receivables) carry a control number per line so schedules reconcile.';

CREATE TABLE acct.journal (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id  bigint NOT NULL REFERENCES core.rooftop(id),
  code        text NOT NULL,      -- 'SJ' sales, 'SVC' service, 'PTS' parts, 'CR' cash receipts, 'CD' cash disbursements, 'PR' payroll, 'GJ' general
  name        text NOT NULL,
  UNIQUE (rooftop_id, code)
);

CREATE TABLE acct.accounting_period (
  rooftop_id  bigint NOT NULL REFERENCES core.rooftop(id),
  period_start date NOT NULL,
  period_end   date NOT NULL,
  closed_at    timestamptz,
  closed_by    bigint REFERENCES core.app_user(id),
  PRIMARY KEY (rooftop_id, period_start),
  CHECK (period_end > period_start)
);
COMMENT ON TABLE acct.accounting_period IS 'Month-end periods. Once closed_at is set, postings dated inside the period are rejected.';

CREATE TABLE acct.journal_entry (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id      bigint NOT NULL REFERENCES core.rooftop(id),
  journal_id      bigint NOT NULL REFERENCES acct.journal(id),
  entry_number    text NOT NULL,
  posting_date    date NOT NULL,
  description     text NOT NULL,
  source_type     text NOT NULL CHECK (source_type IN ('deal','repair_order','counter_ticket','purchase_order','vendor_invoice','payment','payroll_run','manual','reversal')),
  source_id       bigint,
  reverses_entry_id bigint REFERENCES acct.journal_entry(id),
  posted_by       bigint REFERENCES core.app_user(id),
  posted_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (rooftop_id, entry_number)
);
CREATE INDEX journal_entry_date_idx ON acct.journal_entry (rooftop_id, posting_date);
CREATE INDEX journal_entry_source_idx ON acct.journal_entry (source_type, source_id);
COMMENT ON TABLE acct.journal_entry IS 'A balanced posting. Entries are never edited after posting; correct them with a reversing entry.';

CREATE TABLE acct.journal_line (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  journal_entry_id bigint NOT NULL REFERENCES acct.journal_entry(id) ON DELETE CASCADE,
  gl_account_id    bigint NOT NULL REFERENCES acct.gl_account(id),
  control_number   text,
  debit            numeric(14,2) NOT NULL DEFAULT 0 CHECK (debit  >= 0),
  credit           numeric(14,2) NOT NULL DEFAULT 0 CHECK (credit >= 0),
  memo             text,
  CHECK ((debit = 0) <> (credit = 0))          -- exactly one side
);
CREATE INDEX journal_line_account_idx ON acct.journal_line (gl_account_id, control_number);
CREATE INDEX journal_line_entry_idx ON acct.journal_line (journal_entry_id);

-- Every entry must balance, checked at COMMIT so lines can be inserted one by one.
CREATE OR REPLACE FUNCTION acct.check_entry_balanced() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  v_entry bigint := coalesce(NEW.journal_entry_id, OLD.journal_entry_id);
  v_dr numeric; v_cr numeric; v_lines int;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM acct.journal_entry WHERE id = v_entry) THEN
    RETURN NULL;   -- whole entry deleted
  END IF;
  SELECT coalesce(sum(debit),0), coalesce(sum(credit),0), count(*)
    INTO v_dr, v_cr, v_lines
    FROM acct.journal_line WHERE journal_entry_id = v_entry;
  IF v_lines < 2 OR v_dr <> v_cr THEN
    RAISE EXCEPTION 'Journal entry % is out of balance (debits %, credits %, % lines)', v_entry, v_dr, v_cr, v_lines
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NULL;
END $$;

CREATE CONSTRAINT TRIGGER journal_line_balanced
  AFTER INSERT OR UPDATE OR DELETE ON acct.journal_line
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION acct.check_entry_balanced();

-- Control accounts need a control number.
CREATE OR REPLACE FUNCTION acct.check_control_number() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.control_number IS NULL AND (SELECT is_control FROM acct.gl_account WHERE id = NEW.gl_account_id) THEN
    RAISE EXCEPTION 'Account % is a control account; control_number is required', NEW.gl_account_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER journal_line_control_number
  BEFORE INSERT OR UPDATE ON acct.journal_line
  FOR EACH ROW EXECUTE FUNCTION acct.check_control_number();

-- No posting into a closed period.
CREATE OR REPLACE FUNCTION acct.check_period_open() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM acct.accounting_period p
     WHERE p.rooftop_id = NEW.rooftop_id
       AND NEW.posting_date BETWEEN p.period_start AND p.period_end
       AND p.closed_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Period containing % is closed for rooftop %', NEW.posting_date, NEW.rooftop_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER journal_entry_period_open
  BEFORE INSERT OR UPDATE ON acct.journal_entry
  FOR EACH ROW EXECUTE FUNCTION acct.check_period_open();

-- Money received: customer payments, lender funding, warranty payments.
CREATE TABLE acct.receipt (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id      bigint NOT NULL REFERENCES core.rooftop(id),
  receipt_number  text NOT NULL,
  payer_type      text NOT NULL CHECK (payer_type IN ('customer','lender','manufacturer','fi_provider','other')),
  customer_id     bigint REFERENCES crm.customer(id),
  lender_id       bigint REFERENCES core.lender(id),
  applies_to_type text CHECK (applies_to_type IN ('deal','repair_order','counter_ticket','warranty_claim','other')),
  applies_to_id   bigint,
  method          text NOT NULL CHECK (method IN ('cash','check','card','ach','wire','other')),
  amount          numeric(12,2) NOT NULL CHECK (amount > 0),
  reference       text,                         -- check #, last 4, ACH trace
  received_at     timestamptz NOT NULL DEFAULT now(),
  received_by     bigint REFERENCES core.app_user(id),
  journal_entry_id bigint REFERENCES acct.journal_entry(id),
  UNIQUE (rooftop_id, receipt_number)
);
COMMENT ON TABLE acct.receipt IS 'Cash receipts. Card numbers are never stored; reference holds only a last-4 or processor id.';

CREATE TABLE acct.vendor_invoice (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id      bigint NOT NULL REFERENCES core.rooftop(id),
  vendor_id       bigint NOT NULL REFERENCES core.vendor(id),
  invoice_number  text NOT NULL,
  invoice_date    date NOT NULL,
  due_date        date NOT NULL,
  amount          numeric(12,2) NOT NULL CHECK (amount >= 0),
  status          text NOT NULL DEFAULT 'open' CHECK (status IN ('open','approved','paid','void')),
  purchase_order_id bigint REFERENCES parts.purchase_order(id),
  journal_entry_id bigint REFERENCES acct.journal_entry(id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (rooftop_id, vendor_id, invoice_number)
);

CREATE TABLE acct.vendor_payment (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id      bigint NOT NULL REFERENCES core.rooftop(id),
  vendor_id       bigint NOT NULL REFERENCES core.vendor(id),
  method          text NOT NULL CHECK (method IN ('check','ach','wire','card')),
  check_number    text,
  amount          numeric(12,2) NOT NULL CHECK (amount > 0),
  paid_on         date NOT NULL,
  journal_entry_id bigint REFERENCES acct.journal_entry(id)
);

CREATE TABLE acct.vendor_payment_application (
  vendor_payment_id bigint NOT NULL REFERENCES acct.vendor_payment(id) ON DELETE CASCADE,
  vendor_invoice_id bigint NOT NULL REFERENCES acct.vendor_invoice(id),
  amount            numeric(12,2) NOT NULL CHECK (amount > 0),
  PRIMARY KEY (vendor_payment_id, vendor_invoice_id)
);

-- >>> schema/70_payroll.sql
-- =============================================================================
-- DM Samurai DMS — 70 HR & Payroll: employees, time clock, pay plans,
--                  deal commissions, flat-rate tech pay, payroll runs
-- =============================================================================

CREATE TABLE hr.employee (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id       bigint NOT NULL REFERENCES core.rooftop(id),
  user_id          bigint UNIQUE REFERENCES core.app_user(id),   -- null for staff without a login (porters, detail)
  employee_number  text NOT NULL,
  first_name       text NOT NULL,
  last_name        text NOT NULL,
  department_id    bigint REFERENCES core.department(id),
  job_title        text NOT NULL,
  pay_type         text NOT NULL CHECK (pay_type IN ('hourly','salary','commission','salary_plus_commission','flat_rate','draw_against_commission')),
  hourly_rate      numeric(8,2) CHECK (hourly_rate >= 0),
  annual_salary    numeric(12,2) CHECK (annual_salary >= 0),
  flat_rate        numeric(8,2) CHECK (flat_rate >= 0),        -- technician pay per flag hour
  draw_amount      numeric(10,2) CHECK (draw_amount >= 0),     -- per pay period
  pay_frequency    text NOT NULL DEFAULT 'semi_monthly' CHECK (pay_frequency IN ('weekly','biweekly','semi_monthly','monthly')),
  hire_date        date NOT NULL,
  termination_date date,
  tax_profile_ref  text,           -- id in your payroll-tax provider; W-4 and bank data are not stored here
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  UNIQUE (rooftop_id, employee_number),
  CHECK (termination_date IS NULL OR termination_date >= hire_date),
  CHECK (pay_type <> 'flat_rate' OR flat_rate IS NOT NULL),
  CHECK (pay_type <> 'hourly' OR hourly_rate IS NOT NULL)
);
COMMENT ON TABLE hr.employee IS 'Staff on payroll. Tax withholding and direct-deposit details stay with the payroll-tax provider (tax_profile_ref).';

ALTER TABLE svc.ro_job    ADD CONSTRAINT ro_job_technician_fk    FOREIGN KEY (technician_id) REFERENCES hr.employee(id);
ALTER TABLE svc.tech_time ADD CONSTRAINT tech_time_technician_fk FOREIGN KEY (technician_id) REFERENCES hr.employee(id);

CREATE TABLE hr.time_punch (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  employee_id  bigint NOT NULL REFERENCES hr.employee(id),
  clock_in     timestamptz NOT NULL,
  clock_out    timestamptz,
  punch_type   text NOT NULL DEFAULT 'work' CHECK (punch_type IN ('work','break','lunch','training','pto')),
  edited_by    bigint REFERENCES core.app_user(id),
  edit_reason  text,
  CHECK (clock_out IS NULL OR clock_out > clock_in),
  CHECK (edited_by IS NULL OR edit_reason IS NOT NULL)
);
CREATE INDEX time_punch_employee_idx ON hr.time_punch (employee_id, clock_in DESC);

-- Commission and bonus plans. Tiers are kept as JSON so plans can vary freely:
-- {"basis":"front_gross","tiers":[{"from":0,"to":1500,"pct":20},{"from":1500,"pct":25}],"mini":150,"per_unit_bonus":[{"units":12,"amount":500}]}
CREATE TABLE hr.pay_plan (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id    bigint NOT NULL REFERENCES core.rooftop(id),
  name          text NOT NULL,
  plan_role     text NOT NULL CHECK (plan_role IN ('salesperson','sales_manager','fi_manager','service_advisor','technician','parts','other')),
  rules         jsonb NOT NULL,
  effective_from date NOT NULL,
  effective_to  date,
  UNIQUE (rooftop_id, name, effective_from)
);

CREATE TABLE hr.employee_pay_plan (
  employee_id  bigint NOT NULL REFERENCES hr.employee(id) ON DELETE CASCADE,
  pay_plan_id  bigint NOT NULL REFERENCES hr.pay_plan(id),
  effective_from date NOT NULL,
  effective_to date,
  PRIMARY KEY (employee_id, pay_plan_id, effective_from)
);

CREATE TABLE hr.payroll_run (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id    bigint NOT NULL REFERENCES core.rooftop(id),
  period_start  date NOT NULL,
  period_end    date NOT NULL,
  pay_date      date NOT NULL,
  status        text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','exported','paid','void')),
  approved_by   bigint REFERENCES core.app_user(id),
  approved_at   timestamptz,
  journal_entry_id bigint REFERENCES acct.journal_entry(id),
  UNIQUE (rooftop_id, period_start, period_end),
  CHECK (period_end >= period_start AND pay_date >= period_end)
);

-- Commission earned on a deal by each person (salesperson split, managers, F&I).
CREATE TABLE hr.deal_commission (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  deal_id         bigint NOT NULL REFERENCES sales.deal(id),
  employee_id     bigint NOT NULL REFERENCES hr.employee(id),
  commission_role text NOT NULL CHECK (commission_role IN ('salesperson','sales_manager','fi_manager','spiff')),
  split_percent   numeric(5,2) NOT NULL DEFAULT 100 CHECK (split_percent > 0 AND split_percent <= 100),
  gross_basis     numeric(12,2),
  amount          numeric(10,2) NOT NULL,           -- may be negative for chargebacks
  is_chargeback   boolean NOT NULL DEFAULT false,
  payroll_run_id  bigint REFERENCES hr.payroll_run(id),
  calculated_at   timestamptz NOT NULL DEFAULT now(),
  UNIQUE (deal_id, employee_id, commission_role, is_chargeback)
);

CREATE TABLE hr.payroll_item (
  id              bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  payroll_run_id  bigint NOT NULL REFERENCES hr.payroll_run(id) ON DELETE CASCADE,
  employee_id     bigint NOT NULL REFERENCES hr.employee(id),
  item_type       text NOT NULL CHECK (item_type IN ('regular','overtime','salary','flat_rate','commission','spiff','bonus','draw','draw_recovery','pto','deduction','reimbursement')),
  hours           numeric(8,2),
  rate            numeric(10,4),
  amount          numeric(12,2) NOT NULL,
  source_type     text CHECK (source_type IN ('time_punch','ro_job','deal_commission','manual')),
  source_id       bigint,
  memo            text
);
CREATE INDEX payroll_item_run_idx ON hr.payroll_item (payroll_run_id, employee_id);
COMMENT ON TABLE hr.payroll_item IS 'Gross pay lines for a run. Withholding and net pay are calculated by the payroll-tax provider.';

-- >>> schema/80_triggers_audit.sql
-- =============================================================================
-- DM Samurai DMS — 80 Business triggers and audit trail
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Audit log
-- -----------------------------------------------------------------------------
CREATE TABLE audit.change_log (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name  text NOT NULL,
  row_id      bigint,
  action      text NOT NULL CHECK (action IN ('INSERT','UPDATE','DELETE')),
  changed_by  bigint,                 -- from SET app.user_id
  changed_at  timestamptz NOT NULL DEFAULT now(),
  old_row     jsonb,
  new_row     jsonb,
  changed_fields text[]
);
CREATE INDEX change_log_row_idx ON audit.change_log (table_name, row_id, changed_at DESC);
COMMENT ON TABLE audit.change_log IS 'Who changed what and when on sensitive tables (deals, prices, customers, GL, payroll). Insert-only.';

CREATE OR REPLACE FUNCTION audit.log_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, audit AS $$
DECLARE
  v_old jsonb; v_new jsonb; v_fields text[];
BEGIN
  IF TG_OP IN ('UPDATE','DELETE') THEN v_old := to_jsonb(OLD); END IF;
  IF TG_OP IN ('INSERT','UPDATE') THEN v_new := to_jsonb(NEW); END IF;
  IF TG_OP = 'UPDATE' THEN
    SELECT array_agg(k ORDER BY k) INTO v_fields
      FROM jsonb_object_keys(v_new) k
     WHERE k <> 'updated_at' AND v_new -> k IS DISTINCT FROM v_old -> k;
    IF v_fields IS NULL THEN RETURN NEW; END IF;   -- nothing meaningful changed
  END IF;
  INSERT INTO audit.change_log (table_name, row_id, action, changed_by, old_row, new_row, changed_fields)
  VALUES (TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
          coalesce((v_new ->> 'id')::bigint, (v_old ->> 'id')::bigint),
          TG_OP,
          nullif(current_setting('app.user_id', true), '')::bigint,
          v_old, v_new, v_fields);
  RETURN coalesce(NEW, OLD);
END $$;

-- Credit applications are audited without the encrypted SSN in the log.
CREATE OR REPLACE FUNCTION audit.log_credit_app() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, audit AS $$
BEGIN
  INSERT INTO audit.change_log (table_name, row_id, action, changed_by, old_row, new_row)
  VALUES ('sales.credit_application', coalesce(NEW.id, OLD.id), TG_OP,
          nullif(current_setting('app.user_id', true), '')::bigint,
          CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) - 'ssn_encrypted' END,
          CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) - 'ssn_encrypted' END);
  RETURN coalesce(NEW, OLD);
END $$;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'sales.deal','sales.deal_trade','sales.deal_fee','sales.deal_rebate','sales.deal_addon',
    'sales.deal_fi_product','sales.lender_submission',
    'inv.inventory_unit','crm.customer',
    'acct.journal_entry','acct.journal_line','acct.receipt','acct.vendor_invoice','acct.vendor_payment',
    'hr.employee','hr.deal_commission','hr.payroll_item','hr.time_punch',
    'core.app_user','core.user_rooftop_role'
  ] LOOP
    EXECUTE format('CREATE TRIGGER audit_%s AFTER INSERT OR UPDATE OR DELETE ON %s FOR EACH ROW EXECUTE FUNCTION audit.log_change()',
                   replace(t, '.', '_'), t);
  END LOOP;
END $$;

CREATE TRIGGER audit_sales_credit_application
  AFTER INSERT OR UPDATE OR DELETE ON sales.credit_application
  FOR EACH ROW EXECUTE FUNCTION audit.log_credit_app();

-- -----------------------------------------------------------------------------
-- Inventory: price history
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION inv.record_price_change() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.list_price IS DISTINCT FROM OLD.list_price THEN
    INSERT INTO inv.price_change (inventory_unit_id, price_field, old_price, new_price, changed_by)
    VALUES (NEW.id, 'list_price', OLD.list_price, NEW.list_price, core.current_user_id());
  END IF;
  IF NEW.internet_price IS DISTINCT FROM OLD.internet_price THEN
    INSERT INTO inv.price_change (inventory_unit_id, price_field, old_price, new_price, changed_by)
    VALUES (NEW.id, 'internet_price', OLD.internet_price, NEW.internet_price, core.current_user_id());
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER inventory_unit_price_history
  AFTER UPDATE OF list_price, internet_price ON inv.inventory_unit
  FOR EACH ROW EXECUTE FUNCTION inv.record_price_change();

-- -----------------------------------------------------------------------------
-- Parts: apply stock movements to on-hand quantity and average cost
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION parts.apply_stock_movement() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  v_qty numeric; v_cost numeric;
BEGIN
  SELECT qty_on_hand, unit_cost INTO v_qty, v_cost FROM parts.part WHERE id = NEW.part_id FOR UPDATE;
  UPDATE parts.part SET
    qty_on_hand = v_qty + NEW.quantity,
    -- moving-average cost on receipts
    unit_cost = CASE WHEN NEW.movement_type IN ('receipt','transfer_in') AND v_qty + NEW.quantity > 0
                     THEN round(((greatest(v_qty,0) * v_cost) + (NEW.quantity * NEW.unit_cost)) / (greatest(v_qty,0) + NEW.quantity), 2)
                     ELSE unit_cost END,
    last_received_on = CASE WHEN NEW.movement_type = 'receipt' THEN NEW.occurred_at::date ELSE last_received_on END,
    last_sold_on     = CASE WHEN NEW.movement_type IN ('ro_issue','counter_sale') THEN NEW.occurred_at::date ELSE last_sold_on END
  WHERE id = NEW.part_id;
  RETURN NEW;
END $$;
CREATE TRIGGER stock_movement_apply
  AFTER INSERT ON parts.stock_movement
  FOR EACH ROW EXECUTE FUNCTION parts.apply_stock_movement();

-- Stock movements are a ledger: no edits or deletes, post a correcting movement instead.
CREATE OR REPLACE FUNCTION core.forbid_change() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION '% rows cannot be changed or deleted; post a correcting row instead', TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME
    USING ERRCODE = 'check_violation';
END $$;
CREATE TRIGGER stock_movement_immutable BEFORE UPDATE OR DELETE ON parts.stock_movement
  FOR EACH ROW EXECUTE FUNCTION core.forbid_change();
CREATE TRIGGER change_log_immutable BEFORE UPDATE OR DELETE ON audit.change_log
  FOR EACH ROW EXECUTE FUNCTION core.forbid_change();

-- -----------------------------------------------------------------------------
-- Deals: keep the inventory unit's status in step with the deal stage
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION sales.sync_unit_status() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.stage IS NOT DISTINCT FROM OLD.stage THEN
    RETURN NEW;
  END IF;
  IF NEW.stage = 'contracting' THEN
    UPDATE inv.inventory_unit SET status = 'hold'
     WHERE id = NEW.inventory_unit_id AND status IN ('available','in_recon');
  ELSIF NEW.stage = 'funded' THEN
    UPDATE inv.inventory_unit SET status = 'sold', sold_on = coalesce(NEW.contract_date, current_date)
     WHERE id = NEW.inventory_unit_id AND status NOT IN ('delivered');
  ELSIF NEW.stage = 'delivered' THEN
    UPDATE inv.inventory_unit SET status = 'delivered', sold_on = coalesce(sold_on, NEW.contract_date, current_date)
     WHERE id = NEW.inventory_unit_id;
  ELSIF NEW.stage IN ('voided','unwound') THEN
    UPDATE inv.inventory_unit SET status = 'available', sold_on = NULL
     WHERE id = NEW.inventory_unit_id AND status IN ('hold','sold','delivered');
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER deal_sync_unit_status
  AFTER INSERT OR UPDATE OF stage ON sales.deal
  FOR EACH ROW EXECUTE FUNCTION sales.sync_unit_status();

-- -----------------------------------------------------------------------------
-- updated_at on every table that has the column
-- -----------------------------------------------------------------------------
DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT table_schema, table_name FROM information_schema.columns
     WHERE column_name = 'updated_at'
       AND table_schema IN ('core','inv','crm','parts','svc','sales','acct','hr')
  LOOP
    EXECUTE format('CREATE TRIGGER touch_updated_at BEFORE UPDATE ON %I.%I FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at()',
                   r.table_schema, r.table_name);
  END LOOP;
END $$;

-- >>> schema/90_views.sql
-- =============================================================================
-- DM Samurai DMS — 90 Views: the queries behind the app's screens and reports
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Inventory
-- -----------------------------------------------------------------------------

-- Total cost of a unit: acquisition + completed recon.
CREATE VIEW inv.v_unit_cost AS
SELECT u.id AS inventory_unit_id,
       u.acquisition_cost,
       coalesce(sum(r.actual_cost) FILTER (WHERE r.status = 'done'), 0) AS recon_cost,
       u.acquisition_cost + coalesce(sum(r.actual_cost) FILTER (WHERE r.status = 'done'), 0) AS total_cost
  FROM inv.inventory_unit u
  LEFT JOIN inv.recon_item r ON r.inventory_unit_id = u.id
 GROUP BY u.id;

-- The Inventory screen's table.
CREATE VIEW inv.v_inventory_list AS
SELECT u.id,
       u.rooftop_id,
       u.stock_number,
       u.condition,
       u.status,
       v.vin,
       right(v.vin, 8)                                   AS vin_last8,
       v.model_year, v.make, v.model, v.trim,
       concat_ws(' ', v.model_year, v.make, v.model, v.trim) AS vehicle_description,
       v.exterior_color,
       u.odometer,
       u.in_stock_on,
       CASE WHEN u.in_stock_on IS NOT NULL AND u.status IN ('in_recon','available','hold')
            THEN current_date - u.in_stock_on END        AS days_in_stock,
       -- Status shown in the Age column badge
       CASE
         WHEN u.status IN ('ordered','in_transit') THEN 'In transit'
         WHEN u.status IN ('sold','delivered')     THEN 'Sold'
         WHEN u.status = 'hold'                    THEN 'Hold'
         WHEN current_date - u.in_stock_on = 1 THEN '1 day'
         ELSE (current_date - u.in_stock_on) || ' days'
       END                                               AS age_label,
       CASE
         WHEN u.status IN ('ordered','in_transit')  THEN 'info'
         WHEN u.status IN ('sold','delivered')      THEN 'success'
         WHEN current_date - u.in_stock_on > 60     THEN 'danger'
         WHEN current_date - u.in_stock_on > 30     THEN 'warning'
         ELSE 'neutral'
       END                                               AS age_tone,
       coalesce(u.internet_price, u.list_price)          AS price,
       u.msrp,
       c.total_cost,
       (SELECT url FROM inv.unit_photo p WHERE p.inventory_unit_id = u.id AND p.is_primary) AS photo_url
  FROM inv.inventory_unit u
  JOIN inv.vehicle v ON v.id = u.vehicle_id
  JOIN inv.v_unit_cost c ON c.inventory_unit_id = u.id;
COMMENT ON VIEW inv.v_inventory_list IS 'Rows for the Inventory screen and vehicle cards. age_tone maps to badge theme: neutral ≤30 days, warning 31–60, danger 61+.';

-- KPI tiles on the Inventory screen.
CREATE VIEW inv.v_inventory_kpis AS
WITH stock AS (
  SELECT rooftop_id,
         count(*) FILTER (WHERE status IN ('in_recon','available','hold'))                                  AS units_in_stock,
         count(*) FILTER (WHERE status IN ('in_recon','available','hold') AND current_date - in_stock_on > 60) AS units_over_60_days,
         count(*) FILTER (WHERE status IN ('ordered','in_transit'))                                          AS units_in_transit
    FROM inv.inventory_unit GROUP BY rooftop_id
), sales30 AS (
  SELECT d.rooftop_id, count(*) AS retail_units_30d
    FROM sales.deal d
   WHERE d.sale_type = 'retail' AND d.stage IN ('funded','delivered')
     AND d.contract_date >= current_date - 30
   GROUP BY d.rooftop_id
)
SELECT s.rooftop_id, s.units_in_stock, s.units_over_60_days, s.units_in_transit,
       coalesce(x.retail_units_30d, 0) AS retail_units_30d,
       CASE WHEN coalesce(x.retail_units_30d, 0) = 0 THEN NULL
            ELSE round(s.units_in_stock / (x.retail_units_30d / 30.0)) END AS days_supply
  FROM stock s LEFT JOIN sales30 x USING (rooftop_id);
COMMENT ON VIEW inv.v_inventory_kpis IS 'Days supply = units in stock ÷ average retail units sold per day over the last 30 days.';

-- -----------------------------------------------------------------------------
-- Sales
-- -----------------------------------------------------------------------------

-- Every money figure on the Deal screen's summary card, plus gross.
CREATE VIEW sales.v_deal_summary AS
WITH t AS (SELECT deal_id, sum(allowance) allowance, sum(acv) acv, sum(payoff_amount) payoff FROM sales.deal_trade GROUP BY deal_id),
     f AS (SELECT deal_id,
                  sum(amount) FILTER (WHERE fee_type = 'doc')  AS doc_fee,
                  sum(amount) FILTER (WHERE is_government)     AS government_fees,
                  sum(amount) FILTER (WHERE fee_type = 'other_dealer') AS other_dealer_fees
             FROM sales.deal_fee GROUP BY deal_id),
     r AS (SELECT deal_id, sum(amount) FILTER (WHERE rebate_type <> 'dealer_cash') AS customer_rebates FROM sales.deal_rebate GROUP BY deal_id),
     a AS (SELECT deal_id, sum(price) price, sum(cost) cost FROM sales.deal_addon GROUP BY deal_id),
     p AS (SELECT deal_id, sum(price) price, sum(cost) cost FROM sales.deal_fi_product WHERE status = 'sold' GROUP BY deal_id),
     w AS (SELECT deal_id, sum(cost) cost FROM sales.we_owe GROUP BY deal_id)
SELECT d.id AS deal_id,
       d.rooftop_id,
       d.deal_number,
       d.stage,
       d.deal_type,
       d.selling_price,
       d.dealer_discount,
       coalesce(a.price, 0)              AS addons_total,
       coalesce(t.allowance, 0)          AS trade_allowance,
       coalesce(t.payoff, 0)             AS trade_payoff,
       coalesce(f.doc_fee, 0)            AS doc_fee,
       coalesce(f.government_fees, 0)   AS government_fees,
       d.tax_amount,
       d.tax_amount + coalesce(f.government_fees, 0) AS tax_and_title,
       coalesce(r.customer_rebates, 0)   AS rebates,
       d.cash_down,
       coalesce(p.price, 0)              AS fi_products_total,
       -- What the customer owes / finances
       d.selling_price - d.dealer_discount + coalesce(a.price,0)
         - coalesce(t.allowance,0) + coalesce(t.payoff,0)
         + coalesce(f.doc_fee,0) + coalesce(f.government_fees,0) + coalesce(f.other_dealer_fees,0)
         + d.tax_amount + coalesce(p.price,0)
         - coalesce(r.customer_rebates,0) - d.cash_down                AS amount_financed,
       d.apr, d.buy_rate, d.term_months, d.payment_amount,
       -- Gross
       c.total_cost                                                     AS vehicle_cost,
       coalesce(t.allowance,0) - coalesce(t.acv,0)                      AS trade_overallowance,
       d.selling_price - d.dealer_discount - c.total_cost
         + coalesce(a.price,0) - coalesce(a.cost,0)
         - (coalesce(t.allowance,0) - coalesce(t.acv,0))
         - coalesce(w.cost,0)                                           AS front_gross,
       coalesce(p.price,0) - coalesce(p.cost,0) + d.finance_reserve     AS back_gross
  FROM sales.deal d
  JOIN inv.v_unit_cost c ON c.inventory_unit_id = d.inventory_unit_id
  LEFT JOIN t ON t.deal_id = d.id
  LEFT JOIN f ON f.deal_id = d.id
  LEFT JOIN r ON r.deal_id = d.id
  LEFT JOIN a ON a.deal_id = d.id
  LEFT JOIN p ON p.deal_id = d.id
  LEFT JOIN w ON w.deal_id = d.id;
COMMENT ON VIEW sales.v_deal_summary IS 'Front gross = price − discount − unit cost + add-on profit − trade over-allowance − we-owe cost (doc fee excluded). Back gross = F&I product profit + finance reserve.';

-- The deal pipeline table (Deal · Customer · Vehicle · Stage · Salesperson · Front gross).
CREATE VIEW sales.v_deal_pipeline AS
SELECT d.id AS deal_id,
       d.rooftop_id,
       d.deal_number,
       concat_ws(' ', b.first_name, b.last_name) AS customer_name,
       concat_ws(' ', v.model_year, v.model, v.trim) AS vehicle,
       u.stock_number,
       d.stage,
       CASE
         WHEN d.stage = 'contracting' AND EXISTS (
              SELECT 1 FROM sales.lender_submission ls
               WHERE ls.deal_id = d.id AND ls.contract_status = 'rejected') THEN 'Contract rejected'
         WHEN d.stage = 'fi' THEN 'In F&I'
         ELSE initcap(replace(d.stage, '_', ' '))
       END AS stage_label,
       CASE
         WHEN d.stage IN ('funded','delivered') THEN 'success'
         WHEN d.stage IN ('voided','unwound') THEN 'danger'
         WHEN d.stage = 'contracting' AND EXISTS (
              SELECT 1 FROM sales.lender_submission ls
               WHERE ls.deal_id = d.id AND ls.contract_status = 'rejected') THEN 'danger'
         WHEN d.stage IN ('fi','contracting','credit_app') THEN 'warning'
         ELSE 'neutral'
       END AS stage_tone,
       sp.display_name AS salesperson,
       s.front_gross,
       s.back_gross,
       d.created_at
  FROM sales.deal d
  JOIN crm.customer b ON b.id = d.buyer_id
  JOIN inv.inventory_unit u ON u.id = d.inventory_unit_id
  JOIN inv.vehicle v ON v.id = u.vehicle_id
  LEFT JOIN core.app_user sp ON sp.id = d.salesperson_id
  JOIN sales.v_deal_summary s ON s.deal_id = d.id;

-- Contracts in transit: delivered/contracted finance deals not yet funded.
CREATE VIEW sales.v_contracts_in_transit AS
SELECT d.rooftop_id, d.deal_number, l.name AS lender, d.contract_date,
       current_date - d.contract_date AS days_out,
       s.amount_financed
  FROM sales.deal d
  JOIN sales.v_deal_summary s ON s.deal_id = d.id
  LEFT JOIN core.lender l ON l.id = d.lender_id
 WHERE d.deal_type IN ('finance','lease')
   AND d.contract_date IS NOT NULL
   AND d.funded_at IS NULL
   AND d.stage NOT IN ('voided','unwound');

-- Sales KPI tiles (month to date).
CREATE VIEW sales.v_sales_kpis_mtd AS
SELECT d.rooftop_id,
       count(*)                                    AS units_sold_mtd,
       round(avg(s.front_gross), 2)                AS front_gross_per_unit,
       round(avg(s.back_gross), 2)                 AS back_gross_per_unit,
       sum(s.front_gross + s.back_gross)           AS total_gross_mtd
  FROM sales.deal d
  JOIN sales.v_deal_summary s ON s.deal_id = d.id
 WHERE d.stage IN ('funded','delivered')
   AND d.contract_date >= date_trunc('month', current_date)
 GROUP BY d.rooftop_id;

-- -----------------------------------------------------------------------------
-- Service
-- -----------------------------------------------------------------------------
CREATE VIEW svc.v_ro_totals AS
WITH j AS (
  SELECT ro_job.repair_order_id, ro_job.pay_type,
         sum(ro_job.labor_amount) AS labor, sum(ro_job.hours_sold) AS hours
    FROM svc.ro_job WHERE status <> 'declined' GROUP BY 1, 2
), p AS (
  SELECT jb.repair_order_id, jb.pay_type,
         round(sum(rp.quantity * rp.unit_price), 2) AS parts_sale, round(sum(rp.quantity * rp.unit_cost), 2) AS parts_cost
    FROM svc.ro_part rp JOIN svc.ro_job jb ON jb.id = rp.ro_job_id
   WHERE jb.status <> 'declined' GROUP BY 1, 2
), s AS (
  SELECT jb.repair_order_id, sum(sb.price) price, sum(sb.cost) cost
    FROM svc.ro_sublet sb JOIN svc.ro_job jb ON jb.id = sb.ro_job_id
   WHERE jb.status <> 'declined' GROUP BY 1
)
SELECT ro.id AS repair_order_id, ro.rooftop_id, ro.ro_number, ro.status,
       coalesce(sum(j.labor) FILTER (WHERE j.pay_type = 'customer'), 0)  AS customer_labor,
       coalesce(sum(j.labor) FILTER (WHERE j.pay_type = 'warranty'), 0)  AS warranty_labor,
       coalesce(sum(j.labor) FILTER (WHERE j.pay_type = 'internal'), 0)  AS internal_labor,
       coalesce(sum(j.hours), 0)                                          AS hours_sold,
       coalesce((SELECT sum(parts_sale) FROM p WHERE p.repair_order_id = ro.id), 0) AS parts_sale,
       coalesce((SELECT sum(parts_cost) FROM p WHERE p.repair_order_id = ro.id), 0) AS parts_cost,
       coalesce((SELECT price FROM s WHERE s.repair_order_id = ro.id), 0) AS sublet_sale,
       ro.shop_supplies + ro.hazmat_fee AS fees,
       ro.discount_amount,
       ro.tax_amount,
       coalesce(sum(j.labor), 0)
         + coalesce((SELECT sum(parts_sale) FROM p WHERE p.repair_order_id = ro.id), 0)
         + coalesce((SELECT price FROM s WHERE s.repair_order_id = ro.id), 0)
         + ro.shop_supplies + ro.hazmat_fee - ro.discount_amount + ro.tax_amount AS ro_total
  FROM svc.repair_order ro
  LEFT JOIN j ON j.repair_order_id = ro.id
 GROUP BY ro.id;

-- Technician productivity: flag hours sold vs. clock hours worked on jobs.
CREATE VIEW svc.v_tech_efficiency AS
SELECT e.id AS technician_id, e.rooftop_id,
       e.first_name || ' ' || e.last_name AS technician,
       date_trunc('week', tt.clock_in)::date AS week_of,
       round(sum(extract(epoch FROM (coalesce(tt.clock_out, now()) - tt.clock_in)) / 3600)::numeric, 2) AS clock_hours,
       (SELECT coalesce(sum(j.hours_sold), 0) FROM svc.ro_job j
          JOIN svc.repair_order ro ON ro.id = j.repair_order_id
         WHERE j.technician_id = e.id AND j.status = 'completed'
           AND date_trunc('week', ro.opened_at) = date_trunc('week', min(tt.clock_in))) AS flag_hours
  FROM hr.employee e
  JOIN svc.tech_time tt ON tt.technician_id = e.id
 GROUP BY e.id, date_trunc('week', tt.clock_in);

-- -----------------------------------------------------------------------------
-- Accounting
-- -----------------------------------------------------------------------------
CREATE VIEW acct.v_trial_balance AS
SELECT a.rooftop_id, a.account_number, a.name, a.account_type,
       coalesce(sum(l.debit), 0)  AS total_debits,
       coalesce(sum(l.credit), 0) AS total_credits,
       CASE WHEN a.normal_balance = 'debit'
            THEN coalesce(sum(l.debit), 0) - coalesce(sum(l.credit), 0)
            ELSE coalesce(sum(l.credit), 0) - coalesce(sum(l.debit), 0) END AS balance
  FROM acct.gl_account a
  LEFT JOIN acct.journal_line l ON l.gl_account_id = a.id
 GROUP BY a.id;

-- Schedule for any control account: open balance by control number (stock #, deal #…).
CREATE VIEW acct.v_control_schedule AS
SELECT a.rooftop_id, a.account_number, a.name AS account_name, l.control_number,
       CASE WHEN a.normal_balance = 'debit' THEN sum(l.debit) - sum(l.credit)
            ELSE sum(l.credit) - sum(l.debit) END AS balance,
       min(e.posting_date) AS first_posted, max(e.posting_date) AS last_posted
  FROM acct.journal_line l
  JOIN acct.gl_account a ON a.id = l.gl_account_id
  JOIN acct.journal_entry e ON e.id = l.journal_entry_id
 WHERE a.is_control
 GROUP BY a.rooftop_id, a.account_number, a.name, a.normal_balance, l.control_number
HAVING sum(l.debit) - sum(l.credit) <> 0;

-- -----------------------------------------------------------------------------
-- CRM
-- -----------------------------------------------------------------------------
CREATE VIEW crm.v_lead_response AS
SELECT l.rooftop_id, ls.name AS source, l.id AS lead_id, l.status,
       l.received_at, l.first_response_at,
       round(extract(epoch FROM (l.first_response_at - l.received_at)) / 60) AS minutes_to_first_response
  FROM crm.lead l LEFT JOIN crm.lead_source ls ON ls.id = l.lead_source_id;

-- >>> schema/95_security_rls.sql
-- =============================================================================
-- DM Samurai DMS — 95 Database roles and row-level security (multi-store access)
--
-- The app connects as dms_app and, at the start of each request, runs:
--   SET LOCAL app.user_id = '<user id>';
--   SET LOCAL app.rooftop_ids = '1,2';   -- stores this user may access
-- Row-level security then hides other stores' rows. The schema owner and
-- dms_admin bypass RLS (migrations, back-office jobs).
-- =============================================================================

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'dms_app')      THEN CREATE ROLE dms_app NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'dms_readonly') THEN CREATE ROLE dms_readonly NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'dms_admin')    THEN CREATE ROLE dms_admin NOLOGIN BYPASSRLS; END IF;
END $$;

GRANT USAGE ON SCHEMA core, inv, crm, parts, svc, sales, acct, hr, audit TO dms_app, dms_readonly, dms_admin;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA core, inv, crm, parts, svc, sales, acct, hr TO dms_app, dms_admin;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA core, inv, crm, parts, svc, sales, acct, hr TO dms_app, dms_admin;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA core, sales TO dms_app, dms_admin;
GRANT SELECT ON ALL TABLES IN SCHEMA core, inv, crm, parts, svc, sales, acct, hr TO dms_readonly;
GRANT SELECT ON audit.change_log TO dms_admin, dms_readonly;
-- The app may read the audit log but never write or alter it directly (triggers write it).
GRANT SELECT ON audit.change_log TO dms_app;
-- Encrypted SSNs: the read-only/reporting role never sees them.
REVOKE SELECT ON sales.credit_application FROM dms_readonly;
GRANT SELECT (id, deal_id, customer_id, applicant_role, ssn_last4, housing_status, employer_name,
              employment_months, gross_monthly_income, credit_score, credit_pulled_at, created_at)
  ON sales.credit_application TO dms_readonly;

-- Rooftops the current session may see.
CREATE OR REPLACE FUNCTION core.session_rooftop_ids() RETURNS bigint[]
LANGUAGE sql STABLE AS $$
  SELECT coalesce(string_to_array(nullif(current_setting('app.rooftop_ids', true), ''), ',')::bigint[], '{}')
$$;
GRANT EXECUTE ON FUNCTION core.session_rooftop_ids() TO dms_app, dms_readonly;

-- Enable RLS on every table with a rooftop_id column.
DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT c.table_schema, c.table_name
      FROM information_schema.columns c
      JOIN information_schema.tables t USING (table_schema, table_name)
     WHERE c.column_name = 'rooftop_id' AND t.table_type = 'BASE TABLE'
       AND c.table_schema IN ('core','inv','crm','parts','svc','sales','acct','hr')
  LOOP
    EXECUTE format('ALTER TABLE %I.%I ENABLE ROW LEVEL SECURITY', r.table_schema, r.table_name);
    EXECUTE format($p$CREATE POLICY rooftop_isolation ON %I.%I
                     USING (rooftop_id = ANY (core.session_rooftop_ids()))
                     WITH CHECK (rooftop_id = ANY (core.session_rooftop_ids()))$p$,
                   r.table_schema, r.table_name);
  END LOOP;
END $$;

-- Views run with the caller's permissions so RLS applies through them.
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT schemaname, viewname FROM pg_views
            WHERE schemaname IN ('inv','sales','svc','acct','crm')
  LOOP
    EXECUTE format('ALTER VIEW %I.%I SET (security_invoker = true)', r.schemaname, r.viewname);
    EXECUTE format('GRANT SELECT ON %I.%I TO dms_app, dms_readonly, dms_admin', r.schemaname, r.viewname);
  END LOOP;
END $$;

-- Group-level tables (shared by all stores in a dealer group): customers, lenders, vendors, users.
--   SET LOCAL app.dealer_group_id = '<group id>';
CREATE OR REPLACE FUNCTION core.session_dealer_group_id() RETURNS bigint
LANGUAGE sql STABLE AS $$
  SELECT nullif(current_setting('app.dealer_group_id', true), '')::bigint
$$;
GRANT EXECUTE ON FUNCTION core.session_dealer_group_id() TO dms_app, dms_readonly;

DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT c.table_schema, c.table_name
      FROM information_schema.columns c
      JOIN information_schema.tables t USING (table_schema, table_name)
     WHERE c.column_name = 'dealer_group_id' AND t.table_type = 'BASE TABLE'
       AND c.table_schema IN ('core','crm')
       AND NOT EXISTS (SELECT 1 FROM information_schema.columns x
                        WHERE x.table_schema = c.table_schema AND x.table_name = c.table_name AND x.column_name = 'rooftop_id')
  LOOP
    EXECUTE format('ALTER TABLE %I.%I ENABLE ROW LEVEL SECURITY', r.table_schema, r.table_name);
    EXECUTE format($p$CREATE POLICY group_isolation ON %I.%I
                     USING (dealer_group_id = core.session_dealer_group_id())
                     WITH CHECK (dealer_group_id = core.session_dealer_group_id())$p$,
                   r.table_schema, r.table_name);
  END LOOP;
END $$;

-- Child tables inherit visibility from their parent row. Because the parent has RLS
-- itself, "the parent row exists" is only true for parents this session may see.
DO $$
DECLARE
  r record;
  -- (child FK column, parent table) in priority order
  parents text[][] := ARRAY[
    ARRAY['deal_id',           'sales.deal'],
    ARRAY['repair_order_id',   'svc.repair_order'],
    ARRAY['ro_job_id',         'svc.ro_job'],
    ARRAY['journal_entry_id',  'acct.journal_entry'],
    ARRAY['inventory_unit_id', 'inv.inventory_unit'],
    ARRAY['purchase_order_id', 'parts.purchase_order'],
    ARRAY['counter_ticket_id', 'parts.counter_ticket'],
    ARRAY['payroll_run_id',    'hr.payroll_run'],
    ARRAY['part_id',           'parts.part'],
    ARRAY['employee_id',       'hr.employee'],
    ARRAY['customer_id',       'crm.customer'],
    ARRAY['vendor_payment_id', 'acct.vendor_payment'],
    ARRAY['role_id',           NULL]   -- stop: role tables are global
  ];
  p text[];
BEGIN
  FOR r IN
    SELECT t.table_schema, t.table_name
      FROM information_schema.tables t
     WHERE t.table_type = 'BASE TABLE'
       AND t.table_schema IN ('inv','crm','parts','svc','sales','acct','hr')
       AND NOT EXISTS (SELECT 1 FROM information_schema.columns x
                        WHERE x.table_schema = t.table_schema AND x.table_name = t.table_name
                          AND x.column_name IN ('rooftop_id','dealer_group_id'))
  LOOP
    FOREACH p SLICE 1 IN ARRAY parents LOOP
      IF EXISTS (SELECT 1 FROM information_schema.columns x
                  WHERE x.table_schema = r.table_schema AND x.table_name = r.table_name AND x.column_name = p[1]) THEN
        EXIT WHEN p[2] IS NULL;
        EXECUTE format('ALTER TABLE %I.%I ENABLE ROW LEVEL SECURITY', r.table_schema, r.table_name);
        EXECUTE format($q$CREATE POLICY parent_isolation ON %I.%I
                         USING (EXISTS (SELECT 1 FROM %s par WHERE par.id = %I))
                         WITH CHECK (EXISTS (SELECT 1 FROM %s par WHERE par.id = %I))$q$,
                       r.table_schema, r.table_name, p[2], p[1], p[2], p[1]);
        EXIT;
      END IF;
    END LOOP;
  END LOOP;
END $$;

COMMIT;
