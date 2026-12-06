-- =============================================================================
-- DM Samurai DMS — 20 CRM: customers, consent, owned vehicles, leads, BDC, appointments
-- =============================================================================

CREATE TABLE crm.customer (
  id                bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  dealer_group_id   bigint NOT NULL REFERENCES core.dealer_group(id),
  customer_number   text,
  customer_type     text NOT NULL DEFAULT 'individual' CHECK (customer_type IN ('individual','business')),
  first_name        text,
  middle_name       text,
  last_name         text,
  suffix            text,
  business_name     text,
  email             text,
  phone_mobile      text,
  phone_home        text,
  phone_work        text,
  date_of_birth     date,
  drivers_license_no text,
  drivers_license_state char(2),
  preferred_contact text CHECK (preferred_contact IN ('phone','text','email')),
  preferred_language text NOT NULL DEFAULT 'en',
  -- Communication consent (TCPA / CAN-SPAM). Null = never given.
  consent_call_at   timestamptz,
  consent_text_at   timestamptz,
  consent_email_at  timestamptz,
  do_not_contact    boolean NOT NULL DEFAULT false,
  primary_rooftop_id bigint REFERENCES core.rooftop(id),
  notes             text,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CHECK (
    (customer_type = 'individual' AND last_name IS NOT NULL) OR
    (customer_type = 'business'   AND business_name IS NOT NULL)
  ),
  UNIQUE (dealer_group_id, customer_number)
);
CREATE INDEX customer_name_idx  ON crm.customer (dealer_group_id, lower(last_name), lower(first_name));
CREATE INDEX customer_email_idx ON crm.customer (dealer_group_id, lower(email));
CREATE INDEX customer_phone_idx ON crm.customer (dealer_group_id, phone_mobile);
COMMENT ON TABLE crm.customer IS 'People and businesses who buy or service vehicles. Shared across the group''s rooftops. Sensitive credit data lives in sales.credit_application, not here.';

CREATE TABLE crm.customer_address (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  customer_id    bigint NOT NULL REFERENCES crm.customer(id) ON DELETE CASCADE,
  address_type   text NOT NULL CHECK (address_type IN ('home','mailing','garaging','business','previous')),
  line1          text NOT NULL,
  line2          text,
  city           text NOT NULL,
  state          char(2) NOT NULL,
  postal_code    text NOT NULL,
  county         text,
  months_at_address int CHECK (months_at_address >= 0),
  is_current     boolean NOT NULL DEFAULT true
);
CREATE INDEX customer_address_customer_idx ON crm.customer_address (customer_id);

-- Vehicles a customer owns (for service history, equity mining, recalls).
CREATE TABLE crm.customer_vehicle (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  customer_id   bigint NOT NULL REFERENCES crm.customer(id) ON DELETE CASCADE,
  vehicle_id    bigint NOT NULL REFERENCES inv.vehicle(id),
  owned_from    date,
  owned_to      date,
  purchased_here boolean NOT NULL DEFAULT false,
  last_odometer integer CHECK (last_odometer >= 0),
  lienholder    text,
  payoff_estimate numeric(12,2),
  UNIQUE (customer_id, vehicle_id, owned_from)
);
CREATE INDEX customer_vehicle_vehicle_idx ON crm.customer_vehicle (vehicle_id);

CREATE TABLE crm.lead_source (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  dealer_group_id  bigint NOT NULL REFERENCES core.dealer_group(id),
  name             text NOT NULL,               -- 'Website', 'Cars.com', 'Walk-in', 'Phone', 'Referral', 'Service drive'
  channel          text NOT NULL CHECK (channel IN ('internet','third_party','walk_in','phone','referral','service','event','other')),
  monthly_cost     numeric(10,2) NOT NULL DEFAULT 0,
  UNIQUE (dealer_group_id, name)
);

CREATE TABLE crm.lead (
  id                   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id           bigint NOT NULL REFERENCES core.rooftop(id),
  customer_id          bigint NOT NULL REFERENCES crm.customer(id),
  lead_source_id       bigint REFERENCES crm.lead_source(id),
  source_detail        text,
  interest_condition   text CHECK (interest_condition IN ('new','used','cpo','any')),
  interest_unit_id     bigint REFERENCES inv.inventory_unit(id),
  interest_description text,             -- '2025 RAV4 hybrid, under $40k'
  has_trade            boolean,
  status               text NOT NULL DEFAULT 'new'
                       CHECK (status IN ('new','contacted','appointment_set','showed','working','sold','lost','duplicate')),
  lost_reason          text,
  salesperson_id       bigint REFERENCES core.app_user(id),
  bdc_rep_id           bigint REFERENCES core.app_user(id),
  first_response_at    timestamptz,
  received_at          timestamptz NOT NULL DEFAULT now(),
  closed_at            timestamptz,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CHECK (status <> 'lost' OR lost_reason IS NOT NULL)
);
CREATE INDEX lead_rooftop_status_idx ON crm.lead (rooftop_id, status, received_at DESC);
CREATE INDEX lead_customer_idx ON crm.lead (customer_id);
COMMENT ON TABLE crm.lead IS 'Sales opportunities, from first contact to sold or lost. first_response_at drives BDC response-time reporting.';

CREATE TABLE crm.activity (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id     bigint NOT NULL REFERENCES core.rooftop(id),
  customer_id    bigint NOT NULL REFERENCES crm.customer(id),
  lead_id        bigint REFERENCES crm.lead(id) ON DELETE SET NULL,
  user_id        bigint REFERENCES core.app_user(id),
  activity_type  text NOT NULL CHECK (activity_type IN ('call','text','email','note','visit','video','task')),
  direction      text CHECK (direction IN ('inbound','outbound')),
  outcome        text,             -- 'left voicemail', 'appointment set', …
  body           text,
  due_at         timestamptz,      -- for tasks
  completed_at   timestamptz,
  occurred_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX activity_customer_idx ON crm.activity (customer_id, occurred_at DESC);
CREATE INDEX activity_open_tasks_idx ON crm.activity (user_id, due_at) WHERE activity_type = 'task' AND completed_at IS NULL;
COMMENT ON TABLE crm.activity IS 'Every touch with a customer: calls, texts, emails, notes, visits, and follow-up tasks.';

CREATE TABLE crm.appointment (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rooftop_id       bigint NOT NULL REFERENCES core.rooftop(id),
  customer_id      bigint NOT NULL REFERENCES crm.customer(id),
  appointment_type text NOT NULL CHECK (appointment_type IN ('sales','test_drive','delivery','service','body_shop')),
  lead_id          bigint REFERENCES crm.lead(id) ON DELETE SET NULL,
  vehicle_id       bigint REFERENCES inv.vehicle(id),     -- service: the customer's car; sales: the car to show
  assigned_user_id bigint REFERENCES core.app_user(id),
  starts_at        timestamptz NOT NULL,
  ends_at          timestamptz,
  status           text NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled','confirmed','arrived','no_show','cancelled','completed')),
  transport        text CHECK (transport IN ('waiter','drop_off','loaner','shuttle','pickup_delivery')),
  notes            text,
  created_by       bigint REFERENCES core.app_user(id),
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at IS NULL OR ends_at > starts_at)
);
CREATE INDEX appointment_day_idx ON crm.appointment (rooftop_id, starts_at);
