-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Customer notifications for BHPH loans: payment receipts, payment reminders before the due date, past-due notices.
-- Per-rooftop switches on comm.settings; email versions of the loan templates (English + Spanish); the built-in SMS
-- reminder and past-due texts lose their "pay online" link until online payments exist (an empty link can't render).
ALTER TABLE comm.settings
  ADD COLUMN payment_receipts        BOOLEAN    NOT NULL DEFAULT true,
  ADD COLUMN payment_reminder_days   SMALLINT   NOT NULL DEFAULT 2 CHECK (payment_reminder_days BETWEEN 0 AND 14), -- 0 = off
  ADD COLUMN past_due_notice_days    SMALLINT[] NOT NULL DEFAULT '{3,10}'                                        -- empty = off
    CHECK (past_due_notice_days <@ ARRAY[1,2,3,4,5,6,7,10,14,15,20,21,30,45,60,90]::smallint[]);

-- ("one notice per loan per kind per day" uses the existing ix_message_related)

UPDATE comm.message_template SET body_text =
  'Hi {{customer.first_name}}, this is {{dealership.name}}. Your payment of {{loan.payment_amount}} is due {{loan.next_due_date}}. Questions? Call {{dealership.phone}}.'
 WHERE dealership_id IS NULL AND code = 'payment_reminder' AND channel = 'sms' AND locale = 'en';
UPDATE comm.message_template SET body_text =
  'Hola {{customer.first_name}}, le saluda {{dealership.name}}. Su pago de {{loan.payment_amount}} vence el {{loan.next_due_date}}. ¿Preguntas? Llame al {{dealership.phone}}.'
 WHERE dealership_id IS NULL AND code = 'payment_reminder' AND channel = 'sms' AND locale = 'es';
UPDATE comm.message_template SET body_text =
  'Hi {{customer.first_name}}, {{dealership.name}} here. Your account is {{loan.days_past_due}} days past due ({{loan.amount_past_due}}). Please call us at {{dealership.phone}}.'
 WHERE dealership_id IS NULL AND code = 'past_due_notice' AND channel = 'sms' AND locale = 'en';
UPDATE comm.message_template SET body_text =
  'Hola {{customer.first_name}}, le saluda {{dealership.name}}. Su cuenta tiene {{loan.days_past_due}} días de atraso ({{loan.amount_past_due}}). Llámenos al {{dealership.phone}}.'
 WHERE dealership_id IS NULL AND code = 'past_due_notice' AND channel = 'sms' AND locale = 'es';

INSERT INTO comm.message_template (code, channel, locale, category, purpose, name, subject, body_text) VALUES
('payment_reminder','email','en','collections','payment_reminder','Payment reminder', 'Your payment to {{dealership.name}} is due {{loan.next_due_date}}',
 E'Hi {{customer.first_name}},\n\nThis is a friendly reminder that your payment of {{loan.payment_amount}} on account {{loan.account_number}} is due {{loan.next_due_date}}.\n\nQuestions? Call us at {{dealership.phone}}.\n\n{{dealership.name}}'),
('payment_reminder','email','es','collections','payment_reminder','Recordatorio de pago', 'Su pago a {{dealership.name}} vence el {{loan.next_due_date}}',
 E'Hola {{customer.first_name}},\n\nLe recordamos que su pago de {{loan.payment_amount}} de la cuenta {{loan.account_number}} vence el {{loan.next_due_date}}.\n\n¿Preguntas? Llámenos al {{dealership.phone}}.\n\n{{dealership.name}}'),
('past_due_notice','email','en','collections','past_due_notice','Past due notice', 'Your account with {{dealership.name}} is past due',
 E'Hi {{customer.first_name}},\n\nYour account {{loan.account_number}} is {{loan.days_past_due}} days past due. The amount past due is {{loan.amount_past_due}}.\n\nPlease call us at {{dealership.phone}} so we can help.\n\n{{dealership.name}}'),
('past_due_notice','email','es','collections','past_due_notice','Aviso de pago atrasado', 'Su cuenta con {{dealership.name}} está atrasada',
 E'Hola {{customer.first_name}},\n\nSu cuenta {{loan.account_number}} tiene {{loan.days_past_due}} días de atraso. El monto atrasado es {{loan.amount_past_due}}.\n\nLlámenos al {{dealership.phone}} para ayudarle.\n\n{{dealership.name}}'),
('payment_receipt','email','en','transactional','payment_receipt','Payment receipt', 'Receipt: your payment to {{dealership.name}}',
 E'Hi {{customer.first_name}},\n\nThank you! We received your payment of {{payment.amount}} on {{payment.date}} for account {{loan.account_number}}.\nReceipt number: {{payment.receipt_number}}\nNext payment: {{loan.next_due_date}}\n\n{{dealership.name}}\n{{dealership.phone}}'),
('payment_receipt','email','es','transactional','payment_receipt','Recibo de pago', 'Recibo: su pago a {{dealership.name}}',
 E'Hola {{customer.first_name}},\n\n¡Gracias! Recibimos su pago de {{payment.amount}} el {{payment.date}} para la cuenta {{loan.account_number}}.\nNúmero de recibo: {{payment.receipt_number}}\nPróximo pago: {{loan.next_due_date}}\n\n{{dealership.name}}\n{{dealership.phone}}');

-- migrate:down
DELETE FROM comm.message_template WHERE dealership_id IS NULL AND channel = 'email'
   AND code IN ('payment_reminder', 'past_due_notice', 'payment_receipt');
UPDATE comm.message_template SET body_text =
  'Hi {{customer.first_name}}, this is {{dealership.name}}. Your payment of {{loan.payment_amount}} is due {{loan.next_due_date}}. Pay online: {{links.pay}}'
 WHERE dealership_id IS NULL AND code = 'payment_reminder' AND channel = 'sms' AND locale = 'en';
UPDATE comm.message_template SET body_text =
  'Hola {{customer.first_name}}, le saluda {{dealership.name}}. Su pago de {{loan.payment_amount}} vence el {{loan.next_due_date}}. Pague en línea: {{links.pay}}'
 WHERE dealership_id IS NULL AND code = 'payment_reminder' AND channel = 'sms' AND locale = 'es';
UPDATE comm.message_template SET body_text =
  'Hi {{customer.first_name}}, {{dealership.name}} here. Your account is {{loan.days_past_due}} days past due ({{loan.amount_past_due}}). Please call us at {{dealership.phone}} or pay at {{links.pay}}'
 WHERE dealership_id IS NULL AND code = 'past_due_notice' AND channel = 'sms' AND locale = 'en';
UPDATE comm.message_template SET body_text =
  'Hola {{customer.first_name}}, le saluda {{dealership.name}}. Su cuenta tiene {{loan.days_past_due}} días de atraso ({{loan.amount_past_due}}). Llámenos al {{dealership.phone}} o pague en {{links.pay}}'
 WHERE dealership_id IS NULL AND code = 'past_due_notice' AND channel = 'sms' AND locale = 'es';
ALTER TABLE comm.settings DROP COLUMN past_due_notice_days, DROP COLUMN payment_reminder_days, DROP COLUMN payment_receipts;
