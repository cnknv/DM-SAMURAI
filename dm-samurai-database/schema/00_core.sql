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
