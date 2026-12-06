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
