-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Photos on a repair-order job: up to 5 for the cause (what was found) and 5 for the correction (what was done).
-- The files live in the app's storage like vehicle photos. ro_job_id has no foreign key on purpose: saving an RO
-- rewrites its jobs (same ids), and the save removes photos of jobs that are gone.

CREATE TABLE service.ro_job_photo (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    repair_order_id UUID NOT NULL REFERENCES service.repair_order(id) ON DELETE CASCADE,
    ro_job_id       UUID NOT NULL,
    kind            TEXT NOT NULL CHECK (kind IN ('cause', 'correction')),
    width           INTEGER NOT NULL,
    height          INTEGER NOT NULL,
    bytes           INTEGER NOT NULL,
    uploaded_by     UUID REFERENCES platform.app_user(id),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ix_ro_job_photo_job ON service.ro_job_photo(ro_job_id, kind, created_at);
CREATE INDEX ix_ro_job_photo_ro ON service.ro_job_photo(repair_order_id);

ALTER TABLE service.ro_job_photo ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON service.ro_job_photo
  USING (EXISTS (SELECT 1 FROM service.repair_order r WHERE r.id = repair_order_id));
GRANT SELECT, INSERT, DELETE ON service.ro_job_photo TO dmsamurai_app;

-- migrate:down
DROP TABLE service.ro_job_photo;
