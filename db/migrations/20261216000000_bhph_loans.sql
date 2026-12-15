-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- BHPH loans: the terms quoted on the desk (the loan itself is made when the deal is finalized), late fees once per
-- installment, the dealer's own contract wording, and the daily run (late fees, days past due).

-- what the desk quotes for a BHPH deal; payment, finance charge etc. are computed from these (packages/shared/loan.ts)
CREATE TABLE sales.deal_bhph_terms (
    deal_id             UUID PRIMARY KEY REFERENCES sales.deal(id) ON DELETE CASCADE,
    apr                 NUMERIC(7,4) NOT NULL CHECK (apr >= 0),
    number_of_payments  INTEGER NOT NULL CHECK (number_of_payments BETWEEN 1 AND 520),
    payment_frequency   TEXT NOT NULL CHECK (payment_frequency IN ('weekly','biweekly','semimonthly','monthly')),
    first_due_date      DATE NOT NULL,
    late_fee_amount     NUMERIC(12,2) CHECK (late_fee_amount >= 0),
    late_fee_grace_days SMALLINT CHECK (late_fee_grace_days BETWEEN 0 AND 60)
);
ALTER TABLE sales.deal_bhph_terms ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant ON sales.deal_bhph_terms USING (EXISTS (SELECT 1 FROM sales.deal p WHERE p.id = deal_id));
GRANT SELECT, INSERT, UPDATE, DELETE ON sales.deal_bhph_terms TO dmsamurai_app;

-- a late fee is charged once per installment
ALTER TABLE bhph.payment_schedule ADD COLUMN late_fee_charged NUMERIC(12,2);

-- the dealer's own wording on the installment contract (arbitration, repossession, insurance…)
ALTER TABLE sales.document_text DROP CONSTRAINT document_text_kind_check;
ALTER TABLE sales.document_text ADD CONSTRAINT document_text_kind_check
  CHECK (kind IN ('sale_terms', 'return_policy', 'privacy_notice', 'loan_terms'));

-- The worker works one dealership at a time; this tells it which have active loans, and nothing more.
CREATE FUNCTION bhph.dealerships_with_active_loans() RETURNS SETOF uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
  AS $$ SELECT DISTINCT dealership_id FROM bhph.loan_account WHERE status = 'active' $$;
REVOKE EXECUTE ON FUNCTION bhph.dealerships_with_active_loans() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION bhph.dealerships_with_active_loans() TO dmsamurai_app;

-- The daily run for the current rooftop (RLS applies: it runs as the caller). Safe to run any number of times a day.
--  * an unpaid installment past its due date is 'late'
--  * past the grace days, it is charged the loan's late fee once, capped by the state's rule (bhph.state_rule)
--  * next_due_date = the oldest unpaid installment; days_past_due counts from it
-- p_today defaults to today in the rooftop's time zone.
CREATE FUNCTION bhph.assess_loans(p_today date DEFAULT NULL) RETURNS integer
  LANGUAGE plpgsql
AS $$
DECLARE
  v_today date := p_today;
  v_state text;
  r bhph.state_rule;
  l record;
  s record;
  v_fee numeric(12,2);
  v_entry uuid;
  v_fees int := 0;
BEGIN
  SELECT d.state, (now() AT TIME ZONE d.timezone)::date INTO v_state, v_today
    FROM platform.dealership d WHERE d.id = platform.current_dealership_id();
  v_today := coalesce(p_today, v_today);
  SELECT * INTO r FROM bhph.state_rule WHERE state = v_state;

  FOR l IN SELECT * FROM bhph.loan_account WHERE status = 'active' ORDER BY id FOR UPDATE LOOP
    UPDATE bhph.payment_schedule SET status = 'late'
     WHERE loan_account_id = l.id AND status IN ('scheduled', 'partial') AND due_date < v_today;

    IF coalesce(l.late_fee_amount, 0) > 0 THEN
      FOR s IN SELECT * FROM bhph.payment_schedule
                WHERE loan_account_id = l.id AND status = 'late' AND late_fee_charged IS NULL
                  AND due_date + coalesce(l.late_fee_grace_days, 0) < v_today
                ORDER BY installment_no LOOP
        v_fee := least(l.late_fee_amount,
                       coalesce(r.late_fee_max_amount, l.late_fee_amount),
                       coalesce(round(s.amount_due * r.late_fee_max_pct / 100, 2), l.late_fee_amount));
        UPDATE bhph.payment_schedule SET late_fee_charged = v_fee
         WHERE loan_account_id = l.id AND installment_no = s.installment_no;
        CONTINUE WHEN v_fee <= 0;
        INSERT INTO bhph.loan_ledger (loan_account_id, txn_type, effective_date, fees_delta,
                                      principal_balance_after, interest_due_after, fees_due_after, memo)
        SELECT l.id, 'late_fee', v_today, v_fee, a.principal_balance, a.interest_due, a.fees_due + v_fee,
               'Late fee, payment #' || s.installment_no || ' due ' || to_char(s.due_date, 'MM/DD/YYYY')
          FROM bhph.loan_account a WHERE a.id = l.id;
        INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
        VALUES (l.dealership_id, 'BHPH', v_today, 'loan_account', l.id,
                'Late fee, loan ' || l.account_number || ', payment #' || s.installment_no)
        RETURNING id INTO v_entry;
        INSERT INTO platform.accounting_line (entry_id, posting_code, control_number, debit, credit) VALUES
          (v_entry, 'BHPH_FEES_RECV', l.account_number, v_fee, 0),
          (v_entry, 'BHPH_FEE_INCOME', l.account_number, 0, v_fee);
        v_fees := v_fees + 1;
      END LOOP;
    END IF;

    UPDATE bhph.loan_account a SET next_due_date = n.due, days_past_due = greatest(0, v_today - coalesce(n.due, v_today)), updated_at = now()
      FROM (SELECT min(due_date) AS due FROM bhph.payment_schedule
             WHERE loan_account_id = l.id AND status IN ('scheduled', 'partial', 'late')) n
     WHERE a.id = l.id;
  END LOOP;
  RETURN v_fees;
END $$;
GRANT EXECUTE ON FUNCTION bhph.assess_loans(date) TO dmsamurai_app;

-- migrate:down
DROP FUNCTION bhph.assess_loans(date);
DROP FUNCTION bhph.dealerships_with_active_loans();
DELETE FROM sales.document_text WHERE kind = 'loan_terms';
ALTER TABLE sales.document_text DROP CONSTRAINT document_text_kind_check;
ALTER TABLE sales.document_text ADD CONSTRAINT document_text_kind_check
  CHECK (kind IN ('sale_terms', 'return_policy', 'privacy_notice'));
ALTER TABLE bhph.payment_schedule DROP COLUMN late_fee_charged;
DROP TABLE sales.deal_bhph_terms;
