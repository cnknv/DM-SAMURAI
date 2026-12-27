-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Collections tools: deferrals (skip payments, pushing the rest of the schedule out), repossessions (order, recover,
-- notice of sale, back in stock or reinstated) and charge-offs. The tables were in the initial schema; this adds the
-- state's cap on a deferral fee (rule 8: never hard-coded) and who/why on a repossession.
ALTER TABLE bhph.state_rule ADD COLUMN deferral_fee_max_amount NUMERIC(12,2);
ALTER TABLE bhph.repossession
  ADD COLUMN note TEXT,
  ADD COLUMN created_by UUID REFERENCES platform.app_user(id),
  ADD COLUMN created_at TIMESTAMPTZ NOT NULL DEFAULT now();
CREATE INDEX ON bhph.repossession (loan_account_id);
CREATE INDEX ON bhph.payment_deferral (loan_account_id);
CREATE INDEX ON bhph.loan_account (dealership_id, collector_id);

-- migrate:down
DROP INDEX bhph.loan_account_dealership_id_collector_id_idx;
DROP INDEX bhph.payment_deferral_loan_account_id_idx;
DROP INDEX bhph.repossession_loan_account_id_idx;
ALTER TABLE bhph.repossession DROP COLUMN created_at, DROP COLUMN created_by, DROP COLUMN note;
ALTER TABLE bhph.state_rule DROP COLUMN deferral_fee_max_amount;
