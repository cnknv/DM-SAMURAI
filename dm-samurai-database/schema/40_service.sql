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
