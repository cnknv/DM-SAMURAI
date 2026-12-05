-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- /healthz (runs as the app role) compares applied migrations with the files in the image
GRANT SELECT ON public.schema_migrations TO dmsamurai_app;

-- migrate:down
REVOKE SELECT ON public.schema_migrations FROM dmsamurai_app;
