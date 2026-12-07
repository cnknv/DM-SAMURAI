-- migrate:up
-- The worker connects as the app role, so row-level security hides other dealerships from it, and it
-- works one dealership at a time (SET LOCAL app.dealership_id). This tells it which dealerships have
-- outgoing messages due, and nothing more about them.
CREATE FUNCTION comm.dealerships_with_due_messages() RETURNS SETOF uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT DISTINCT dealership_id FROM comm.message
        WHERE direction = 'outbound' AND status IN ('queued', 'scheduled', 'sending')
          AND coalesce(scheduled_for, queued_at) <= now() $$;
REVOKE EXECUTE ON FUNCTION comm.dealerships_with_due_messages() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION comm.dealerships_with_due_messages() TO dmsamurai_app;

-- migrate:down
DROP FUNCTION comm.dealerships_with_due_messages();
