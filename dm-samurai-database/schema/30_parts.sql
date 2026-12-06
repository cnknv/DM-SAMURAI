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
