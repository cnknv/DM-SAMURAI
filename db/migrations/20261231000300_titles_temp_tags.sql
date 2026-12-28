-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Title tracking and temp tags (tables are in the initial schema; this adds what the screens need).
-- How long a temp tag lasts depends on the state; the rooftop sets it, new tags default to it.
ALTER TABLE platform.dealership ADD COLUMN temp_tag_days INTEGER NOT NULL DEFAULT 30 CHECK (temp_tag_days BETWEEN 1 AND 365);
-- one title record per car and direction: the title we get from the seller, the one we send for the buyer
CREATE UNIQUE INDEX uq_title_unit_direction ON sales.title_record(inventory_unit_id, direction) WHERE inventory_unit_id IS NOT NULL;
-- at most one live tag per deal: void the old one to issue a replacement
CREATE UNIQUE INDEX uq_temp_tag_live ON sales.temp_tag(deal_id) WHERE voided_at IS NULL;
ALTER TABLE sales.temp_tag ADD COLUMN void_reason TEXT;

-- migrate:down
ALTER TABLE sales.temp_tag DROP COLUMN void_reason;
DROP INDEX sales.uq_temp_tag_live;
DROP INDEX sales.uq_title_unit_direction;
ALTER TABLE platform.dealership DROP COLUMN temp_tag_days;
