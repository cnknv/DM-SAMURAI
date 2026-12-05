-- migrate:up
-- The app and worker connect as dmsamurai_app: a NON-owner, non-superuser role,
-- so PostgreSQL row-level security policies apply to every query they run.
-- Migrations run as the owner role (POSTGRES_USER). The role itself is created by
-- deploy/postgres/init/01-app-role.sh on first boot, or here if it is missing.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'dmsamurai_app') THEN
    CREATE ROLE dmsamurai_app LOGIN;   -- password set by the init script / ops
  END IF;
END $$;

GRANT USAGE ON SCHEMA platform, master, sales, bhph, service TO dmsamurai_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA platform, master, sales, bhph, service TO dmsamurai_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA platform, master, sales, bhph, service TO dmsamurai_app;

-- The loan ledger is append-only for the app too (the trigger also enforces this)
REVOKE UPDATE, DELETE ON bhph.loan_ledger FROM dmsamurai_app;
-- Posting codes and state lending rules are reference data, changed only by migrations
REVOKE INSERT, UPDATE, DELETE ON platform.posting_code, bhph.state_rule FROM dmsamurai_app;

-- Tables created by later migrations get the same grants automatically
ALTER DEFAULT PRIVILEGES IN SCHEMA platform, master, sales, bhph, service
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO dmsamurai_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA platform, master, sales, bhph, service
  GRANT USAGE, SELECT ON SEQUENCES TO dmsamurai_app;

-- migrate:down
REVOKE ALL ON ALL TABLES IN SCHEMA platform, master, sales, bhph, service FROM dmsamurai_app;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA platform, master, sales, bhph, service FROM dmsamurai_app;
REVOKE USAGE ON SCHEMA platform, master, sales, bhph, service FROM dmsamurai_app;
