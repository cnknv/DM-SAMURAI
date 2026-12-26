-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Parts on a repair-order job keep the order they were entered in (ids are random).
ALTER TABLE service.part_line ADD COLUMN line_no SMALLINT NOT NULL DEFAULT 0;

-- migrate:down
ALTER TABLE service.part_line DROP COLUMN line_no;
