-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- More about each catalog part: its core deposit, whether it's taxed, a barcode, other numbers it goes by,
-- the supplier's warranty, and what it fits. (preferred_vendor_id, the usual supplier, was already there.)
ALTER TABLE service.part
  ADD COLUMN core_charge     NUMERIC(12,2) CHECK (core_charge >= 0),
  ADD COLUMN taxable         BOOLEAN NOT NULL DEFAULT true,
  ADD COLUMN upc             TEXT,
  ADD COLUMN alt_numbers     TEXT,      -- other part #s for the same part, comma-separated, for search
  ADD COLUMN warranty_months SMALLINT CHECK (warranty_months BETWEEN 0 AND 999),
  ADD COLUMN fits            TEXT;      -- "Ford F-150 2015-2020, Expedition", for search
CREATE UNIQUE INDEX ux_part_upc ON service.part (dealership_id, upc) WHERE upc IS NOT NULL;
-- a repair order's part line keeps whether it was taxed (a catalog part's setting when it was added)
ALTER TABLE service.part_line ADD COLUMN taxable BOOLEAN NOT NULL DEFAULT true;

-- migrate:down
ALTER TABLE service.part_line DROP COLUMN taxable;
DROP INDEX service.ux_part_upc;
ALTER TABLE service.part DROP COLUMN core_charge, DROP COLUMN taxable, DROP COLUMN upc, DROP COLUMN alt_numbers,
  DROP COLUMN warranty_months, DROP COLUMN fits;
