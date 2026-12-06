-- DM Samurai DMS — full install. Run from this folder:
--   createdb dm_samurai
--   psql -d dm_samurai -v ON_ERROR_STOP=1 -f install.sql
-- Then optionally load demo data:
--   psql -d dm_samurai -v ON_ERROR_STOP=1 -f seed/demo_data.sql
\set ON_ERROR_STOP on
BEGIN;
\i schema/00_core.sql
\i schema/10_inventory.sql
\i schema/20_crm.sql
\i schema/30_parts.sql
\i schema/40_service.sql
\i schema/50_sales.sql
\i schema/60_accounting.sql
\i schema/70_payroll.sql
\i schema/80_triggers_audit.sql
\i schema/90_views.sql
\i schema/95_security_rls.sql
COMMIT;
