-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Row-level security checks against the real database. Runs as the owner, acts as dmsamurai_app,
-- and rolls everything back. Run with:  ./db/tests/run.sh
\set ON_ERROR_STOP 1
BEGIN;

-- Coverage: every table has RLS unless it's on the shared list; every view runs as the caller.
DO $$
DECLARE missing text;
BEGIN
  SELECT string_agg(n.nspname || '.' || c.relname, ', ') INTO missing
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.relkind = 'r' AND NOT c.relrowsecurity
     AND n.nspname IN ('platform', 'master', 'sales', 'bhph', 'service', 'comm')
     AND n.nspname || '.' || c.relname NOT IN (
       'master.vehicle', 'bhph.state_rule', 'platform.posting_code', 'platform.role',
       'platform.integration_partner', 'platform.api_client');
  ASSERT missing IS NULL, 'tables without row-level security: ' || missing;

  SELECT string_agg(n.nspname || '.' || c.relname, ', ') INTO missing
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.relkind = 'v' AND n.nspname IN ('platform', 'master', 'sales', 'bhph', 'service', 'comm')
     AND NOT coalesce('security_invoker=true' = ANY (c.reloptions), false);
  ASSERT missing IS NULL, 'views that skip row-level security: ' || missing;
END $$;

-- Fixtures (as owner): group A has rooftops A1 and A2, group B has B1.
INSERT INTO platform.organization (id, name) VALUES
  ('00000000-0000-0000-0000-00000000000a', 'Group A'),
  ('00000000-0000-0000-0000-00000000000b', 'Group B');
INSERT INTO platform.dealership (id, organization_id, name) VALUES
  ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-00000000000a', 'A1'),
  ('00000000-0000-0000-0000-0000000000a2', '00000000-0000-0000-0000-00000000000a', 'A2'),
  ('00000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-00000000000b', 'B1');
INSERT INTO master.customer (id, dealership_id, customer_number, last_name) VALUES
  ('00000000-0000-0000-0000-0000000c00a1', '00000000-0000-0000-0000-0000000000a1', 'A-1', 'Alvarez'),
  ('00000000-0000-0000-0000-0000000c00b1', '00000000-0000-0000-0000-0000000000b1', 'B-1', 'Baker');
INSERT INTO master.customer_address (customer_id, line1, city) VALUES
  ('00000000-0000-0000-0000-0000000c00a1', '1 A St', 'Austin'),
  ('00000000-0000-0000-0000-0000000c00b1', '1 B St', 'Boise');
INSERT INTO comm.message_template (dealership_id, code, channel, category, purpose, name, body_text) VALUES
  (NULL, 'rls_test', 'sms', 'transactional', 'rls_test', 'Default', 'hi'),
  ('00000000-0000-0000-0000-0000000000a1', 'rls_test', 'sms', 'transactional', 'rls_test', 'A1 copy', 'hi'),
  ('00000000-0000-0000-0000-0000000000b1', 'rls_test', 'sms', 'transactional', 'rls_test', 'B1 copy', 'hi');

SET LOCAL ROLE dmsamurai_app;

-- No rooftop selected: tenant data is invisible.
SET LOCAL app.dealership_id = '';
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM master.customer) = 0, 'customers visible with no rooftop set';
  ASSERT (SELECT count(*) FROM platform.dealership) = 0, 'dealerships visible with no rooftop set';
END $$;

-- Acting as rooftop A1.
SET LOCAL app.dealership_id = '00000000-0000-0000-0000-0000000000a1';
DO $$ BEGIN
  ASSERT (SELECT array_agg(last_name) FROM master.customer) = '{Alvarez}', 'A1 sees other rooftops'' customers';
  ASSERT (SELECT array_agg(city) FROM master.customer_address) = '{Austin}', 'A1 sees B1''s customer address (child table)';
  ASSERT (SELECT array_agg(name ORDER BY name) FROM platform.dealership) = '{A1,A2}', 'A1 should see its group''s rooftops only';
  ASSERT (SELECT array_agg(name) FROM platform.organization) = '{"Group A"}', 'A1 sees other organizations';
  ASSERT (SELECT array_agg(name ORDER BY name) FROM comm.message_template WHERE code = 'rls_test') = '{"A1 copy",Default}',
         'A1 should see the default template and its own copy only';
END $$;

-- Writes outside the rooftop are refused.
DO $$ BEGIN
  INSERT INTO master.customer (dealership_id, customer_number, last_name)
    VALUES ('00000000-0000-0000-0000-0000000000b1', 'X', 'Intruder');
  RAISE EXCEPTION 'A1 inserted a customer into B1';
EXCEPTION WHEN insufficient_privilege THEN NULL;
END $$;
DO $$ BEGIN
  INSERT INTO master.customer_address (customer_id, line1, city)
    VALUES ('00000000-0000-0000-0000-0000000c00b1', 'X', 'X');
  RAISE EXCEPTION 'A1 added an address to B1''s customer';
EXCEPTION WHEN insufficient_privilege THEN NULL;
END $$;
DO $$ BEGIN
  INSERT INTO comm.message_template (dealership_id, code, channel, category, purpose, name, body_text)
    VALUES (NULL, 'rls_test2', 'sms', 'transactional', 'x', 'x', 'x');
  RAISE EXCEPTION 'A1 created a shared default template';
EXCEPTION WHEN insufficient_privilege THEN NULL;
END $$;
DO $$ BEGIN
  UPDATE comm.message_template SET body_text = 'hacked' WHERE dealership_id IS NULL AND code = 'rls_test';
  RAISE EXCEPTION 'A1 edited a shared default template';
EXCEPTION WHEN insufficient_privilege THEN NULL;
END $$;
DO $$
DECLARE n int;
BEGIN
  UPDATE master.customer SET last_name = 'hacked' WHERE customer_number = 'B-1';
  GET DIAGNOSTICS n = ROW_COUNT;
  ASSERT n = 0, 'A1 edited B1''s customer';
END $$;

ROLLBACK;
\echo 'rls_test: all checks passed'
