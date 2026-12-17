-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Collections: the state's cap on a returned-payment (NSF) fee. Call notes and promises to pay use the existing
-- bhph.collection_activity and bhph.promise_to_pay tables.
ALTER TABLE bhph.state_rule ADD COLUMN nsf_fee_max_amount NUMERIC(12,2);
CREATE INDEX ON bhph.collection_activity (loan_account_id, occurred_at);
CREATE INDEX ON bhph.promise_to_pay (loan_account_id, status);

-- migrate:down
DROP INDEX bhph.promise_to_pay_loan_account_id_status_idx;
DROP INDEX bhph.collection_activity_loan_account_id_occurred_at_idx;
ALTER TABLE bhph.state_rule DROP COLUMN nsf_fee_max_amount;
