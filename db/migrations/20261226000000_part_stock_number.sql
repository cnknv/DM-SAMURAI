-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- The shop's own number for a part (P1001…), next to the maker's part #. Blank on old rows.
ALTER TABLE service.part ADD COLUMN stock_number TEXT;
CREATE UNIQUE INDEX ux_part_stock_number ON service.part (dealership_id, upper(stock_number)) WHERE stock_number IS NOT NULL;
-- Shelf stock already there when a shop starts (typed in or imported): it's an asset the books didn't have yet.
INSERT INTO platform.posting_code (code, name, qb_account_type, normal_balance, control_type, description) VALUES
('OPENING_BALANCE_EQUITY', 'Opening balance equity', 'Equity', 'C', 'none', 'Offsets starting balances, such as parts already on the shelf');

-- migrate:down
DELETE FROM platform.posting_code WHERE code = 'OPENING_BALANCE_EQUITY';
DROP INDEX service.ux_part_stock_number;
ALTER TABLE service.part DROP COLUMN stock_number;
