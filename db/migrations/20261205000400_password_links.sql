-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- One-time "set your password" links: staff invites (no login yet) and password resets by the owner.
-- Only a SHA-256 of the token is stored; the token itself is shown once, to the admin who made it.

CREATE TABLE platform.password_link (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id     UUID NOT NULL REFERENCES platform.app_user(id) ON DELETE CASCADE,
    purpose     TEXT NOT NULL CHECK (purpose IN ('invite', 'reset')),
    token_hash  BYTEA NOT NULL UNIQUE,
    expires_at  TIMESTAMPTZ NOT NULL,
    used_at     TIMESTAMPTZ,                -- also set when a newer link replaces it
    created_by  UUID REFERENCES platform.app_user(id),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ix_password_link_user ON platform.password_link(user_id) WHERE used_at IS NULL;

-- visible when the user is (app_user is shared by the organization's rooftops)
ALTER TABLE platform.password_link ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON platform.password_link
  USING (EXISTS (SELECT 1 FROM platform.app_user u WHERE u.id = user_id));
GRANT SELECT, INSERT, UPDATE ON platform.password_link TO dmsamurai_app;

-- The person opening a link isn't signed in and has no rooftop, so these two run as the owner.
-- They only ever touch the row whose token the caller holds.
CREATE FUNCTION platform.password_link_lookup(p_token_hash bytea)
  RETURNS TABLE (purpose text, email text, first_name text, last_name text)
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
AS $$
  SELECT l.purpose, u.email, u.first_name, u.last_name
    FROM platform.password_link l JOIN platform.app_user u ON u.id = l.user_id
   WHERE l.token_hash = p_token_hash AND l.used_at IS NULL AND l.expires_at > now() AND u.is_active
$$;

-- Marks the link used, once. For an invite, links the new login (p_auth_subject) to the staff record.
-- Returns the user's login id, or NULL if the link is unknown, used, expired or the user is inactive.
CREATE FUNCTION platform.password_link_use(p_token_hash bytea, p_auth_subject text)
  RETURNS text
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog
AS $$
DECLARE
  v_user uuid; v_purpose text; v_subject text;
BEGIN
  UPDATE platform.password_link l SET used_at = now()
   WHERE l.token_hash = p_token_hash AND l.used_at IS NULL AND l.expires_at > now()
     AND EXISTS (SELECT 1 FROM platform.app_user u WHERE u.id = l.user_id AND u.is_active)
  RETURNING l.user_id, l.purpose INTO v_user, v_purpose;
  IF v_user IS NULL THEN
    RETURN NULL;
  END IF;
  IF v_purpose = 'invite' THEN
    UPDATE platform.app_user SET auth_subject = p_auth_subject, updated_at = now()
     WHERE id = v_user AND auth_subject IS NULL
    RETURNING auth_subject INTO v_subject;
  ELSE
    SELECT auth_subject INTO v_subject FROM platform.app_user WHERE id = v_user;
  END IF;
  RETURN v_subject;
END $$;

REVOKE EXECUTE ON FUNCTION platform.password_link_lookup(bytea) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION platform.password_link_use(bytea, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION platform.password_link_lookup(bytea) TO dmsamurai_app;
GRANT EXECUTE ON FUNCTION platform.password_link_use(bytea, text) TO dmsamurai_app;

-- migrate:down
DROP FUNCTION platform.password_link_use(bytea, text);
DROP FUNCTION platform.password_link_lookup(bytea);
DROP TABLE platform.password_link;
