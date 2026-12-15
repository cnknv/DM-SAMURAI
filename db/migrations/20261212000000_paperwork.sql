-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Paperwork customization: the rooftop's logo (the file itself is in the file store; this says there is one,
-- and when it changed, for cache-busting) and the texts a dealer writes for their paperwork.
ALTER TABLE platform.dealership ADD COLUMN logo_updated_at TIMESTAMPTZ;

CREATE TABLE sales.document_text (
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id) ON DELETE CASCADE,
    kind            TEXT NOT NULL CHECK (kind IN ('sale_terms', 'return_policy', 'privacy_notice')),
    body_html       TEXT NOT NULL,             -- cleaned to a few tags on save (p, h2, h3, strong, em, ul, ol, li, br)
    updated_by      UUID REFERENCES platform.app_user(id),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (dealership_id, kind)
);
ALTER TABLE sales.document_text ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON sales.document_text
  USING (dealership_id = platform.current_dealership_id()) WITH CHECK (dealership_id = platform.current_dealership_id());
GRANT SELECT, INSERT, UPDATE, DELETE ON sales.document_text TO dmsamurai_app;

-- migrate:down
DROP TABLE sales.document_text;
ALTER TABLE platform.dealership DROP COLUMN logo_updated_at;
