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
