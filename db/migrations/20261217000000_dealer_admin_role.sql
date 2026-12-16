-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Dealer admin: runs the rooftop (users, rooftop settings, paperwork) and everything a manager does,
-- but not Integrations, adding rooftops, or owner accounts. Can see SSNs and take payments, so 2FA.
INSERT INTO platform.role (code, name, requires_two_factor) VALUES ('admin', 'Dealer admin', true);

-- Is this user an owner at any rooftop of the current group? RLS on user_role shows only the current
-- rooftop, and an admin must not reset the password of (and so take over) an owner of a sister rooftop.
-- SECURITY DEFINER: runs as the owner; limited to the caller's own organization.
CREATE FUNCTION platform.is_group_owner(p_user_id uuid) RETURNS boolean
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$
    SELECT EXISTS (
      SELECT 1 FROM platform.user_role ur
        JOIN platform.role r ON r.id = ur.role_id AND r.code = 'owner'
        JOIN platform.app_user u ON u.id = ur.user_id
       WHERE ur.user_id = p_user_id AND u.organization_id = platform.current_organization_id())
  $$;
REVOKE ALL ON FUNCTION platform.is_group_owner(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION platform.is_group_owner(uuid) TO dmsamurai_app;

-- migrate:down
DROP FUNCTION platform.is_group_owner(uuid);
DELETE FROM platform.user_role WHERE role_id = (SELECT id FROM platform.role WHERE code = 'admin');
DELETE FROM platform.role WHERE code = 'admin';
