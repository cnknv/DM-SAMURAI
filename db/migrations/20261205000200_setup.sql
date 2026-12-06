-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- First-run wizard (/setup). Both functions run as the owner: no rooftop exists yet for RLS to scope to.

-- A percent, not a fraction: NUMERIC(7,4) holds 8.3750 (%) but couldn't hold 0.08375.
COMMENT ON COLUMN platform.dealership.sales_tax_rate IS 'Default sales tax in percent: 8.2500 = 8.25%';

CREATE FUNCTION platform.setup_needed() RETURNS boolean
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
AS $$
  SELECT NOT EXISTS (SELECT 1 FROM platform.user_role ur JOIN platform.role r ON r.id = ur.role_id WHERE r.code = 'owner')
$$;

-- Creates the organization, first rooftop, owner user and owner role. Refuses once an owner exists;
-- the advisory lock makes two simultaneous wizard submissions safe.
CREATE FUNCTION platform.complete_setup(
  p_auth_subject text, p_email text, p_first_name text, p_last_name text,
  p_dealership_name text, p_state text, p_timezone text, p_doc_fee numeric, p_sales_tax_rate numeric
) RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog
AS $$
DECLARE
  v_org uuid; v_dealership uuid; v_user uuid;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('dmsamurai.setup'));
  IF NOT platform.setup_needed() THEN
    RAISE EXCEPTION 'setup_already_done';
  END IF;
  INSERT INTO platform.organization (name) VALUES (p_dealership_name) RETURNING id INTO v_org;
  INSERT INTO platform.dealership (organization_id, name, state, timezone, default_doc_fee, sales_tax_rate)
    VALUES (v_org, p_dealership_name, p_state, p_timezone, p_doc_fee, p_sales_tax_rate)
    RETURNING id INTO v_dealership;
  INSERT INTO platform.app_user (organization_id, email, first_name, last_name, auth_subject)
    VALUES (v_org, p_email, p_first_name, p_last_name, p_auth_subject)
    RETURNING id INTO v_user;
  INSERT INTO platform.user_role (user_id, dealership_id, role_id)
    SELECT v_user, v_dealership, id FROM platform.role WHERE code = 'owner';
  RETURN v_dealership;
END $$;

REVOKE EXECUTE ON FUNCTION platform.complete_setup(text, text, text, text, text, text, text, numeric, numeric) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION platform.complete_setup(text, text, text, text, text, text, text, numeric, numeric) TO dmsamurai_app;

-- migrate:down
DROP FUNCTION platform.complete_setup(text, text, text, text, text, text, text, numeric, numeric);
DROP FUNCTION platform.setup_needed();
COMMENT ON COLUMN platform.dealership.sales_tax_rate IS NULL;
