-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Admin → Rooftops: an owner adds another rooftop to their dealer group and becomes its owner.
-- SECURITY DEFINER because the new rooftop's role row is outside the current rooftop, which RLS
-- (rightly) blocks; the function checks the caller is an owner at the current rooftop first.
-- The caller comes from the per-request settings the API sets (app.dealership_id, app.user_id).
CREATE FUNCTION platform.add_rooftop(p_name text, p_state text, p_timezone text, p_doc_fee numeric, p_sales_tax_rate numeric)
  RETURNS uuid
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid := NULLIF(current_setting('app.user_id', true), '')::uuid;
  v_current uuid := NULLIF(current_setting('app.dealership_id', true), '')::uuid;
  v_org uuid; v_new uuid;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM platform.user_role ur JOIN platform.role r ON r.id = ur.role_id
                  WHERE ur.user_id = v_user AND ur.dealership_id = v_current AND r.code = 'owner') THEN
    RAISE EXCEPTION 'owners_only';
  END IF;
  SELECT organization_id INTO v_org FROM platform.dealership WHERE id = v_current;
  INSERT INTO platform.dealership (organization_id, name, state, timezone, default_doc_fee, sales_tax_rate)
    VALUES (v_org, p_name, p_state, p_timezone, p_doc_fee, p_sales_tax_rate) RETURNING id INTO v_new;
  INSERT INTO platform.user_role (user_id, dealership_id, role_id)
    SELECT v_user, v_new, id FROM platform.role WHERE code = 'owner';
  RETURN v_new;
END $$;
REVOKE EXECUTE ON FUNCTION platform.add_rooftop(text, text, text, numeric, numeric) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION platform.add_rooftop(text, text, text, numeric, numeric) TO dmsamurai_app;

-- migrate:down
DROP FUNCTION platform.add_rooftop(text, text, text, numeric, numeric);
