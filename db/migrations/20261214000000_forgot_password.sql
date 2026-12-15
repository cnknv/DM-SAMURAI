-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- "Forgot password" from the sign-in page. The person isn't signed in and has no rooftop, so this runs as the owner.
-- It makes a reset link only for an active user who already has a login, at most one every 2 minutes per user
-- (so the form can't be used to flood someone's inbox), and says which rooftop should send the email:
-- one of the user's rooftops, preferring one with email turned on. Returns nothing when no link was made.
CREATE FUNCTION platform.password_reset_request(p_email text, p_token_hash bytea)
  RETURNS TABLE (user_id uuid, dealership_id uuid, email text, first_name text)
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid; v_email text; v_first text; v_dealership uuid;
BEGIN
  SELECT u.id, u.email, u.first_name INTO v_user, v_email, v_first
    FROM auth."user" a JOIN platform.app_user u ON u.auth_subject = a.id
   WHERE lower(a.email) = lower(trim(p_email)) AND u.is_active;
  IF v_user IS NULL OR EXISTS (SELECT 1 FROM platform.password_link l WHERE l.user_id = v_user AND l.purpose = 'reset'
                                  AND l.created_at > now() - interval '2 minutes') THEN
    RETURN;
  END IF;
  SELECT ur.dealership_id INTO v_dealership
    FROM platform.user_role ur JOIN platform.dealership d ON d.id = ur.dealership_id AND d.is_active
    LEFT JOIN comm.settings s ON s.dealership_id = ur.dealership_id
   WHERE ur.user_id = v_user
   ORDER BY coalesce(s.email_enabled, false) DESC, d.name LIMIT 1;
  IF v_dealership IS NULL THEN
    RETURN;
  END IF;
  UPDATE platform.password_link SET used_at = now() WHERE password_link.user_id = v_user AND used_at IS NULL;
  INSERT INTO platform.password_link (user_id, purpose, token_hash, expires_at)
  VALUES (v_user, 'reset', p_token_hash, now() + interval '1 hour');
  RETURN QUERY SELECT v_user, v_dealership, v_email, v_first;
END $$;

REVOKE EXECUTE ON FUNCTION platform.password_reset_request(text, bytea) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION platform.password_reset_request(text, bytea) TO dmsamurai_app;

-- migrate:down
DROP FUNCTION platform.password_reset_request(text, bytea);
