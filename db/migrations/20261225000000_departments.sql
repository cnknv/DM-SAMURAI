-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- What a rooftop does: sells cars (inventory, deals, loans, leads), runs a repair shop, or both.
-- A repair shop or mobile mechanic turns sales off; a lot without a shop turns service off.
ALTER TABLE platform.dealership
  ADD COLUMN sells_cars  BOOLEAN NOT NULL DEFAULT true,
  ADD COLUMN has_service BOOLEAN NOT NULL DEFAULT true,
  ADD CONSTRAINT dealership_does_something CHECK (sells_cars OR has_service);

-- the rooftop picker also tells the app which parts to show
DROP FUNCTION platform.dealerships_for_user(text);
CREATE FUNCTION platform.dealerships_for_user(p_auth_subject text)
  RETURNS TABLE (dealership_id uuid, name text, role_codes text[], requires_two_factor boolean, sells_cars boolean, has_service boolean)
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
AS $$
  SELECT d.id, d.name, array_agg(r.code ORDER BY r.code), bool_or(r.requires_two_factor), d.sells_cars, d.has_service
    FROM platform.app_user u
    JOIN platform.user_role ur ON ur.user_id = u.id
    JOIN platform.dealership d ON d.id = ur.dealership_id AND d.is_active
    JOIN platform.role r ON r.id = ur.role_id
   WHERE u.auth_subject = p_auth_subject AND u.is_active
   GROUP BY d.id, d.name
   ORDER BY d.name
$$;

-- migrate:down
DROP FUNCTION platform.dealerships_for_user(text);
CREATE FUNCTION platform.dealerships_for_user(p_auth_subject text)
  RETURNS TABLE (dealership_id uuid, name text, role_codes text[], requires_two_factor boolean)
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
AS $$
  SELECT d.id, d.name, array_agg(r.code ORDER BY r.code), bool_or(r.requires_two_factor)
    FROM platform.app_user u
    JOIN platform.user_role ur ON ur.user_id = u.id
    JOIN platform.dealership d ON d.id = ur.dealership_id AND d.is_active
    JOIN platform.role r ON r.id = ur.role_id
   WHERE u.auth_subject = p_auth_subject AND u.is_active
   GROUP BY d.id, d.name
   ORDER BY d.name
$$;
ALTER TABLE platform.dealership DROP CONSTRAINT dealership_does_something, DROP COLUMN sells_cars, DROP COLUMN has_service;
