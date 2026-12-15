-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- A rooftop's own documents (We-owe, Arbitration agreement, As-is acknowledgment…), printed from a deal.
-- The body is the editor's HTML cleaned to the paperwork tag set, with {{fields}} filled in from the deal at print time.
CREATE TABLE sales.custom_document (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id) ON DELETE CASCADE,
    title           TEXT NOT NULL CHECK (length(title) BETWEEN 1 AND 100),
    body_html       TEXT NOT NULL,
    in_packet       BOOLEAN NOT NULL DEFAULT false,   -- printed in the deal packet, after the standard documents
    signatures      BOOLEAN NOT NULL DEFAULT true,    -- buyer and dealer signature lines at the end
    updated_by      UUID REFERENCES platform.app_user(id),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX custom_document_dealership ON sales.custom_document (dealership_id);
ALTER TABLE sales.custom_document ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON sales.custom_document
  USING (dealership_id = platform.current_dealership_id()) WITH CHECK (dealership_id = platform.current_dealership_id());
GRANT SELECT, INSERT, UPDATE, DELETE ON sales.custom_document TO dmsamurai_app;

-- migrate:down
DROP TABLE sales.custom_document;
