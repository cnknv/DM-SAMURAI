-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- "My account": a signed-in user reads and edits their own name. SECURITY DEFINER because app_user is
-- scoped to the selected rooftop's organization, and these must work without one. The API passes the
-- session's user id, so a user can only ever reach their own row.

CREATE FUNCTION platform.my_profile(p_auth_subject text)
  RETURNS TABLE (first_name text, last_name text, email text)
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
AS $$
  SELECT first_name, last_name, email FROM platform.app_user WHERE auth_subject = p_auth_subject AND is_active
$$;

CREATE FUNCTION platform.update_my_name(p_auth_subject text, p_first_name text, p_last_name text)
  RETURNS boolean
  LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog
AS $$
  UPDATE platform.app_user SET first_name = p_first_name, last_name = p_last_name, updated_at = now()
   WHERE auth_subject = p_auth_subject AND is_active
  RETURNING true
$$;

REVOKE EXECUTE ON FUNCTION platform.my_profile(text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION platform.update_my_name(text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION platform.my_profile(text) TO dmsamurai_app;
GRANT EXECUTE ON FUNCTION platform.update_my_name(text, text, text) TO dmsamurai_app;

-- migrate:down
DROP FUNCTION platform.update_my_name(text, text, text);
DROP FUNCTION platform.my_profile(text);
