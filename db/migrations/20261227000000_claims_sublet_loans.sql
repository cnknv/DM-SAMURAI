-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Service-contract claims, sublet and repairs put on a loan use tables already in the initial schema.
-- What a contract company doesn't pay of a claim is written off here.
INSERT INTO platform.posting_code (code, name, qb_account_type, normal_balance, control_type, description) VALUES
('SERVICE_CONTRACT_SHORTPAY', 'Service contract claim short-pays', 'Expenses', 'D', 'vendor', 'The part of a claim the contract company did not pay');
CREATE INDEX ix_claim_ro ON service.service_contract_claim(repair_order_id);
CREATE INDEX ix_sublet_job ON service.sublet_line(ro_job_id);

-- migrate:down
DROP INDEX service.ix_sublet_job;
DROP INDEX service.ix_claim_ro;
DELETE FROM platform.posting_code WHERE code = 'SERVICE_CONTRACT_SHORTPAY';
