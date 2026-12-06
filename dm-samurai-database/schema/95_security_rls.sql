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
