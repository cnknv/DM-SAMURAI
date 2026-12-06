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
