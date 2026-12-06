-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Trade-ins on the deal desk.
-- ACV is blank until a manager appraises the trade (sales enters the allowance; the deal can't be
-- finalized without an ACV). Most states tax the price minus the trade allowance; a few don't,
-- so each deal says whether the trade reduces the taxable amount.
ALTER TABLE sales.deal_trade_in ALTER COLUMN acv DROP NOT NULL;
ALTER TABLE sales.deal ADD COLUMN trade_tax_credit BOOLEAN NOT NULL DEFAULT true;

-- migrate:down
ALTER TABLE sales.deal DROP COLUMN trade_tax_credit;
UPDATE sales.deal_trade_in SET acv = 0 WHERE acv IS NULL;
ALTER TABLE sales.deal_trade_in ALTER COLUMN acv SET NOT NULL;
