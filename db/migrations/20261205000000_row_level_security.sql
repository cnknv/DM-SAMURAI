-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Tenant isolation. The API/worker run every request in a transaction that does
--   SET LOCAL app.dealership_id = '<uuid>'
-- and connect as dmsamurai_app (not the owner), so these policies apply to them.
-- With no dealership set, tenant tables look empty. The owner (migrations, backups) is not affected.
-- db/tests/rls_test.sql checks every table here is covered.

-- NULLIF: after a SET LOCAL ends, the setting reads '' (not NULL) for the rest of the session
CREATE FUNCTION platform.current_dealership_id() RETURNS uuid
  LANGUAGE sql STABLE
  AS $$ SELECT NULLIF(current_setting('app.dealership_id', true), '')::uuid $$;

-- SECURITY DEFINER: reads platform.dealership without its own policy (which calls this function)
CREATE FUNCTION platform.current_organization_id() RETURNS uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT organization_id FROM platform.dealership WHERE id = platform.current_dealership_id() $$;

-- 1. Tables with a dealership_id: one rooftop's rows only.
DO $$
DECLARE t record;
BEGIN
  FOR t IN
    SELECT c.table_schema, c.table_name, c.is_nullable = 'YES' AS nullable
      FROM information_schema.columns c
      JOIN information_schema.tables tb USING (table_schema, table_name)
     WHERE c.column_name = 'dealership_id' AND tb.table_type = 'BASE TABLE'
       AND c.table_schema IN ('platform', 'master', 'sales', 'bhph', 'service', 'comm')
       AND (c.table_schema, c.table_name) <> ('comm', 'message_template')
  LOOP
    EXECUTE format('ALTER TABLE %I.%I ENABLE ROW LEVEL SECURITY', t.table_schema, t.table_name);
    -- nullable (audit_log, inbox_event, external_ref): rows not tied to a rooftop may be written, never read back
    EXECUTE format(
      'CREATE POLICY tenant ON %I.%I USING (dealership_id = platform.current_dealership_id()) WITH CHECK (%s)',
      t.table_schema, t.table_name,
      CASE WHEN t.nullable
        THEN 'dealership_id = platform.current_dealership_id() OR dealership_id IS NULL'
        ELSE 'dealership_id = platform.current_dealership_id()' END);
  END LOOP;
END $$;

-- Built-in message templates (dealership_id IS NULL) are readable by every rooftop, editable by none.
ALTER TABLE comm.message_template ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON comm.message_template
  USING (dealership_id = platform.current_dealership_id() OR dealership_id IS NULL)
  WITH CHECK (dealership_id = platform.current_dealership_id());

-- 2. Child tables without a dealership_id: visible when their parent row is visible.
--    The parent's own policy applies inside EXISTS, so chains (part_line → ro_job → repair_order) work.
DO $$
DECLARE t record;
BEGIN
  FOR t IN SELECT * FROM (VALUES
    ('bhph.collection_activity',      'loan_account_id',       'bhph.loan_account'),
    ('bhph.gps_command',              'gps_device_id',         'bhph.gps_device'),
    ('bhph.insurance_policy',         'loan_account_id',       'bhph.loan_account'),
    ('bhph.loan_ledger',              'loan_account_id',       'bhph.loan_account'),
    ('bhph.loan_payment',             'loan_account_id',       'bhph.loan_account'),
    ('bhph.payment_deferral',         'loan_account_id',       'bhph.loan_account'),
    ('bhph.payment_schedule',         'loan_account_id',       'bhph.loan_account'),
    ('bhph.promise_to_pay',           'loan_account_id',       'bhph.loan_account'),
    ('bhph.repossession',             'loan_account_id',       'bhph.loan_account'),
    ('master.customer_address',       'customer_id',           'master.customer'),
    ('master.customer_consent',       'customer_id',           'master.customer'),
    ('master.customer_contact_point', 'customer_id',           'master.customer'),
    ('master.vehicle_ownership',      'customer_id',           'master.customer'),
    ('platform.accounting_line',      'entry_id',              'platform.accounting_entry'),
    ('platform.webhook_subscription', 'grant_id',              'platform.data_access_grant'),
    ('sales.campaign_recipient',      'campaign_id',           'sales.campaign'),
    ('sales.credit_reference',        'credit_application_id', 'sales.credit_application'),
    ('sales.deal_commission',         'deal_id',               'sales.deal'),
    ('sales.deal_document',           'deal_id',               'sales.deal'),
    ('sales.deal_fee',                'deal_id',               'sales.deal'),
    ('sales.deal_outside_financing',  'deal_id',               'sales.deal'),
    ('sales.deal_payment',            'deal_id',               'sales.deal'),
    ('sales.deal_product',            'deal_id',               'sales.deal'),
    ('sales.deal_trade_in',           'deal_id',               'sales.deal'),
    ('sales.deferred_down_payment',   'deal_id',               'sales.deal'),
    ('sales.inventory_cost_entry',    'inventory_unit_id',     'sales.inventory_unit'),
    ('sales.inventory_price_history', 'inventory_unit_id',     'sales.inventory_unit'),
    ('sales.recon_line',              'recon_order_id',        'sales.recon_order'),
    ('service.inspection_item',       'repair_order_id',       'service.repair_order'),
    ('service.part_line',             'ro_job_id',             'service.ro_job'),
    ('service.part_transaction',      'part_id',               'service.part'),
    ('service.ro_fee',                'repair_order_id',       'service.repair_order'),
    ('service.ro_job',                'repair_order_id',       'service.repair_order'),
    ('service.ro_job_technician',     'ro_job_id',             'service.ro_job'),
    ('service.ro_payment',            'repair_order_id',       'service.repair_order'),
    ('service.sublet_line',           'ro_job_id',             'service.ro_job')
  ) AS v(child, fk, parent)
  LOOP
    EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', t.child);
    EXECUTE format('CREATE POLICY tenant ON %s USING (EXISTS (SELECT 1 FROM %s p WHERE p.id = %I))',
                   t.child, t.parent, t.fk);
  END LOOP;
END $$;

-- Provider webhook events may arrive before they're matched to a message: insertable, but only
-- readable once linked to a message the current rooftop can see.
ALTER TABLE comm.message_event ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON comm.message_event
  USING (EXISTS (SELECT 1 FROM comm.message m WHERE m.id = message_id))
  WITH CHECK (message_id IS NULL OR EXISTS (SELECT 1 FROM comm.message m WHERE m.id = message_id));

-- 3. Shared by the rooftops of one organization (dealer group).
ALTER TABLE platform.organization ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON platform.organization USING (id = platform.current_organization_id());
ALTER TABLE platform.dealership ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON platform.dealership USING (organization_id = platform.current_organization_id());
ALTER TABLE platform.app_user ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON platform.app_user USING (organization_id = platform.current_organization_id());
ALTER TABLE master.vendor ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON master.vendor USING (organization_id = platform.current_organization_id());
-- lenders without an organization are a shared, read-only list
ALTER TABLE sales.lender ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON sales.lender
  USING (organization_id = platform.current_organization_id() OR organization_id IS NULL)
  WITH CHECK (organization_id = platform.current_organization_id());

-- 4. Not tenant data, no RLS:
--    master.vehicle       VIN registry (one row per VIN: year/make/model/decode). No owner, price or customer.
--    bhph.state_rule, platform.posting_code   reference data, read-only for the app (grants)
--    platform.role        role catalogue
--    platform.integration_partner, platform.api_client   partner-API platform config
REVOKE INSERT, UPDATE, DELETE ON platform.role FROM dmsamurai_app;

-- 5. Views run with their owner's rights by default, which would skip every policy above.
DO $$
DECLARE v record;
BEGIN
  FOR v IN SELECT table_schema, table_name FROM information_schema.views
            WHERE table_schema IN ('platform', 'master', 'sales', 'bhph', 'service', 'comm')
  LOOP
    EXECUTE format('ALTER VIEW %I.%I SET (security_invoker = true)', v.table_schema, v.table_name);
  END LOOP;
END $$;

-- migrate:down
DO $$
DECLARE t record;
BEGIN
  FOR t IN SELECT schemaname, tablename FROM pg_policies WHERE policyname = 'tenant' LOOP
    EXECUTE format('DROP POLICY tenant ON %I.%I', t.schemaname, t.tablename);
    EXECUTE format('ALTER TABLE %I.%I DISABLE ROW LEVEL SECURITY', t.schemaname, t.tablename);
  END LOOP;
  FOR t IN SELECT table_schema AS schemaname, table_name AS tablename FROM information_schema.views
            WHERE table_schema IN ('platform', 'master', 'sales', 'bhph', 'service', 'comm') LOOP
    EXECUTE format('ALTER VIEW %I.%I RESET (security_invoker)', t.schemaname, t.tablename);
  END LOOP;
END $$;
GRANT INSERT, UPDATE, DELETE ON platform.role TO dmsamurai_app;
DROP FUNCTION platform.current_organization_id();
DROP FUNCTION platform.current_dealership_id();
