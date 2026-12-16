-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Meta (Facebook) vehicle catalog feed, one per rooftop. Meta's Commerce Manager fetches the feed from a
-- secret link (no sign-in), so the token is that link's password. It is kept readable, not hashed, so the
-- owner can copy the link again; the feed only shows what the dealer advertises (cars, prices, photos).
CREATE TABLE platform.facebook_feed (
    dealership_id   UUID PRIMARY KEY REFERENCES platform.dealership(id) ON DELETE CASCADE,
    enabled         BOOLEAN NOT NULL DEFAULT false,
    token           TEXT NOT NULL UNIQUE CHECK (token ~ '^[A-Za-z0-9_-]{43}$'),
    latitude        NUMERIC(9,6) CHECK (latitude BETWEEN -90 AND 90),     -- Meta requires the lot's location
    longitude       NUMERIC(9,6) CHECK (longitude BETWEEN -180 AND 180),
    listing_url     TEXT CHECK (listing_url ~ '^https://'),               -- dealer's own car page; {vin} {stock}
    footer          TEXT CHECK (length(footer) <= 1000),                  -- closing words on every listing
    updated_by      UUID REFERENCES platform.app_user(id),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE platform.facebook_feed ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON platform.facebook_feed
  USING (dealership_id = platform.current_dealership_id()) WITH CHECK (dealership_id = platform.current_dealership_id());
GRANT SELECT, INSERT, UPDATE, DELETE ON platform.facebook_feed TO dmsamurai_app;

-- The rooftop a feed link belongs to, if that feed is turned on. The public feed route sets
-- app.dealership_id from this, so RLS still limits everything it reads to that rooftop.
-- SECURITY DEFINER: runs as the owner (the caller has no rooftop yet). Only answers for the exact token.
CREATE FUNCTION platform.facebook_feed_dealership(p_token text) RETURNS uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT dealership_id FROM platform.facebook_feed WHERE token = p_token AND enabled $$;
REVOKE ALL ON FUNCTION platform.facebook_feed_dealership(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION platform.facebook_feed_dealership(text) TO dmsamurai_app;

-- migrate:down
DROP FUNCTION platform.facebook_feed_dealership(text);
DROP TABLE platform.facebook_feed;
