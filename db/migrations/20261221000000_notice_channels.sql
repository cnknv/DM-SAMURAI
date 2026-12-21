-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Automatic loan notices switch on and off per channel: 'payment_receipt.sms', 'payment_reminder.email'… in one list.
-- Replaces the receipts on/off switch; "reminder off" and "no past-due days" become "no channel ticked".
ALTER TABLE comm.settings
  ADD COLUMN auto_notices TEXT[] NOT NULL DEFAULT '{payment_receipt.sms,payment_receipt.email,payment_reminder.sms,payment_reminder.email,past_due_notice.sms,past_due_notice.email}'
    CHECK (auto_notices <@ ARRAY['payment_receipt.sms','payment_receipt.email','payment_reminder.sms','payment_reminder.email',
                                 'past_due_notice.sms','past_due_notice.email']);

UPDATE comm.settings SET auto_notices = ARRAY(
  SELECT n FROM unnest(auto_notices) n
   WHERE (payment_receipts OR n NOT LIKE 'payment_receipt.%')
     AND (payment_reminder_days > 0 OR n NOT LIKE 'payment_reminder.%')
     AND (cardinality(past_due_notice_days) > 0 OR n NOT LIKE 'past_due_notice.%'));
UPDATE comm.settings SET payment_reminder_days = 2 WHERE payment_reminder_days = 0;
UPDATE comm.settings SET past_due_notice_days = '{3,10}' WHERE cardinality(past_due_notice_days) = 0;

ALTER TABLE comm.settings DROP COLUMN payment_receipts;

-- migrate:down
ALTER TABLE comm.settings ADD COLUMN payment_receipts BOOLEAN NOT NULL DEFAULT true;
UPDATE comm.settings SET
  payment_receipts      = auto_notices && ARRAY['payment_receipt.sms','payment_receipt.email'],
  payment_reminder_days = CASE WHEN auto_notices && ARRAY['payment_reminder.sms','payment_reminder.email'] THEN payment_reminder_days ELSE 0 END,
  past_due_notice_days  = CASE WHEN auto_notices && ARRAY['past_due_notice.sms','past_due_notice.email'] THEN past_due_notice_days ELSE '{}' END;
ALTER TABLE comm.settings DROP COLUMN auto_notices;
