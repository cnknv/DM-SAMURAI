-- migrate:up
-- #####################################################################
-- COMMUNICATIONS — SMS (Twilio) and email (SendGrid, or plain SMTP)
--
--   platform.integration_credential   encrypted API keys per dealership
--   comm.settings                     quiet hours, limits, default senders
--   comm.sender_identity              Twilio numbers / SendGrid senders + registration status
--   comm.message_template             reusable texts & emails (English / Spanish)
--   comm.conversation                 two-way SMS threads with a customer
--   comm.message                      every message sent or received
--   comm.message_event                raw delivery events from Twilio / SendGrid webhooks
--   comm.suppression                  who must not be contacted (STOP, unsubscribe, bounce)
--
-- Sending is always asynchronous: the app inserts comm.message (status 'queued')
-- plus an outbox event; the worker sends it and records the provider id.
-- #####################################################################

-- ---------------------------------------------------------------------
-- Encrypted credentials for any integration (Twilio, SendGrid, QuickBooks…)
-- ---------------------------------------------------------------------
CREATE TABLE platform.integration_credential (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    provider        TEXT NOT NULL CHECK (provider IN ('twilio','sendgrid','smtp','quickbooks_online')),
    config          JSONB NOT NULL DEFAULT '{}',   -- NON-secret settings, e.g. {"accountSid": "AC…", "messagingServiceSid": "MG…"}
    secret_encrypted BYTEA,                        -- AES-256-GCM (DS_MASTER_KEY) of the secret JSON: auth token / API key
    secret_key_id   TEXT,                          -- which master key encrypted it (rotation)
    status          TEXT NOT NULL DEFAULT 'unverified'
                    CHECK (status IN ('unverified','active','failed','disabled')),
    last_verified_at TIMESTAMPTZ,
    last_error      TEXT,
    created_by      UUID REFERENCES platform.app_user(id),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (dealership_id, provider)
);
CREATE TRIGGER trg_touch BEFORE UPDATE ON platform.integration_credential
    FOR EACH ROW EXECUTE FUNCTION platform.touch_updated_at();

CREATE SCHEMA IF NOT EXISTS comm;

-- ---------------------------------------------------------------------
-- Per-dealership sending rules
-- ---------------------------------------------------------------------
CREATE TABLE comm.settings (
    dealership_id   UUID PRIMARY KEY REFERENCES platform.dealership(id),
    sms_enabled     BOOLEAN NOT NULL DEFAULT false,
    email_enabled   BOOLEAN NOT NULL DEFAULT false,
    email_provider  TEXT NOT NULL DEFAULT 'smtp' CHECK (email_provider IN ('sendgrid','smtp')),
    -- no marketing / collections messages outside these hours, in the RECIPIENT's time zone
    quiet_hours_start TIME NOT NULL DEFAULT '21:00',
    quiet_hours_end   TIME NOT NULL DEFAULT '08:00',
    collections_max_texts_per_week SMALLINT NOT NULL DEFAULT 7,
    collections_allowed_days SMALLINT[] NOT NULL DEFAULT '{1,2,3,4,5,6}',   -- ISO weekday, 7 = Sunday
    default_sms_sender_id   UUID,               -- FK added below
    default_email_sender_id UUID,
    stop_footer_sms TEXT NOT NULL DEFAULT 'Reply STOP to opt out.',
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (collections_max_texts_per_week BETWEEN 0 AND 50)
);

-- ---------------------------------------------------------------------
-- Who messages come FROM
-- ---------------------------------------------------------------------
CREATE TABLE comm.sender_identity (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    channel         TEXT NOT NULL CHECK (channel IN ('sms','email')),
    label           TEXT NOT NULL,              -- "Main line", "Service", "Collections"
    -- SMS
    phone_e164      TEXT CHECK (phone_e164 ~ '^\+[1-9][0-9]{7,14}$'),
    twilio_phone_sid TEXT,                      -- PN…
    twilio_messaging_service_sid TEXT,          -- MG…
    a2p_brand_status TEXT CHECK (a2p_brand_status IN ('not_started','pending','approved','failed')),
    a2p_campaign_status TEXT CHECK (a2p_campaign_status IN ('not_started','pending','approved','failed')),
    a2p_use_case    TEXT,                       -- e.g. MIXED, CUSTOMER_CARE, ACCOUNT_NOTIFICATION
    -- Email
    email_address   TEXT,
    display_name    TEXT,
    reply_to        TEXT,
    domain_verified BOOLEAN NOT NULL DEFAULT false,   -- SPF/DKIM via SendGrid domain authentication
    purpose_scope   TEXT[] NOT NULL DEFAULT '{}',     -- empty = any purpose; else e.g. {collections}
    is_active       BOOLEAN NOT NULL DEFAULT true,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (channel = 'sms'   AND phone_e164 IS NOT NULL
        OR channel = 'email' AND email_address IS NOT NULL)
);
CREATE UNIQUE INDEX uq_sender_phone ON comm.sender_identity(phone_e164) WHERE phone_e164 IS NOT NULL;

ALTER TABLE comm.settings
    ADD CONSTRAINT fk_settings_sms_sender   FOREIGN KEY (default_sms_sender_id)   REFERENCES comm.sender_identity(id),
    ADD CONSTRAINT fk_settings_email_sender FOREIGN KEY (default_email_sender_id) REFERENCES comm.sender_identity(id);

-- ---------------------------------------------------------------------
-- Templates. dealership_id NULL = built-in default the dealer can copy and edit.
-- Variables use {{double_braces}}: {{customer.first_name}}, {{loan.amount_due}}, {{ro.number}}…
-- ---------------------------------------------------------------------
CREATE TABLE comm.message_template (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID REFERENCES platform.dealership(id),
    code            TEXT NOT NULL,              -- stable key, e.g. payment_reminder
    channel         TEXT NOT NULL CHECK (channel IN ('sms','email')),
    locale          TEXT NOT NULL DEFAULT 'en' CHECK (locale IN ('en','es')),
    category        TEXT NOT NULL CHECK (category IN ('transactional','service','collections','marketing','account')),
    purpose         TEXT NOT NULL,              -- see comm.message.purpose
    name            TEXT NOT NULL,
    subject         TEXT,                       -- email only
    body_text       TEXT NOT NULL,
    body_html       TEXT,                       -- email only
    sendgrid_template_id TEXT,                  -- optional: use a SendGrid dynamic template instead
    is_active       BOOLEAN NOT NULL DEFAULT true,
    version         INTEGER NOT NULL DEFAULT 1,
    updated_by      UUID REFERENCES platform.app_user(id),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (channel = 'sms' OR subject IS NOT NULL)
);
CREATE UNIQUE INDEX uq_template_dealer ON comm.message_template(dealership_id, code, channel, locale) WHERE dealership_id IS NOT NULL;
CREATE UNIQUE INDEX uq_template_default ON comm.message_template(code, channel, locale) WHERE dealership_id IS NULL;

-- ---------------------------------------------------------------------
-- Two-way SMS threads (the "inbox")
-- ---------------------------------------------------------------------
CREATE TABLE comm.conversation (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    channel         TEXT NOT NULL DEFAULT 'sms' CHECK (channel IN ('sms','email')),
    customer_id     UUID REFERENCES master.customer(id),     -- NULL until we match the number
    customer_address TEXT NOT NULL,                          -- customer's E.164 number or email
    sender_identity_id UUID NOT NULL REFERENCES comm.sender_identity(id),
    assigned_user_id UUID REFERENCES platform.app_user(id),
    department      TEXT CHECK (department IN ('sales','service','collections','general')),
    status          TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','waiting','closed')),
    unread_count    INTEGER NOT NULL DEFAULT 0,
    last_message_at TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (sender_identity_id, customer_address)
);

-- ---------------------------------------------------------------------
-- Every message, in or out
-- ---------------------------------------------------------------------
CREATE TABLE comm.message (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    channel         TEXT NOT NULL CHECK (channel IN ('sms','email')),
    direction       TEXT NOT NULL CHECK (direction IN ('outbound','inbound')),
    provider        TEXT NOT NULL CHECK (provider IN ('twilio','sendgrid','smtp')),
    conversation_id UUID REFERENCES comm.conversation(id),
    customer_id     UUID REFERENCES master.customer(id),
    sender_identity_id UUID REFERENCES comm.sender_identity(id),
    from_address    TEXT NOT NULL,
    to_address      TEXT NOT NULL,
    category        TEXT NOT NULL CHECK (category IN ('transactional','service','collections','marketing','account')),
    purpose         TEXT NOT NULL CHECK (purpose IN
                    ('staff_invite','password_reset','two_factor',
                     'deal_documents','payment_receipt','payment_reminder','past_due_notice','promise_reminder',
                     'insurance_lapse','repo_notice','right_to_cure_notice',
                     'appointment_confirmation','appointment_reminder','ro_estimate_approval','ro_status_update',
                     'vehicle_ready','declined_work_followup','maintenance_reminder','inspection_report',
                     'lead_response','campaign','manual','inbound')),
    template_id     UUID REFERENCES comm.message_template(id),
    template_version INTEGER,
    subject         TEXT,
    body            TEXT NOT NULL,              -- rendered text actually sent / received
    media_urls      TEXT[],                     -- MMS photos (inspection pictures)
    -- what the message is about (loose reference)
    related_type    TEXT,                       -- loan_account, repair_order, deal, lead, campaign, service_reminder, app_user
    related_id      UUID,
    -- consent evidence at send time (why we were allowed to send this)
    consent_basis   TEXT CHECK (consent_basis IN
                    ('express_written','express','transactional_relationship','inbound_reply','not_required')),
    -- lifecycle
    status          TEXT NOT NULL DEFAULT 'queued' CHECK (status IN
                    ('draft','queued','scheduled','sending','sent','delivered','undelivered','failed',
                     'received','bounced','dropped','opened','clicked','spam_report','blocked','canceled')),
    blocked_reason  TEXT,                       -- suppressed, no_consent, quiet_hours, frequency_cap, not_configured
    scheduled_for   TIMESTAMPTZ,                -- e.g. pushed past quiet hours
    provider_message_id TEXT,                   -- Twilio SM…/MM… sid, SendGrid sg_message_id
    error_code      TEXT,
    error_message   TEXT,
    segments        SMALLINT,
    price           NUMERIC(10,5),              -- provider cost, for the dealer's usage report
    price_currency  CHAR(3),
    sent_by         UUID REFERENCES platform.app_user(id),      -- NULL = automated
    queued_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    sent_at         TIMESTAMPTZ,
    delivered_at    TIMESTAMPTZ,
    read_at         TIMESTAMPTZ,                -- staff read an inbound message
    attempts        SMALLINT NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX uq_message_provider_id ON comm.message(provider, provider_message_id) WHERE provider_message_id IS NOT NULL;
CREATE INDEX ix_message_customer   ON comm.message(customer_id, queued_at DESC);
CREATE INDEX ix_message_convo      ON comm.message(conversation_id, queued_at);
CREATE INDEX ix_message_to_send    ON comm.message(scheduled_for) WHERE status IN ('queued','scheduled');
CREATE INDEX ix_message_related    ON comm.message(related_type, related_id);
CREATE INDEX ix_message_freq       ON comm.message(dealership_id, to_address, category, queued_at DESC) WHERE direction = 'outbound';

-- Raw webhook events (Twilio status callbacks, SendGrid event webhook). Idempotent by event key.
CREATE TABLE comm.message_event (
    id              BIGSERIAL PRIMARY KEY,
    provider        TEXT NOT NULL CHECK (provider IN ('twilio','sendgrid')),
    provider_event_id TEXT NOT NULL,            -- SendGrid sg_event_id; Twilio: sid + status
    provider_message_id TEXT,
    message_id      UUID REFERENCES comm.message(id),
    event_type      TEXT NOT NULL,              -- queued, sent, delivered, undelivered, bounce, open, click, spamreport, unsubscribe…
    payload         JSONB NOT NULL,
    signature_valid BOOLEAN NOT NULL,           -- we store but never act on unsigned events
    occurred_at     TIMESTAMPTZ,
    received_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (provider, provider_event_id)
);

-- ---------------------------------------------------------------------
-- Do-not-contact list. Checked before EVERY outbound message.
-- ---------------------------------------------------------------------
CREATE TABLE comm.suppression (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    channel         TEXT NOT NULL CHECK (channel IN ('sms','email')),
    address         TEXT NOT NULL,              -- E.164 number or lower-cased email
    scope           TEXT NOT NULL DEFAULT 'all' CHECK (scope IN ('all','marketing','collections')),
    reason          TEXT NOT NULL CHECK (reason IN
                    ('stop_keyword','unsubscribe_link','bounce','spam_report','invalid_number',
                     'customer_request','staff_added','legal_hold')),
    source_message_id UUID REFERENCES comm.message(id),
    customer_id     UUID REFERENCES master.customer(id),
    note            TEXT,
    created_by      UUID REFERENCES platform.app_user(id),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    lifted_at       TIMESTAMPTZ,                -- e.g. customer texted START
    lifted_reason   TEXT
);
CREATE UNIQUE INDEX uq_suppression_active ON comm.suppression(dealership_id, channel, address, scope) WHERE lifted_at IS NULL;

-- ---------------------------------------------------------------------
-- Link existing activity to the actual message sent
-- ---------------------------------------------------------------------
ALTER TABLE bhph.collection_activity   ADD COLUMN comm_message_id UUID REFERENCES comm.message(id);
ALTER TABLE service.service_reminder   ADD COLUMN comm_message_id UUID REFERENCES comm.message(id);
ALTER TABLE sales.campaign_recipient   ADD COLUMN comm_message_id UUID REFERENCES comm.message(id);
ALTER TABLE master.customer_activity   ADD COLUMN comm_message_id UUID REFERENCES comm.message(id);

-- ---------------------------------------------------------------------
-- Reports
-- ---------------------------------------------------------------------
-- Inbox: open conversations, newest first
CREATE VIEW comm.v_inbox AS
SELECT c.id, c.dealership_id, c.department, c.status, c.unread_count, c.last_message_at,
       c.customer_address, cu.first_name, cu.last_name, c.assigned_user_id,
       (SELECT m.body FROM comm.message m WHERE m.conversation_id = c.id
         ORDER BY m.queued_at DESC LIMIT 1) AS last_message
FROM comm.conversation c
LEFT JOIN master.customer cu ON cu.id = c.customer_id
WHERE c.status <> 'closed';

-- Monthly usage & delivery per dealership (cost transparency for the dealer)
CREATE VIEW comm.v_monthly_usage AS
SELECT dealership_id, date_trunc('month', queued_at)::date AS month, channel, category,
       COUNT(*) FILTER (WHERE direction = 'outbound')                                   AS sent,
       COUNT(*) FILTER (WHERE status IN ('delivered','opened','clicked'))               AS delivered,
       COUNT(*) FILTER (WHERE status IN ('failed','undelivered','bounced','dropped'))   AS failed,
       COUNT(*) FILTER (WHERE status = 'blocked')                                       AS blocked,
       COUNT(*) FILTER (WHERE direction = 'inbound')                                    AS received,
       SUM(segments)                                                                    AS sms_segments,
       SUM(price)                                                                       AS provider_cost
FROM comm.message
GROUP BY dealership_id, month, channel, category;

-- ---------------------------------------------------------------------
-- Built-in default templates (dealers copy & edit). English + Spanish for the key ones.
-- ---------------------------------------------------------------------
INSERT INTO comm.message_template (code, channel, locale, category, purpose, name, subject, body_text) VALUES
('payment_reminder','sms','en','collections','payment_reminder','Payment reminder', NULL,
 'Hi {{customer.first_name}}, this is {{dealership.name}}. Your payment of {{loan.payment_amount}} is due {{loan.next_due_date}}. Pay online: {{links.pay}}'),
('payment_reminder','sms','es','collections','payment_reminder','Recordatorio de pago', NULL,
 'Hola {{customer.first_name}}, le saluda {{dealership.name}}. Su pago de {{loan.payment_amount}} vence el {{loan.next_due_date}}. Pague en línea: {{links.pay}}'),
('past_due_notice','sms','en','collections','past_due_notice','Past due notice', NULL,
 'Hi {{customer.first_name}}, {{dealership.name}} here. Your account is {{loan.days_past_due}} days past due ({{loan.amount_past_due}}). Please call us at {{dealership.phone}} or pay at {{links.pay}}'),
('past_due_notice','sms','es','collections','past_due_notice','Aviso de pago atrasado', NULL,
 'Hola {{customer.first_name}}, le saluda {{dealership.name}}. Su cuenta tiene {{loan.days_past_due}} días de atraso ({{loan.amount_past_due}}). Llámenos al {{dealership.phone}} o pague en {{links.pay}}'),
('payment_receipt','sms','en','transactional','payment_receipt','Payment receipt', NULL,
 'Thank you {{customer.first_name}}! We received your payment of {{payment.amount}} on {{payment.date}}. Next payment: {{loan.next_due_date}}. – {{dealership.name}}'),
('payment_receipt','sms','es','transactional','payment_receipt','Recibo de pago', NULL,
 '¡Gracias {{customer.first_name}}! Recibimos su pago de {{payment.amount}} el {{payment.date}}. Próximo pago: {{loan.next_due_date}}. – {{dealership.name}}'),
('appointment_reminder','sms','en','service','appointment_reminder','Service appointment reminder', NULL,
 'Reminder: your {{vehicle.year_make_model}} is scheduled at {{dealership.name}} on {{appointment.date}} at {{appointment.time}}. Reply C to confirm or call {{dealership.phone}}.'),
('appointment_reminder','sms','es','service','appointment_reminder','Recordatorio de cita', NULL,
 'Recordatorio: su {{vehicle.year_make_model}} tiene cita en {{dealership.name}} el {{appointment.date}} a las {{appointment.time}}. Responda C para confirmar o llame al {{dealership.phone}}.'),
('ro_estimate_approval','sms','en','service','ro_estimate_approval','Estimate approval', NULL,
 '{{dealership.name}}: we inspected your {{vehicle.year_make_model}}. Recommended work: {{ro.recommended_total}}. Review photos and approve: {{links.estimate}}'),
('vehicle_ready','sms','en','service','vehicle_ready','Vehicle ready', NULL,
 'Good news {{customer.first_name}} — your {{vehicle.year_make_model}} is ready for pickup at {{dealership.name}}. Total: {{ro.total}}. Pay ahead: {{links.ro_pay}}'),
('vehicle_ready','sms','es','service','vehicle_ready','Vehículo listo', NULL,
 'Buenas noticias {{customer.first_name}}: su {{vehicle.year_make_model}} está listo para recoger en {{dealership.name}}. Total: {{ro.total}}. Pague por adelantado: {{links.ro_pay}}'),
('maintenance_reminder','sms','en','service','maintenance_reminder','Maintenance due', NULL,
 'Hi {{customer.first_name}}, your {{vehicle.year_make_model}} is due for {{reminder.service}}. Book with {{dealership.name}}: {{links.book}}'),
('lead_response','sms','en','marketing','lead_response','First reply to a new lead', NULL,
 'Hi {{customer.first_name}}, thanks for your interest in the {{vehicle.year_make_model}} at {{dealership.name}}. When would you like to come see it?'),
('staff_invite','email','en','account','staff_invite','Staff invitation', 'You''re invited to {{dealership.name}} on DM Samurai',
 E'Hi {{user.first_name}},\n\n{{inviter.name}} invited you to {{dealership.name}} on DM Samurai.\nAccept the invitation: {{links.invite}}\n\nThis link expires in 7 days.'),
('password_reset','email','en','account','password_reset','Password reset', 'Reset your DM Samurai password',
 E'Someone asked to reset the password for {{user.email}}.\nReset it here: {{links.reset}}\n\nIf this wasn''t you, ignore this email.'),
('deal_documents','email','en','transactional','deal_documents','Your deal documents', 'Your documents from {{dealership.name}}',
 E'Hi {{customer.first_name}},\n\nThank you for your purchase of the {{vehicle.year_make_model}}. Your signed documents are attached.\n\n{{dealership.name}}\n{{dealership.phone}}'),
('inspection_report','email','en','service','inspection_report','Inspection report', 'Inspection results for your {{vehicle.year_make_model}}',
 E'Hi {{customer.first_name}},\n\nWe inspected your {{vehicle.year_make_model}}. See photos and recommendations: {{links.inspection}}\n\n{{dealership.name}}');

-- grants for the new schema (runtime role)
GRANT USAGE ON SCHEMA comm TO dmsamurai_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA comm TO dmsamurai_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA comm TO dmsamurai_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON platform.integration_credential TO dmsamurai_app;
-- raw webhook events are evidence: append-only for the app
REVOKE UPDATE, DELETE ON comm.message_event FROM dmsamurai_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA comm GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO dmsamurai_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA comm GRANT USAGE, SELECT ON SEQUENCES TO dmsamurai_app;

-- migrate:down
ALTER TABLE master.customer_activity  DROP COLUMN IF EXISTS comm_message_id;
ALTER TABLE sales.campaign_recipient  DROP COLUMN IF EXISTS comm_message_id;
ALTER TABLE service.service_reminder  DROP COLUMN IF EXISTS comm_message_id;
ALTER TABLE bhph.collection_activity  DROP COLUMN IF EXISTS comm_message_id;
DROP SCHEMA IF EXISTS comm CASCADE;
DROP TABLE IF EXISTS platform.integration_credential;
