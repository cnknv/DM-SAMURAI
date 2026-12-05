-- migrate:up

-- =====================================================================
--  DM Samurai — database schema (PostgreSQL 14+)
--
--  Built for small independent used-car dealers that sell cars AND run
--  their own repair shop, with optional buy-here-pay-here (BHPH).
--  No franchise/OEM features.
--
--  Schemas
--    platform  tenancy, users, external IDs, event outbox/inbox, partner
--              API access, audit, posting codes + QuickBooks export
--    master    customers, consent, activity timeline, vehicles, vendors
--    sales     acquisition, title tracking, recon, inventory, marketing,
--              leads, credit apps, deals, outside finance, deferred down
--              payments, temp tags, deal documents
--    bhph      in-house loan servicing: accounts, schedules, payments,
--              append-only balance ledger, collections, insurance, GPS,
--              repossession, per-state rules
--    service   the shop: appointments, repair orders, jobs, technicians,
--              inspections, parts, sublet, payments, service-contract
--              claims, reminders. One RO handles customer work, in-house
--              recon for lot cars, dealer-warranty repairs on cars we sold,
--              and repairs added to a BHPH loan.
--
--  Accounting: the app writes balanced entries using platform.posting_code
--  and syncs them to the dealer's QuickBooks (or Xero / CSV). The books
--  live there, not here.
-- =====================================================================

-- #####################################################################
-- PLATFORM — tenancy, users, cross-system identity, events, partner
-- access, audit, and accounting export.
-- #####################################################################
CREATE SCHEMA IF NOT EXISTS platform;

CREATE OR REPLACE FUNCTION platform.touch_updated_at() RETURNS trigger AS $$
BEGIN NEW.updated_at := now(); RETURN NEW; END; $$ LANGUAGE plpgsql;

CREATE TABLE platform.organization (           -- the paying customer (dealer group)
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name            TEXT NOT NULL,
    plan            TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE platform.dealership (             -- a rooftop
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES platform.organization(id),
    name            TEXT NOT NULL,
    legal_name      TEXT,
    address_line1   TEXT, address_line2 TEXT, city TEXT,
    state           CHAR(2), postal_code TEXT, country CHAR(2) NOT NULL DEFAULT 'US',
    phone           TEXT,
    timezone        TEXT NOT NULL DEFAULT 'America/Chicago',
    tax_id          TEXT,
    dealer_license_no TEXT,                    -- state dealer license
    dealer_license_expires DATE,
    default_doc_fee NUMERIC(12,2),
    sales_tax_rate  NUMERIC(7,4),              -- default; overridden per deal by jurisdiction
    is_active       BOOLEAN NOT NULL DEFAULT true,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE platform.app_user (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES platform.organization(id),
    email           TEXT NOT NULL,
    first_name      TEXT NOT NULL,
    last_name       TEXT NOT NULL,
    employee_number TEXT,
    auth_subject    TEXT UNIQUE,               -- Better Auth user id (auth.user.id); set when the invite is accepted
    is_active       BOOLEAN NOT NULL DEFAULT true,
    mfa_enabled     BOOLEAN NOT NULL DEFAULT false,
    last_login_at   TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX uq_user_email ON platform.app_user(lower(email));

CREATE TABLE platform.role (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    code            TEXT NOT NULL UNIQUE,
    name            TEXT NOT NULL,
    permissions     TEXT[] NOT NULL DEFAULT '{}'
);

CREATE TABLE platform.user_role (
    user_id         UUID NOT NULL REFERENCES platform.app_user(id) ON DELETE CASCADE,
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id) ON DELETE CASCADE,
    role_id         UUID NOT NULL REFERENCES platform.role(id),
    PRIMARY KEY (user_id, dealership_id, role_id)
);

-- Maps local records to their IDs in other systems: QuickBooks, auctions
-- (Manheim, ACV), listing sites, lenders, GPS vendors, credit bureaus.
CREATE TABLE platform.external_ref (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID REFERENCES platform.dealership(id),
    entity_type     TEXT NOT NULL,             -- dealership, customer, vehicle, user, ...
    entity_id       UUID NOT NULL,             -- local id
    system          TEXT NOT NULL,             -- 'quickbooks_online', 'manheim', 'acv', 'cars_com', 'routeone'
    external_id     TEXT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (system, entity_type, external_id),
    UNIQUE (system, entity_type, entity_id)
);

-- Transactional outbox: rows written in the same transaction as the business change,
-- then published to webhooks / integrations (listing sites, QuickBooks sync, GPS vendor).
CREATE TABLE platform.outbox_event (
    seq             BIGSERIAL PRIMARY KEY,
    event_id        UUID NOT NULL UNIQUE DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    event_type      TEXT NOT NULL,
    schema_version  SMALLINT NOT NULL DEFAULT 1,
    aggregate_type  TEXT NOT NULL,
    aggregate_id    UUID NOT NULL,
    payload         JSONB NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    published_at    TIMESTAMPTZ
);

-- Inbox: callbacks received from other systems (lender decisions, auction purchases,
-- payment processor); the unique key makes processing idempotent.
CREATE TABLE platform.inbox_event (
    id              BIGSERIAL PRIMARY KEY,
    source_system   TEXT NOT NULL,
    event_id        UUID NOT NULL,
    event_type      TEXT NOT NULL,
    dealership_id   UUID REFERENCES platform.dealership(id),
    payload         JSONB NOT NULL,
    received_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    processed_at    TIMESTAMPTZ,
    attempts        SMALLINT NOT NULL DEFAULT 0,
    last_error      TEXT,
    UNIQUE (source_system, event_id)
);

-- ---------- Partner access (dealer-controlled)
CREATE TABLE platform.integration_partner (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name            TEXT NOT NULL,
    partner_type    TEXT,
    contact_email   TEXT,
    certified_at    TIMESTAMPTZ,
    is_active       BOOLEAN NOT NULL DEFAULT true
);

CREATE TABLE platform.api_client (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    partner_id      UUID NOT NULL REFERENCES platform.integration_partner(id),
    client_id       TEXT NOT NULL UNIQUE,
    client_secret_hash TEXT NOT NULL,
    rate_limit_per_min INTEGER NOT NULL DEFAULT 600,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    revoked_at      TIMESTAMPTZ
);

CREATE TABLE platform.data_access_grant (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    partner_id      UUID NOT NULL REFERENCES platform.integration_partner(id),
    scopes          TEXT[] NOT NULL,
    includes_pii    BOOLEAN NOT NULL DEFAULT false,
    granted_by      UUID NOT NULL REFERENCES platform.app_user(id),
    granted_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    expires_at      TIMESTAMPTZ,
    revoked_at      TIMESTAMPTZ
);

CREATE TABLE platform.webhook_subscription (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    grant_id        UUID NOT NULL REFERENCES platform.data_access_grant(id) ON DELETE CASCADE,
    event_types     TEXT[] NOT NULL,
    target_url      TEXT NOT NULL,
    signing_secret_hash TEXT NOT NULL,
    is_active       BOOLEAN NOT NULL DEFAULT true
);

CREATE TABLE platform.api_access_log (
    id              BIGSERIAL PRIMARY KEY,
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    api_client_id   UUID REFERENCES platform.api_client(id),
    grant_id        UUID REFERENCES platform.data_access_grant(id),
    method          TEXT NOT NULL,
    resource        TEXT NOT NULL,
    record_count    INTEGER,
    status_code     SMALLINT,
    occurred_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE platform.audit_log (
    id              BIGSERIAL PRIMARY KEY,
    dealership_id   UUID REFERENCES platform.dealership(id),
    user_id         UUID REFERENCES platform.app_user(id),
    table_name      TEXT NOT NULL,
    record_id       UUID NOT NULL,
    action          TEXT NOT NULL CHECK (action IN ('insert','update','delete','view_pii','export')),
    changed_fields  JSONB,
    occurred_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE platform.data_export_job (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    requested_by    UUID NOT NULL REFERENCES platform.app_user(id),
    tables          TEXT[] NOT NULL,
    format          TEXT NOT NULL DEFAULT 'parquet' CHECK (format IN ('csv','parquet','jsonl')),
    status          TEXT NOT NULL DEFAULT 'queued' CHECK (status IN ('queued','running','done','failed')),
    output_uri      TEXT,
    requested_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    completed_at    TIMESTAMPTZ
);

-- ---------- Accounting export
-- The product does not keep the general ledger. It produces balanced postings
-- and syncs them to the dealer's books (QuickBooks Online is the main target).
-- posting_code (seeded at the bottom of this file) is the stable internal code;
-- gl_account_map points each code at the dealer's own account.
-- Stable chart of posting codes the app writes; rows seeded at the end of the file.
CREATE TABLE platform.posting_code (
    code            TEXT PRIMARY KEY,
    name            TEXT NOT NULL,
    qb_account_type TEXT NOT NULL,             -- QuickBooks Online account type
    normal_balance  CHAR(1) NOT NULL CHECK (normal_balance IN ('D','C')),
    control_type    TEXT CHECK (control_type IN ('stock','customer','vendor','loan','deal','none')),
    description     TEXT
);

CREATE TABLE platform.gl_account_map (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    posting_code    TEXT NOT NULL REFERENCES platform.posting_code(code),
    target_account_ref TEXT NOT NULL,          -- QuickBooks account id (or account # for Xero/CSV)
    target_account_name TEXT,
    department      TEXT,
    UNIQUE (dealership_id, posting_code)
);

CREATE TABLE platform.accounting_export_batch (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    target_system   TEXT NOT NULL,             -- quickbooks_online, quickbooks_desktop, xero, csv
    status          TEXT NOT NULL DEFAULT 'open'
                    CHECK (status IN ('open','exported','acknowledged','failed')),
    exported_at     TIMESTAMPTZ,
    target_batch_ref TEXT,
    error           TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE platform.accounting_entry (        -- one balanced journal entry per source document
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    batch_id        UUID REFERENCES platform.accounting_export_batch(id),
    journal_code    TEXT NOT NULL,             -- SALES, RECON, CASH, BHPH, PURCHASE
    accounting_date DATE NOT NULL,
    source_type     TEXT NOT NULL,             -- deal, vehicle_acquisition, recon_line, loan_payment, ...
    source_id       UUID NOT NULL,
    reverses_entry_id UUID REFERENCES platform.accounting_entry(id),
    description     TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE platform.accounting_line (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    entry_id        UUID NOT NULL REFERENCES platform.accounting_entry(id) ON DELETE CASCADE,
    posting_code    TEXT NOT NULL REFERENCES platform.posting_code(code),
    control_number  TEXT,                      -- stock #, customer #, loan account #, vendor #
    debit           NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (debit  >= 0),
    credit          NUMERIC(14,2) NOT NULL DEFAULT 0 CHECK (credit >= 0),
    memo            TEXT,
    CHECK (debit = 0 OR credit = 0)
);

CREATE OR REPLACE FUNCTION platform.assert_entry_balanced() RETURNS trigger AS $$
DECLARE diff NUMERIC; eid UUID := COALESCE(NEW.entry_id, OLD.entry_id);
BEGIN
    SELECT COALESCE(SUM(debit),0) - COALESCE(SUM(credit),0) INTO diff
      FROM platform.accounting_line WHERE entry_id = eid;
    IF diff <> 0 THEN
        RAISE EXCEPTION 'Accounting entry % out of balance by %', eid, diff;
    END IF;
    RETURN NULL;
END; $$ LANGUAGE plpgsql;

CREATE CONSTRAINT TRIGGER trg_entry_balanced
    AFTER INSERT OR UPDATE OR DELETE ON platform.accounting_line
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION platform.assert_entry_balanced();

CREATE INDEX ix_outbox_unpub ON platform.outbox_event(seq) WHERE published_at IS NULL;
CREATE INDEX ix_inbox_unproc ON platform.inbox_event(id) WHERE processed_at IS NULL;
CREATE INDEX ix_extref_local ON platform.external_ref(entity_type, entity_id);
CREATE INDEX ix_api_log      ON platform.api_access_log(dealership_id, occurred_at DESC);
CREATE INDEX ix_acct_unexported ON platform.accounting_entry(dealership_id) WHERE batch_id IS NULL;

-- #####################################################################
-- MASTER — customers, vehicles, vendors
-- #####################################################################
CREATE SCHEMA IF NOT EXISTS master;

CREATE TABLE master.customer (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    customer_number TEXT NOT NULL,             -- accounting control #
    customer_type   TEXT NOT NULL DEFAULT 'individual'
                    CHECK (customer_type IN ('individual','business')),
    first_name      TEXT, middle_name TEXT, last_name TEXT, suffix TEXT,
    business_name   TEXT,
    preferred_language TEXT DEFAULT 'en',
    source          TEXT,
    merged_into_id  UUID REFERENCES master.customer(id),
    do_not_contact  BOOLEAN NOT NULL DEFAULT false,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (dealership_id, customer_number),
    CHECK (customer_type = 'business' AND business_name IS NOT NULL
        OR customer_type = 'individual' AND last_name IS NOT NULL)
);

CREATE TABLE master.customer_address (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    customer_id     UUID NOT NULL REFERENCES master.customer(id) ON DELETE CASCADE,
    address_type    TEXT NOT NULL DEFAULT 'home'
                    CHECK (address_type IN ('home','mailing','business','garaging')),
    line1 TEXT NOT NULL, line2 TEXT, city TEXT NOT NULL,
    state CHAR(2), postal_code TEXT, county TEXT,
    country CHAR(2) NOT NULL DEFAULT 'US',
    is_primary      BOOLEAN NOT NULL DEFAULT false
);

CREATE TABLE master.customer_contact_point (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    customer_id     UUID NOT NULL REFERENCES master.customer(id) ON DELETE CASCADE,
    channel         TEXT NOT NULL CHECK (channel IN ('mobile','home','work','email')),
    value           TEXT NOT NULL,
    is_primary      BOOLEAN NOT NULL DEFAULT false,
    verified_at     TIMESTAMPTZ
);

CREATE TABLE master.customer_consent (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    customer_id     UUID NOT NULL REFERENCES master.customer(id) ON DELETE CASCADE,
    consent_type    TEXT NOT NULL CHECK (consent_type IN
                    ('sms_marketing','sms_transactional','email_marketing',
                     'phone_marketing','data_sharing_partners','privacy_notice')),
    granted         BOOLEAN NOT NULL,
    captured_by_system TEXT NOT NULL DEFAULT 'local',
    captured_via    TEXT,
    captured_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    evidence_uri    TEXT
);

CREATE TABLE master.customer_activity (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    customer_id     UUID NOT NULL REFERENCES master.customer(id),
    user_id         UUID REFERENCES platform.app_user(id),
    activity_type   TEXT NOT NULL CHECK (activity_type IN
                    ('call','sms','email','visit','task','note','appointment','campaign_touch')),
    direction       TEXT CHECK (direction IN ('inbound','outbound')),
    related_type    TEXT,
    related_id      UUID,
    subject         TEXT,
    body            TEXT,
    due_at          TIMESTAMPTZ,
    completed_at    TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE master.vehicle (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    vin             CHAR(17) NOT NULL UNIQUE CHECK (vin ~ '^[A-HJ-NPR-Z0-9]{17}$'),
    model_year      SMALLINT NOT NULL,
    make            TEXT NOT NULL,
    model           TEXT NOT NULL,
    trim            TEXT,
    body_style      TEXT,
    model_code      TEXT,
    exterior_color  TEXT, interior_color TEXT,
    engine          TEXT, transmission TEXT, drivetrain TEXT,
    fuel_type       TEXT CHECK (fuel_type IN ('gas','diesel','hybrid','phev','ev','other')),
    title_brand     TEXT NOT NULL DEFAULT 'clean' CHECK (title_brand IN
                    ('clean','salvage','rebuilt','flood','lemon_buyback','hail','junk','tmu')),  -- TMU = true mileage unknown
    decoded_payload JSONB,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE master.vehicle_ownership (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),
    customer_id     UUID NOT NULL REFERENCES master.customer(id),
    relationship    TEXT NOT NULL DEFAULT 'owner'
                    CHECK (relationship IN ('owner','co_owner','driver','lessee')),
    source          TEXT CHECK (source IN ('sold_here','trade_in','import')),
    start_date      DATE, end_date DATE
);

CREATE TABLE master.vendor (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES platform.organization(id),
    vendor_number   TEXT NOT NULL,
    name            TEXT NOT NULL,
    vendor_type     TEXT CHECK (vendor_type IN ('auction','wholesaler','transport','mechanic','body_shop',
                    'detail','parts','title_service','gps','insurance','repo_agent','marketing','other')),
    tax_id          TEXT, phone TEXT, email TEXT, address TEXT,
    payment_terms   TEXT,
    is_1099         BOOLEAN NOT NULL DEFAULT false,
    UNIQUE (organization_id, vendor_number)
);

CREATE INDEX ix_customer_name     ON master.customer(dealership_id, last_name, first_name);
CREATE INDEX ix_contact_value     ON master.customer_contact_point(lower(value));
CREATE INDEX ix_activity_customer ON master.customer_activity(customer_id, created_at DESC);
CREATE INDEX ix_ownership_vehicle ON master.vehicle_ownership(vehicle_id);
CREATE INDEX ix_ownership_cust    ON master.vehicle_ownership(customer_id);

-- #####################################################################
-- SALES — acquisition, title, recon, inventory, marketing, leads, deals
-- #####################################################################
CREATE SCHEMA IF NOT EXISTS sales;

CREATE TABLE sales.lender (                    -- outside finance sources and floorplan companies
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID REFERENCES platform.organization(id),
    name            TEXT NOT NULL,
    lender_type     TEXT NOT NULL CHECK (lender_type IN ('bank','credit_union','subprime','floorplan','other')),
    routeone_id     TEXT, dealertrack_id TEXT,
    dealer_fee      NUMERIC(12,2),             -- flat fee some subprime lenders charge per contract
    is_active       BOOLEAN NOT NULL DEFAULT true
);

-- ---------------------------------------------------------------------
-- Acquisition: where the car came from and what it cost to get it
-- ---------------------------------------------------------------------
CREATE TABLE sales.vehicle_acquisition (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),
    source          TEXT NOT NULL CHECK (source IN
                    ('auction','online_auction','trade_in','street_purchase','wholesaler',
                     'dealer_trade','consignment','repossession','other')),
    seller_vendor_id UUID REFERENCES master.vendor(id),     -- auction / wholesaler
    seller_customer_id UUID REFERENCES master.customer(id), -- private seller / trade-in customer
    auction_name    TEXT,
    auction_lot     TEXT,                      -- lot / run number
    purchase_date   DATE NOT NULL,
    purchase_price  NUMERIC(12,2) NOT NULL,    -- hammer price / ACV
    buyer_fee       NUMERIC(12,2) NOT NULL DEFAULT 0,
    other_fees      NUMERIC(12,2) NOT NULL DEFAULT 0,  -- gate, post-sale inspection, etc.
    odometer        INTEGER,
    arbitration_deadline DATE,                 -- last day to dispute with the auction
    paid_status     TEXT NOT NULL DEFAULT 'unpaid'
                    CHECK (paid_status IN ('unpaid','floored','paid')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Inventory
-- ---------------------------------------------------------------------
CREATE TABLE sales.inventory_unit (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),
    acquisition_id  UUID REFERENCES sales.vehicle_acquisition(id),
    stock_number    TEXT NOT NULL,             -- control # in the books
    sale_class      TEXT NOT NULL DEFAULT 'retail' CHECK (sale_class IN ('retail','wholesale')),
    status          TEXT NOT NULL DEFAULT 'in_transit'
                    CHECK (status IN ('in_transit','in_recon','available','hold',
                                      'pending_sale','sold','wholesaled','consigned_out','returned_to_auction')),
    lot_location    TEXT,
    keys_count      SMALLINT,
    odometer_in     INTEGER,
    received_date   DATE,
    base_cost       NUMERIC(12,2) NOT NULL DEFAULT 0,  -- purchase price + buyer fee (recon etc. in cost entries)
    pack            NUMERIC(12,2) NOT NULL DEFAULT 0,  -- internal pack added to cost
    list_price      NUMERIC(12,2),                     -- advertised price
    min_price       NUMERIC(12,2),                     -- floor the manager will accept
    -- FTC Used Car Rule: Buyers Guide must be on the window
    buyers_guide_type TEXT NOT NULL DEFAULT 'as_is'
                    CHECK (buyers_guide_type IN ('as_is','implied_only','dealer_warranty_full','dealer_warranty_limited')),
    dealer_warranty_terms TEXT,
    buyers_guide_printed_at TIMESTAMPTZ,
    floorplan_lender_id UUID REFERENCES sales.lender(id),
    floorplan_amount NUMERIC(12,2),
    floorplan_start_date DATE,
    floorplan_curtailment_due DATE,            -- next principal reduction owed to the floorplan company
    photos_count    SMALLINT NOT NULL DEFAULT 0,
    listed_online_at TIMESTAMPTZ,
    sold_date       DATE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (dealership_id, stock_number)
);
CREATE UNIQUE INDEX uq_inventory_active_vin ON sales.inventory_unit(vehicle_id)
    WHERE status NOT IN ('sold','wholesaled','returned_to_auction');

CREATE TABLE sales.inventory_price_history (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    inventory_unit_id UUID NOT NULL REFERENCES sales.inventory_unit(id) ON DELETE CASCADE,
    list_price      NUMERIC(12,2) NOT NULL,
    changed_by      UUID REFERENCES platform.app_user(id),
    changed_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Title tracking (inbound title from seller, outbound to buyer / DMV)
-- ---------------------------------------------------------------------
CREATE TABLE sales.title_record (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),
    inventory_unit_id UUID REFERENCES sales.inventory_unit(id),
    direction       TEXT NOT NULL CHECK (direction IN ('inbound','outbound')),
    title_state     CHAR(2),
    title_number    TEXT,
    title_brand     TEXT,                      -- as printed on this title
    lienholder      TEXT,                      -- prior lien (inbound) / our or lender's lien (outbound)
    status          TEXT NOT NULL DEFAULT 'pending' CHECK (status IN
                    ('pending','awaiting_from_seller','awaiting_lien_release','in_hand',
                     'sent_to_dmv','issued','delivered','problem')),
    problem_note    TEXT,
    received_at     DATE,
    sent_at         DATE,
    completed_at    DATE,
    tracking_number TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Reconditioning plan (our own shop via internal ROs, or outside vendors) → cost of the unit
-- ---------------------------------------------------------------------
CREATE TABLE sales.recon_order (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    inventory_unit_id UUID NOT NULL REFERENCES sales.inventory_unit(id),
    recon_number    TEXT NOT NULL,
    approved_budget NUMERIC(12,2),
    approved_by     UUID REFERENCES platform.app_user(id),
    status          TEXT NOT NULL DEFAULT 'open'
                    CHECK (status IN ('open','in_progress','completed','cancelled')),
    opened_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    completed_at    TIMESTAMPTZ,
    UNIQUE (dealership_id, recon_number)
);

CREATE TABLE sales.recon_line (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    recon_order_id  UUID NOT NULL REFERENCES sales.recon_order(id) ON DELETE CASCADE,
    category        TEXT NOT NULL CHECK (category IN
                    ('mechanical','tires','brakes','body','paint','glass','interior',
                     'detail','inspection','parts','other')),
    description     TEXT NOT NULL,
    performed_by    TEXT NOT NULL DEFAULT 'in_house' CHECK (performed_by IN ('in_house','vendor')),
    repair_order_id UUID,                      -- internal RO in our shop (FK added in the service section)
    vendor_id       UUID REFERENCES master.vendor(id),
    vendor_invoice_no TEXT,
    estimated_cost  NUMERIC(12,2),
    labor_cost      NUMERIC(12,2) NOT NULL DEFAULT 0,
    parts_cost      NUMERIC(12,2) NOT NULL DEFAULT 0,
    status          TEXT NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending','approved','in_progress','done','skipped')),
    completed_at    TIMESTAMPTZ,
    CHECK (performed_by = 'in_house' OR vendor_id IS NOT NULL)
);

CREATE TABLE sales.inventory_cost_entry (       -- everything added on top of base_cost
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    inventory_unit_id UUID NOT NULL REFERENCES sales.inventory_unit(id) ON DELETE CASCADE,
    cost_type       TEXT NOT NULL CHECK (cost_type IN
                    ('recon','transport','auction_fee','inspection','title_fee','floorplan_interest',
                     'gps_device','accessory','adjustment')),
    description     TEXT,
    amount          NUMERIC(12,2) NOT NULL,
    recon_line_id   UUID UNIQUE REFERENCES sales.recon_line(id),   -- one cost per finished recon line
    vendor_id       UUID REFERENCES master.vendor(id),
    posted_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Marketing & leads
-- ---------------------------------------------------------------------
CREATE TABLE sales.campaign (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    name            TEXT NOT NULL,
    objective       TEXT NOT NULL CHECK (objective IN
                    ('new_inventory','price_drop','repeat_buyer','bhph_payoff_upgrade','referral','event','other')),
    channel         TEXT NOT NULL CHECK (channel IN
                    ('email','sms','facebook_marketplace','social','paid_search','listing_site',
                     'craigslist','direct_mail','radio','other')),
    audience_rule   JSONB,
    vendor_id       UUID REFERENCES master.vendor(id),
    tracking_code   TEXT,
    budget          NUMERIC(12,2),
    actual_spend    NUMERIC(12,2),
    starts_on       DATE, ends_on DATE,
    status          TEXT NOT NULL DEFAULT 'draft'
                    CHECK (status IN ('draft','scheduled','running','completed','cancelled')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE sales.lead (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    customer_id     UUID REFERENCES master.customer(id),
    campaign_id     UUID REFERENCES sales.campaign(id),
    source          TEXT NOT NULL,             -- cars_com, cargurus, autotrader, facebook, website, phone, walk_in, referral
    source_ref      TEXT,                      -- external lead id (ADF/XML)
    inventory_unit_id UUID REFERENCES sales.inventory_unit(id),
    wants_financing BOOLEAN,
    down_payment_available NUMERIC(12,2),
    assigned_user_id UUID REFERENCES platform.app_user(id),
    status          TEXT NOT NULL DEFAULT 'new'
                    CHECK (status IN ('new','contacted','appointment','shown','sold','lost','duplicate')),
    lost_reason     TEXT,
    received_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    first_response_at TIMESTAMPTZ
);

CREATE TABLE sales.campaign_recipient (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    campaign_id     UUID NOT NULL REFERENCES sales.campaign(id) ON DELETE CASCADE,
    customer_id     UUID NOT NULL REFERENCES master.customer(id),
    sent_at         TIMESTAMPTZ,
    delivered_at    TIMESTAMPTZ,
    opened_at       TIMESTAMPTZ,
    clicked_at      TIMESTAMPTZ,
    unsubscribed_at TIMESTAMPTZ,
    resulting_lead_id UUID REFERENCES sales.lead(id),
    UNIQUE (campaign_id, customer_id)
);

-- ---------------------------------------------------------------------
-- Credit (SENSITIVE — GLBA). Used for outside finance and BHPH.
-- ---------------------------------------------------------------------
CREATE TABLE sales.credit_application (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    customer_id     UUID NOT NULL REFERENCES master.customer(id),
    ssn_encrypted   BYTEA,                     -- encrypt in the app; never plaintext
    ssn_last4       CHAR(4),
    dob_encrypted   BYTEA,
    drivers_license_encrypted BYTEA,
    employer        TEXT,
    employer_phone  TEXT,
    job_title       TEXT,
    employment_months INTEGER,
    pay_frequency   TEXT CHECK (pay_frequency IN ('weekly','biweekly','semimonthly','monthly')),
    monthly_income  NUMERIC(12,2),
    other_income    NUMERIC(12,2),
    housing_status  TEXT CHECK (housing_status IN ('own','rent','family','other')),
    monthly_housing NUMERIC(12,2),
    months_at_address INTEGER,
    bank_account_type TEXT CHECK (bank_account_type IN ('checking','savings','both','none')),
    credit_score    SMALLINT,
    credit_pulled_at TIMESTAMPTZ,
    adverse_action_sent_at TIMESTAMPTZ,        -- FCRA notice if declined / countered
    signed_at       TIMESTAMPTZ,
    retention_until DATE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE sales.credit_reference (           -- personal references (standard for BHPH)
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    credit_application_id UUID NOT NULL REFERENCES sales.credit_application(id) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    relationship    TEXT,
    phone           TEXT,
    address         TEXT,
    verified_at     TIMESTAMPTZ
);

-- ---------------------------------------------------------------------
-- Deals
-- ---------------------------------------------------------------------
CREATE TABLE sales.deal (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    deal_number     TEXT NOT NULL,
    deal_type       TEXT NOT NULL CHECK (deal_type IN ('cash','outside_finance','bhph','wholesale')),
    status          TEXT NOT NULL DEFAULT 'quote'
                    CHECK (status IN ('quote','pending','contracted','funded','finalized','unwound','cancelled')),
    inventory_unit_id UUID NOT NULL REFERENCES sales.inventory_unit(id),
    buyer_id        UUID NOT NULL REFERENCES master.customer(id),
    co_buyer_id     UUID REFERENCES master.customer(id),
    lead_id         UUID REFERENCES sales.lead(id),
    credit_application_id UUID REFERENCES sales.credit_application(id),
    salesperson_id  UUID REFERENCES platform.app_user(id),
    manager_id      UUID REFERENCES platform.app_user(id),
    -- price
    selling_price   NUMERIC(12,2) NOT NULL,
    discount        NUMERIC(12,2) NOT NULL DEFAULT 0,
    total_down      NUMERIC(12,2) NOT NULL DEFAULT 0,   -- cash today + deferred (see deferred_down_payment)
    taxable_amount  NUMERIC(12,2),
    sales_tax_rate  NUMERIC(7,4),
    sales_tax       NUMERIC(12,2) NOT NULL DEFAULT 0,
    tax_jurisdiction TEXT,
    amount_financed NUMERIC(12,2),             -- outside finance or BHPH principal
    -- disclosures
    odometer_out    INTEGER,
    odometer_status TEXT CHECK (odometer_status IN ('actual','exceeds_mechanical_limits','not_actual')),
    buyers_guide_type TEXT,                    -- snapshot of the guide on the window at sale
    -- gross snapshot at finalization (books are the source of truth)
    vehicle_cost_snapshot NUMERIC(12,2),
    front_gross     NUMERIC(12,2),
    back_gross      NUMERIC(12,2),
    contract_date   DATE,
    delivered_at    TIMESTAMPTZ,
    funded_at       TIMESTAMPTZ,
    finalized_at    TIMESTAMPTZ,
    unwind_reason   TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (dealership_id, deal_number)
);

CREATE TABLE sales.deal_trade_in (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    deal_id         UUID NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),
    odometer        INTEGER,
    allowance       NUMERIC(12,2) NOT NULL,    -- credited to the customer
    acv             NUMERIC(12,2) NOT NULL,    -- real value → becomes the trade's base_cost
    payoff_amount   NUMERIC(12,2) NOT NULL DEFAULT 0,
    payoff_lender   TEXT,
    payoff_good_through DATE,
    payoff_paid_at  DATE,
    resulting_inventory_unit_id UUID REFERENCES sales.inventory_unit(id)
);

CREATE TABLE sales.deal_fee (                   -- doc, title, registration, temp tag, etc.
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    deal_id         UUID NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
    fee_code        TEXT NOT NULL,
    description     TEXT,
    amount          NUMERIC(12,2) NOT NULL,
    taxable         BOOLEAN NOT NULL DEFAULT false,
    is_government   BOOLEAN NOT NULL DEFAULT false   -- passed through to the state
);

CREATE TABLE sales.fi_product (                 -- service contracts, GAP, etc.
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    product_type    TEXT NOT NULL CHECK (product_type IN
                    ('service_contract','gap','tire_wheel','appearance','key_replacement','roadside','other')),
    name            TEXT NOT NULL,
    provider_vendor_id UUID REFERENCES master.vendor(id),
    default_price   NUMERIC(12,2),
    default_cost    NUMERIC(12,2),
    is_active       BOOLEAN NOT NULL DEFAULT true
);

CREATE TABLE sales.deal_product (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    deal_id         UUID NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
    fi_product_id   UUID NOT NULL REFERENCES sales.fi_product(id),
    price           NUMERIC(12,2) NOT NULL,
    cost            NUMERIC(12,2) NOT NULL,
    term_months     INTEGER,
    term_miles      INTEGER,
    contract_number TEXT,
    cancelled_at    DATE,
    refund_amount   NUMERIC(12,2)
);

CREATE TABLE sales.deal_outside_financing (     -- deal_type = outside_finance
    deal_id         UUID PRIMARY KEY REFERENCES sales.deal(id) ON DELETE CASCADE,
    lender_id       UUID NOT NULL REFERENCES sales.lender(id),
    amount_financed NUMERIC(12,2) NOT NULL,
    apr             NUMERIC(7,4),
    buy_rate        NUMERIC(7,4),
    term_months     INTEGER NOT NULL CHECK (term_months > 0),
    payment         NUMERIC(12,2) NOT NULL,
    first_payment_date DATE,
    lender_discount NUMERIC(12,2),             -- subprime "acquisition fee"/discount the lender keeps
    dealer_reserve  NUMERIC(12,2),
    approval_number TEXT,
    stipulations    TEXT[],                    -- proof of income, residence, references...
    contract_status TEXT CHECK (contract_status IN ('submitted','approved','conditioned','declined','funded'))
);

CREATE TABLE sales.deal_payment (               -- money received on the deal itself
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    deal_id         UUID NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
    payment_type    TEXT NOT NULL CHECK (payment_type IN ('deposit','down_payment','deferred_down','lender_funding','refund')),
    method          TEXT CHECK (method IN ('cash','check','card','ach','money_order','wire')),
    amount          NUMERIC(12,2) NOT NULL,
    reference       TEXT,
    received_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    received_by     UUID REFERENCES platform.app_user(id)
);

-- "Pick-up payments": part of the down payment due on later dates (common in BHPH)
CREATE TABLE sales.deferred_down_payment (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    deal_id         UUID NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
    due_date        DATE NOT NULL,
    amount          NUMERIC(12,2) NOT NULL,
    paid_payment_id UUID REFERENCES sales.deal_payment(id),
    status          TEXT NOT NULL DEFAULT 'due' CHECK (status IN ('due','paid','late','waived'))
);

CREATE TABLE sales.temp_tag (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    deal_id         UUID REFERENCES sales.deal(id),
    tag_number      TEXT NOT NULL,
    issued_on       DATE NOT NULL,
    expires_on      DATE NOT NULL,
    state_reference TEXT,                      -- id returned by the state e-tag system
    voided_at       TIMESTAMPTZ,
    UNIQUE (dealership_id, tag_number)
);

CREATE TABLE sales.deal_commission (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    deal_id         UUID NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
    user_id         UUID NOT NULL REFERENCES platform.app_user(id),
    basis           TEXT NOT NULL CHECK (basis IN ('front','back','flat','spiff')),
    amount          NUMERIC(12,2) NOT NULL,
    paid_period     DATE
);

CREATE TABLE sales.deal_document (              -- generated / signed paperwork
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    deal_id         UUID NOT NULL REFERENCES sales.deal(id) ON DELETE CASCADE,
    doc_type        TEXT NOT NULL,             -- bill_of_sale, retail_installment_contract, buyers_guide,
                                               -- odometer_statement, privacy_notice, power_of_attorney, ...
    form_version    TEXT,                      -- state form revision
    file_uri        TEXT,
    signed_at       TIMESTAMPTZ,
    signature_method TEXT CHECK (signature_method IN ('wet','esign'))
);

-- #####################################################################
-- BHPH — buy-here-pay-here loan servicing
--   loan_account        the contract (one per BHPH deal)
--   payment_schedule    installments as disclosed on the contract
--   loan_payment        money received (receipt detail)
--   loan_ledger         the balance history — source of truth for what is owed
--   collections, promises, insurance, GPS, repossession
--
--  Rules that vary by state (max APR, late-fee caps, notice periods,
--  right to cure, deficiency rules) are NOT hard-coded: they live in
--  bhph.state_rule and are checked by the app.
-- #####################################################################
CREATE SCHEMA IF NOT EXISTS bhph;

CREATE TABLE bhph.state_rule (
    state           CHAR(2) PRIMARY KEY,
    max_apr         NUMERIC(7,4),
    late_fee_max_amount NUMERIC(12,2),
    late_fee_max_pct NUMERIC(7,4),
    late_fee_grace_days SMALLINT,
    right_to_cure_days SMALLINT,               -- notice before repossession, where required
    post_repo_notice_days SMALLINT,            -- notice before selling repossessed vehicle
    allows_precomputed_interest BOOLEAN,
    allows_starter_interrupt BOOLEAN,
    notes           TEXT,
    reviewed_at     DATE                       -- when someone last checked this against the statute
);

CREATE TABLE bhph.loan_account (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    account_number  TEXT NOT NULL,             -- control # in the books
    deal_id         UUID NOT NULL UNIQUE REFERENCES sales.deal(id),
    borrower_id     UUID NOT NULL REFERENCES master.customer(id),
    co_borrower_id  UUID REFERENCES master.customer(id),
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),     -- collateral
    -- contract terms (Truth in Lending disclosures)
    contract_date   DATE NOT NULL,
    principal       NUMERIC(12,2) NOT NULL CHECK (principal > 0),    -- amount financed
    apr             NUMERIC(7,4) NOT NULL,
    finance_charge  NUMERIC(12,2) NOT NULL,                          -- total interest over the term
    total_of_payments NUMERIC(12,2) NOT NULL,
    interest_method TEXT NOT NULL DEFAULT 'simple_daily'
                    CHECK (interest_method IN ('simple_daily','precomputed')),
    payment_frequency TEXT NOT NULL CHECK (payment_frequency IN ('weekly','biweekly','semimonthly','monthly')),
    payment_amount  NUMERIC(12,2) NOT NULL,
    number_of_payments INTEGER NOT NULL CHECK (number_of_payments > 0),
    first_due_date  DATE NOT NULL,
    maturity_date   DATE NOT NULL,
    late_fee_amount NUMERIC(12,2),
    late_fee_grace_days SMALLINT,
    -- live state (maintained from the ledger)
    status          TEXT NOT NULL DEFAULT 'active' CHECK (status IN
                    ('active','paid_off','charged_off','repossessed','bankruptcy','settled','closed')),
    principal_balance NUMERIC(12,2) NOT NULL,
    interest_due    NUMERIC(12,2) NOT NULL DEFAULT 0,
    fees_due        NUMERIC(12,2) NOT NULL DEFAULT 0,
    next_due_date   DATE,
    days_past_due   INTEGER NOT NULL DEFAULT 0,
    last_payment_at TIMESTAMPTZ,
    interest_accrued_through DATE,
    autopay_enabled BOOLEAN NOT NULL DEFAULT false,
    credit_reporting BOOLEAN NOT NULL DEFAULT false,   -- reports to bureaus (Metro 2)
    collector_id    UUID REFERENCES platform.app_user(id),
    closed_at       DATE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (dealership_id, account_number),
    CHECK (maturity_date >= first_due_date)
);

CREATE TABLE bhph.payment_schedule (
    loan_account_id UUID NOT NULL REFERENCES bhph.loan_account(id) ON DELETE CASCADE,
    installment_no  INTEGER NOT NULL,
    due_date        DATE NOT NULL,
    amount_due      NUMERIC(12,2) NOT NULL,
    principal_part  NUMERIC(12,2),             -- for precomputed / amortization display
    interest_part   NUMERIC(12,2),
    amount_paid     NUMERIC(12,2) NOT NULL DEFAULT 0,
    status          TEXT NOT NULL DEFAULT 'scheduled'
                    CHECK (status IN ('scheduled','partial','paid','late','deferred','waived')),
    paid_at         DATE,
    PRIMARY KEY (loan_account_id, installment_no)
);

CREATE TABLE bhph.loan_payment (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    loan_account_id UUID NOT NULL REFERENCES bhph.loan_account(id),
    receipt_number  TEXT NOT NULL,
    received_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    effective_date  DATE NOT NULL DEFAULT CURRENT_DATE,  -- date interest is calculated to
    amount          NUMERIC(12,2) NOT NULL CHECK (amount > 0),
    method          TEXT NOT NULL CHECK (method IN
                    ('cash','check','money_order','debit_card','credit_card','ach','cash_app_or_p2p','payment_kiosk')),
    channel         TEXT CHECK (channel IN ('in_store','phone','online_portal','autopay','text_to_pay','kiosk','mail')),
    processor_ref   TEXT,                      -- card/ACH processor transaction id
    convenience_fee NUMERIC(12,2) NOT NULL DEFAULT 0,
    received_by     UUID REFERENCES platform.app_user(id),
    reversed_at     TIMESTAMPTZ,               -- NSF / chargeback
    reversal_reason TEXT,
    UNIQUE (loan_account_id, receipt_number)
);

-- Every change to what the customer owes is one ledger row. Balances on
-- loan_account are a cache of the latest row.
CREATE TABLE bhph.loan_ledger (
    id              BIGSERIAL PRIMARY KEY,
    loan_account_id UUID NOT NULL REFERENCES bhph.loan_account(id),
    txn_type        TEXT NOT NULL CHECK (txn_type IN
                    ('origination','interest_accrual','payment','late_fee','nsf_fee','repo_fee',
                     'payment_reversal','deferment','adjustment','waiver','repo_sale_proceeds',
                     'charge_off','recovery','payoff')),
    effective_date  DATE NOT NULL,
    loan_payment_id UUID REFERENCES bhph.loan_payment(id),
    principal_delta NUMERIC(12,2) NOT NULL DEFAULT 0,   -- + increases what is owed
    interest_delta  NUMERIC(12,2) NOT NULL DEFAULT 0,
    fees_delta      NUMERIC(12,2) NOT NULL DEFAULT 0,
    principal_balance_after NUMERIC(12,2) NOT NULL,
    interest_due_after NUMERIC(12,2) NOT NULL,
    fees_due_after  NUMERIC(12,2) NOT NULL,
    memo            TEXT,
    created_by      UUID REFERENCES platform.app_user(id),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (principal_balance_after >= 0 AND interest_due_after >= 0 AND fees_due_after >= 0)
);

-- ledger rows are append-only
CREATE OR REPLACE FUNCTION bhph.forbid_ledger_change() RETURNS trigger AS $$
BEGIN RAISE EXCEPTION 'loan_ledger is append-only; post an adjustment instead'; END; $$ LANGUAGE plpgsql;
CREATE TRIGGER trg_ledger_append_only BEFORE UPDATE OR DELETE ON bhph.loan_ledger
    FOR EACH ROW EXECUTE FUNCTION bhph.forbid_ledger_change();

-- keep the cached balances on loan_account in step with the newest ledger row
CREATE OR REPLACE FUNCTION bhph.sync_balances() RETURNS trigger AS $$
BEGIN
    UPDATE bhph.loan_account
       SET principal_balance = NEW.principal_balance_after,
           interest_due      = NEW.interest_due_after,
           fees_due          = NEW.fees_due_after,
           last_payment_at   = CASE WHEN NEW.txn_type = 'payment' THEN now() ELSE last_payment_at END,
           updated_at        = now()
     WHERE id = NEW.loan_account_id;
    RETURN NEW;
END; $$ LANGUAGE plpgsql;
CREATE TRIGGER trg_ledger_sync AFTER INSERT ON bhph.loan_ledger
    FOR EACH ROW EXECUTE FUNCTION bhph.sync_balances();

-- ---------------------------------------------------------------------
-- Collections
-- ---------------------------------------------------------------------
CREATE TABLE bhph.collection_activity (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    loan_account_id UUID NOT NULL REFERENCES bhph.loan_account(id),
    collector_id    UUID REFERENCES platform.app_user(id),
    activity_type   TEXT NOT NULL CHECK (activity_type IN
                    ('call_out','call_in','sms','email','letter','visit','reference_call','note')),
    contacted       TEXT CHECK (contacted IN ('borrower','co_borrower','reference','employer','none')),
    outcome         TEXT CHECK (outcome IN ('promise','paid','refused','no_answer','left_message',
                                           'wrong_number','dispute','bankruptcy_claimed','other')),
    note            TEXT,
    occurred_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE bhph.promise_to_pay (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    loan_account_id UUID NOT NULL REFERENCES bhph.loan_account(id),
    collection_activity_id UUID REFERENCES bhph.collection_activity(id),
    promised_amount NUMERIC(12,2) NOT NULL,
    promised_date   DATE NOT NULL,
    status          TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','kept','partially_kept','broken')),
    loan_payment_id UUID REFERENCES bhph.loan_payment(id)
);

CREATE TABLE bhph.payment_deferral (            -- extensions / skipped payments
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    loan_account_id UUID NOT NULL REFERENCES bhph.loan_account(id),
    installments_deferred SMALLINT NOT NULL,
    fee             NUMERIC(12,2) NOT NULL DEFAULT 0,
    new_maturity_date DATE,
    approved_by     UUID NOT NULL REFERENCES platform.app_user(id),
    signed_agreement_uri TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Collateral protection
-- ---------------------------------------------------------------------
CREATE TABLE bhph.insurance_policy (            -- full-coverage requirement on the collateral
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    loan_account_id UUID NOT NULL REFERENCES bhph.loan_account(id),
    carrier         TEXT NOT NULL,
    policy_number   TEXT NOT NULL,
    agent_phone     TEXT,
    effective_date  DATE,
    expiration_date DATE,
    comprehensive_deductible NUMERIC(12,2),
    collision_deductible NUMERIC(12,2),
    dealer_listed_as_lienholder BOOLEAN NOT NULL DEFAULT false,
    verified_at     TIMESTAMPTZ,
    status          TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','lapsed','cancelled','unverified'))
);

CREATE TABLE bhph.gps_device (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),
    loan_account_id UUID REFERENCES bhph.loan_account(id),
    vendor_id       UUID REFERENCES master.vendor(id),
    serial_number   TEXT NOT NULL,
    has_starter_interrupt BOOLEAN NOT NULL DEFAULT false,
    disclosure_signed_at TIMESTAMPTZ,          -- written consent / disclosure to the borrower
    installed_at    DATE,
    removed_at      DATE,
    status          TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive','removed','lost')),
    UNIQUE (vendor_id, serial_number)
);

CREATE TABLE bhph.gps_command (                 -- audit of every locate / disable / payment-reminder tone
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    gps_device_id   UUID NOT NULL REFERENCES bhph.gps_device(id),
    command         TEXT NOT NULL CHECK (command IN ('locate','reminder_tone','starter_disable','starter_enable')),
    reason          TEXT,
    issued_by       UUID NOT NULL REFERENCES platform.app_user(id),
    issued_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    result          TEXT
);

-- ---------------------------------------------------------------------
-- Repossession → resale → deficiency
-- ---------------------------------------------------------------------
CREATE TABLE bhph.repossession (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    loan_account_id UUID NOT NULL REFERENCES bhph.loan_account(id),
    right_to_cure_sent_at DATE,
    assigned_to_vendor_id UUID REFERENCES master.vendor(id),   -- repo agent
    ordered_at      DATE NOT NULL,
    recovered_at    DATE,
    recovery_location TEXT,
    voluntary_surrender BOOLEAN NOT NULL DEFAULT false,
    personal_property_inventory TEXT,
    personal_property_returned_at DATE,
    redemption_notice_sent_at DATE,            -- post-repo notice of intended sale
    redeemed_at     DATE,                      -- customer paid to get it back
    reinstated_at   DATE,
    resale_inventory_unit_id UUID REFERENCES sales.inventory_unit(id),  -- car back in stock
    sale_date       DATE,
    sale_proceeds   NUMERIC(12,2),
    repo_expenses   NUMERIC(12,2),
    deficiency_balance NUMERIC(12,2),
    deficiency_notice_sent_at DATE,
    status          TEXT NOT NULL DEFAULT 'ordered' CHECK (status IN
                    ('ordered','recovered','redeemed','reinstated','sold','closed','cancelled'))
);

-- #####################################################################
-- SERVICE — the dealership's own repair shop
--   Customer-pay repairs, in-house recon for the lot, repairs under the
--   dealer's own warranty, third-party service-contract claims, and
--   repairs added to a BHPH loan — all on one repair order (RO).
-- #####################################################################
CREATE SCHEMA IF NOT EXISTS service;

CREATE TABLE service.labor_rate (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    rate_type       TEXT NOT NULL CHECK (rate_type IN ('customer','internal','dealer_warranty','service_contract','fleet')),
    hourly_rate     NUMERIC(10,2) NOT NULL,
    effective_from  DATE NOT NULL DEFAULT CURRENT_DATE,
    UNIQUE (dealership_id, rate_type, effective_from)
);

CREATE TABLE service.technician (
    user_id         UUID PRIMARY KEY REFERENCES platform.app_user(id),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    pay_plan        TEXT NOT NULL CHECK (pay_plan IN ('flat_rate','hourly','salary')),
    pay_rate        NUMERIC(10,2),             -- per flagged hour (flat rate) or per clock hour
    skill_level     TEXT CHECK (skill_level IN ('lube','c','b','a','master')),
    certifications  TEXT[],                    -- ASE A1–A8, state inspector, A/C 609 ...
    is_active       BOOLEAN NOT NULL DEFAULT true
);

CREATE TABLE service.labor_operation (         -- canned jobs / menu
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    op_code         TEXT NOT NULL,
    description     TEXT NOT NULL,
    category        TEXT CHECK (category IN ('maintenance','brakes','tires','suspension','engine','transmission',
                                             'electrical','hvac','diagnostic','inspection','recon','other')),
    default_hours   NUMERIC(6,2),
    menu_price      NUMERIC(12,2),             -- fixed price jobs (oil change, state inspection)
    interval_miles  INTEGER,                   -- drives maintenance reminders
    interval_months SMALLINT,
    is_active       BOOLEAN NOT NULL DEFAULT true,
    UNIQUE (dealership_id, op_code)
);

CREATE TABLE service.service_appointment (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    customer_id     UUID NOT NULL REFERENCES master.customer(id),
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),
    advisor_id      UUID REFERENCES platform.app_user(id),
    scheduled_at    TIMESTAMPTZ NOT NULL,
    estimated_hours NUMERIC(6,2),
    transport       TEXT CHECK (transport IN ('waiter','drop_off','loaner','ride')),
    concern         TEXT,
    requested_ops   UUID[],                    -- labor_operation ids
    source          TEXT CHECK (source IN ('phone','online','walk_in','reminder','text','sales_handoff')),
    status          TEXT NOT NULL DEFAULT 'scheduled'
                    CHECK (status IN ('scheduled','confirmed','arrived','no_show','cancelled','converted')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE service.repair_order (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    ro_number       TEXT NOT NULL,
    ro_type         TEXT NOT NULL DEFAULT 'customer' CHECK (ro_type IN ('customer','internal')),
    appointment_id  UUID REFERENCES service.service_appointment(id),
    customer_id     UUID REFERENCES master.customer(id),          -- NULL on internal ROs
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),
    inventory_unit_id UUID REFERENCES sales.inventory_unit(id),   -- internal recon on a lot car
    recon_order_id  UUID REFERENCES sales.recon_order(id),
    advisor_id      UUID REFERENCES platform.app_user(id),
    status          TEXT NOT NULL DEFAULT 'estimate'
                    CHECK (status IN ('estimate','open','in_progress','waiting_parts','waiting_approval',
                                      'completed','invoiced','closed','voided')),
    mileage_in      INTEGER, mileage_out INTEGER,
    promised_at     TIMESTAMPTZ,
    authorized_amount NUMERIC(12,2),           -- what the customer approved (many states require written estimates)
    authorization_method TEXT CHECK (authorization_method IN ('signature','text','email','phone_recorded','in_person')),
    authorized_at   TIMESTAMPTZ,
    is_comeback     BOOLEAN NOT NULL DEFAULT false,               -- returned for the same problem
    comeback_of_ro_id UUID REFERENCES service.repair_order(id),
    opened_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    completed_at    TIMESTAMPTZ,
    invoiced_at     TIMESTAMPTZ,
    closed_at       TIMESTAMPTZ,
    -- totals snapshot at invoice (lines are the source of truth)
    labor_total     NUMERIC(12,2),
    parts_total     NUMERIC(12,2),
    sublet_total    NUMERIC(12,2),
    fees_total      NUMERIC(12,2),
    tax_total       NUMERIC(12,2),
    grand_total     NUMERIC(12,2),
    UNIQUE (dealership_id, ro_number),
    CHECK (ro_type = 'internal' OR customer_id IS NOT NULL),
    CHECK (ro_type = 'customer' OR inventory_unit_id IS NOT NULL)
);

-- Third-party service contracts (sold in F&I here or elsewhere): the shop files a claim
CREATE TABLE service.service_contract_claim (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    repair_order_id UUID NOT NULL REFERENCES service.repair_order(id),
    provider_vendor_id UUID NOT NULL REFERENCES master.vendor(id),
    contract_number TEXT NOT NULL,
    deal_product_id UUID REFERENCES sales.deal_product(id),       -- set when the contract was sold here
    authorization_number TEXT,
    authorized_amount NUMERIC(12,2),
    deductible      NUMERIC(12,2) NOT NULL DEFAULT 0,             -- collected from the customer
    inspector_required BOOLEAN NOT NULL DEFAULT false,
    status          TEXT NOT NULL DEFAULT 'draft'
                    CHECK (status IN ('draft','called_in','authorized','partially_authorized','denied',
                                      'submitted','paid','short_paid')),
    denial_reason   TEXT,
    submitted_at    DATE,
    paid_amount     NUMERIC(12,2),
    paid_at         DATE
);

CREATE TABLE service.ro_job (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    repair_order_id UUID NOT NULL REFERENCES service.repair_order(id) ON DELETE CASCADE,
    line_code       TEXT NOT NULL,             -- A, B, C ...
    labor_operation_id UUID REFERENCES service.labor_operation(id),
    pay_type        TEXT NOT NULL CHECK (pay_type IN
                    ('customer','internal','dealer_warranty','service_contract','add_to_loan','goodwill')),
    -- who ends up paying for non-customer jobs
    service_contract_claim_id UUID REFERENCES service.service_contract_claim(id),
    loan_account_id UUID REFERENCES bhph.loan_account(id),        -- add_to_loan
    sold_deal_id    UUID REFERENCES sales.deal(id),               -- dealer_warranty: the sale that carries the warranty
    complaint       TEXT,                      -- the 3 Cs
    cause           TEXT,
    correction      TEXT,
    status          TEXT NOT NULL DEFAULT 'recommended'
                    CHECK (status IN ('recommended','approved','declined','in_progress','completed')),
    declined_reason TEXT,
    sold_hours      NUMERIC(6,2),              -- hours billed
    labor_rate      NUMERIC(10,2),
    labor_sale      NUMERIC(12,2),
    labor_cost      NUMERIC(12,2),             -- tech pay for this job
    UNIQUE (repair_order_id, line_code),
    CHECK (pay_type <> 'service_contract' OR service_contract_claim_id IS NOT NULL),
    CHECK (pay_type <> 'add_to_loan'      OR loan_account_id IS NOT NULL)
);

CREATE TABLE service.ro_job_technician (       -- flagged hours vs. clock time per tech
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    ro_job_id       UUID NOT NULL REFERENCES service.ro_job(id) ON DELETE CASCADE,
    technician_id   UUID NOT NULL REFERENCES service.technician(user_id),
    flagged_hours   NUMERIC(6,2) NOT NULL DEFAULT 0,
    clock_in_at     TIMESTAMPTZ,
    clock_out_at    TIMESTAMPTZ
);

CREATE TABLE service.inspection_item (         -- digital vehicle inspection (photos/video to customer)
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    repair_order_id UUID NOT NULL REFERENCES service.repair_order(id) ON DELETE CASCADE,
    item            TEXT NOT NULL,             -- front brake pads, tire tread LF ...
    result          TEXT NOT NULL CHECK (result IN ('green','yellow','red','not_checked')),
    measurement     TEXT,                      -- 3mm, 4/32"
    note            TEXT,
    media_uris      TEXT[],
    recommended_job_id UUID REFERENCES service.ro_job(id),
    inspected_by    UUID REFERENCES platform.app_user(id),
    inspected_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Parts (small shop: mostly bought per job from local suppliers,
-- with a modest shelf stock of filters, oil, wipers, bulbs, brake pads)
-- ---------------------------------------------------------------------
CREATE TABLE service.part (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    part_number     TEXT NOT NULL,
    brand           TEXT,
    description     TEXT NOT NULL,
    category        TEXT,
    default_cost    NUMERIC(12,2),
    default_price   NUMERIC(12,2),
    preferred_vendor_id UUID REFERENCES master.vendor(id),
    is_stocked      BOOLEAN NOT NULL DEFAULT false,
    on_hand         NUMERIC(10,2) NOT NULL DEFAULT 0,
    min_qty         NUMERIC(10,2),
    bin_location    TEXT,
    avg_cost        NUMERIC(12,4),
    UNIQUE (dealership_id, brand, part_number)
);

CREATE TABLE service.parts_purchase (          -- supplier invoice (NAPA, O'Reilly, dealer parts counter...)
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    vendor_id       UUID NOT NULL REFERENCES master.vendor(id),
    invoice_number  TEXT NOT NULL,
    invoice_date    DATE NOT NULL,
    total           NUMERIC(12,2) NOT NULL,
    paid_status     TEXT NOT NULL DEFAULT 'on_account' CHECK (paid_status IN ('on_account','paid','credit')),
    UNIQUE (vendor_id, invoice_number)
);

CREATE TABLE service.part_line (               -- parts used on a job
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    ro_job_id       UUID NOT NULL REFERENCES service.ro_job(id) ON DELETE CASCADE,
    part_id         UUID REFERENCES service.part(id),
    part_number     TEXT,                      -- free-typed when not in the catalog
    description     TEXT NOT NULL,
    quantity        NUMERIC(10,2) NOT NULL CHECK (quantity > 0),
    unit_cost       NUMERIC(12,4) NOT NULL,
    unit_price      NUMERIC(12,2) NOT NULL,
    source          TEXT NOT NULL DEFAULT 'stock' CHECK (source IN ('stock','purchased','customer_supplied')),
    parts_purchase_id UUID REFERENCES service.parts_purchase(id),
    core_charge     NUMERIC(12,2) NOT NULL DEFAULT 0,
    core_returned   BOOLEAN NOT NULL DEFAULT false,
    warranty_months SMALLINT,                  -- part supplier warranty, for comebacks
    status          TEXT NOT NULL DEFAULT 'needed'
                    CHECK (status IN ('needed','ordered','received','installed','returned'))
);

CREATE TABLE service.part_transaction (        -- stock movements for is_stocked parts
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    part_id         UUID NOT NULL REFERENCES service.part(id),
    txn_type        TEXT NOT NULL CHECK (txn_type IN ('receipt','used_on_ro','return_vendor','adjustment','count')),
    quantity        NUMERIC(10,2) NOT NULL,    -- signed
    unit_cost       NUMERIC(12,4) NOT NULL,
    part_line_id    UUID REFERENCES service.part_line(id),
    parts_purchase_id UUID REFERENCES service.parts_purchase(id),
    user_id         UUID REFERENCES platform.app_user(id),
    occurred_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE service.sublet_line (             -- work sent out: machine shop, glass, alignment, upholstery
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    ro_job_id       UUID NOT NULL REFERENCES service.ro_job(id) ON DELETE CASCADE,
    vendor_id       UUID NOT NULL REFERENCES master.vendor(id),
    description     TEXT NOT NULL,
    vendor_invoice_no TEXT,
    cost            NUMERIC(12,2) NOT NULL,
    price           NUMERIC(12,2) NOT NULL
);

CREATE TABLE service.ro_fee (                  -- shop supplies, hazmat/disposal, diagnostic, state inspection fee
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    repair_order_id UUID NOT NULL REFERENCES service.repair_order(id) ON DELETE CASCADE,
    fee_code        TEXT NOT NULL,
    description     TEXT,
    amount          NUMERIC(12,2) NOT NULL,
    taxable         BOOLEAN NOT NULL DEFAULT true
);

CREATE TABLE service.ro_payment (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    repair_order_id UUID NOT NULL REFERENCES service.repair_order(id),
    payer           TEXT NOT NULL DEFAULT 'customer' CHECK (payer IN ('customer','service_contract','other')),
    method          TEXT NOT NULL CHECK (method IN ('cash','check','debit_card','credit_card','ach','charge_account','financing')),
    amount          NUMERIC(12,2) NOT NULL,
    processor_ref   TEXT,
    received_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    received_by     UUID REFERENCES platform.app_user(id)
);

-- ---------------------------------------------------------------------
-- Bringing customers back
-- ---------------------------------------------------------------------
CREATE TABLE service.service_reminder (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    dealership_id   UUID NOT NULL REFERENCES platform.dealership(id),
    customer_id     UUID NOT NULL REFERENCES master.customer(id),
    vehicle_id      UUID NOT NULL REFERENCES master.vehicle(id),
    reminder_type   TEXT NOT NULL CHECK (reminder_type IN
                    ('maintenance_due','declined_work','state_inspection','first_service_after_sale',
                     'dealer_warranty_expiring','tire_season','lost_customer')),
    labor_operation_id UUID REFERENCES service.labor_operation(id),
    source_job_id   UUID REFERENCES service.ro_job(id),          -- declined work
    due_date        DATE,
    due_mileage     INTEGER,
    channel         TEXT CHECK (channel IN ('sms','email','phone','mail')),
    status          TEXT NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending','sent','booked','completed','dismissed')),
    sent_at         TIMESTAMPTZ,
    resulting_appointment_id UUID REFERENCES service.service_appointment(id)
);

-- in-house recon lines point at the internal RO that did the work
ALTER TABLE sales.recon_line ADD CONSTRAINT fk_recon_line_ro
    FOREIGN KEY (repair_order_id) REFERENCES service.repair_order(id);

-- #####################################################################
-- INDEXES
-- #####################################################################
CREATE INDEX ix_acq_date          ON sales.vehicle_acquisition(dealership_id, purchase_date DESC);
CREATE INDEX ix_inventory_status  ON sales.inventory_unit(dealership_id, status);
CREATE INDEX ix_floorplan_due     ON sales.inventory_unit(floorplan_curtailment_due) WHERE floorplan_lender_id IS NOT NULL;
CREATE INDEX ix_title_open        ON sales.title_record(dealership_id, status) WHERE status NOT IN ('issued','delivered');
CREATE INDEX ix_recon_unit        ON sales.recon_order(inventory_unit_id);
CREATE INDEX ix_lead_status       ON sales.lead(dealership_id, status, received_at DESC);
CREATE INDEX ix_lead_campaign     ON sales.lead(campaign_id);
CREATE INDEX ix_deal_status       ON sales.deal(dealership_id, status, contract_date);
CREATE INDEX ix_deal_buyer        ON sales.deal(buyer_id);
CREATE INDEX ix_deferred_due      ON sales.deferred_down_payment(due_date) WHERE status = 'due';
CREATE INDEX ix_temptag_expiry    ON sales.temp_tag(expires_on) WHERE voided_at IS NULL;

CREATE INDEX ix_loan_status       ON bhph.loan_account(dealership_id, status, days_past_due DESC);
CREATE INDEX ix_loan_next_due     ON bhph.loan_account(next_due_date) WHERE status = 'active';
CREATE INDEX ix_loan_borrower     ON bhph.loan_account(borrower_id);
CREATE INDEX ix_schedule_due      ON bhph.payment_schedule(due_date) WHERE status IN ('scheduled','partial','late');
CREATE INDEX ix_ledger_loan       ON bhph.loan_ledger(loan_account_id, id);
CREATE INDEX ix_payment_loan      ON bhph.loan_payment(loan_account_id, received_at DESC);
CREATE INDEX ix_collect_loan      ON bhph.collection_activity(loan_account_id, occurred_at DESC);
CREATE INDEX ix_promise_open      ON bhph.promise_to_pay(promised_date) WHERE status = 'open';
CREATE INDEX ix_insurance_exp     ON bhph.insurance_policy(expiration_date) WHERE status = 'active';

CREATE INDEX ix_appt_time         ON service.service_appointment(dealership_id, scheduled_at);
CREATE INDEX ix_ro_status         ON service.repair_order(dealership_id, status);
CREATE INDEX ix_ro_vehicle        ON service.repair_order(vehicle_id, opened_at DESC);
CREATE INDEX ix_ro_customer       ON service.repair_order(customer_id);
CREATE INDEX ix_ro_unit           ON service.repair_order(inventory_unit_id) WHERE inventory_unit_id IS NOT NULL;
CREATE INDEX ix_job_ro            ON service.ro_job(repair_order_id);
CREATE INDEX ix_job_declined      ON service.ro_job(status) WHERE status = 'declined';
CREATE INDEX ix_jobtech_tech      ON service.ro_job_technician(technician_id, clock_in_at);
CREATE INDEX ix_partline_job      ON service.part_line(ro_job_id);
CREATE INDEX ix_claim_status      ON service.service_contract_claim(dealership_id, status);
CREATE INDEX ix_reminder_due      ON service.service_reminder(dealership_id, status, due_date);

DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['platform.organization','platform.dealership','platform.app_user',
                           'master.customer','master.vehicle','sales.inventory_unit','sales.deal']
  LOOP
    EXECUTE format('CREATE TRIGGER trg_touch BEFORE UPDATE ON %s
                    FOR EACH ROW EXECUTE FUNCTION platform.touch_updated_at()', t);
  END LOOP;
END $$;

-- #####################################################################
-- VIEWS — the reports an independent dealer looks at every day
-- #####################################################################
-- Total cost and age of every unit
CREATE VIEW sales.v_inventory_aging AS
SELECT iu.id, iu.dealership_id, iu.stock_number, v.vin, v.model_year, v.make, v.model, v.title_brand,
       iu.status, iu.list_price,
       iu.base_cost + iu.pack + COALESCE(c.added, 0)        AS total_cost,
       iu.list_price - (iu.base_cost + iu.pack + COALESCE(c.added, 0)) AS potential_gross,
       COALESCE(iu.sold_date, CURRENT_DATE) - iu.received_date AS days_in_stock,
       iu.floorplan_curtailment_due
FROM sales.inventory_unit iu
JOIN master.vehicle v ON v.id = iu.vehicle_id
LEFT JOIN (SELECT inventory_unit_id, SUM(amount) AS added
           FROM sales.inventory_cost_entry GROUP BY 1) c ON c.inventory_unit_id = iu.id;

-- Recon spend vs. approved budget
CREATE VIEW sales.v_recon_vs_budget AS
SELECT ro.id, ro.dealership_id, ro.recon_number, iu.stock_number, ro.status, ro.approved_budget,
       SUM(rl.labor_cost + rl.parts_cost) AS actual_cost,
       SUM(rl.labor_cost + rl.parts_cost) - ro.approved_budget AS over_budget
FROM sales.recon_order ro
JOIN sales.inventory_unit iu ON iu.id = ro.inventory_unit_id
LEFT JOIN sales.recon_line rl ON rl.recon_order_id = ro.id AND rl.status <> 'skipped'
GROUP BY ro.id, iu.stock_number;

-- Sold cars whose title paperwork is not finished (a common legal exposure)
CREATE VIEW sales.v_title_exceptions AS
SELECT d.dealership_id, d.deal_number, iu.stock_number, v.vin, d.delivered_at,
       ti.status AS inbound_title_status, tt.expires_on AS temp_tag_expires
FROM sales.deal d
JOIN sales.inventory_unit iu ON iu.id = d.inventory_unit_id
JOIN master.vehicle v ON v.id = iu.vehicle_id
LEFT JOIN sales.title_record ti ON ti.inventory_unit_id = iu.id AND ti.direction = 'inbound'
LEFT JOIN sales.temp_tag tt ON tt.deal_id = d.id AND tt.voided_at IS NULL
WHERE d.status IN ('contracted','funded','finalized')
  AND NOT EXISTS (SELECT 1 FROM sales.title_record t2
                  WHERE t2.inventory_unit_id = iu.id AND t2.direction = 'outbound'
                    AND t2.status IN ('issued','delivered'));

CREATE VIEW sales.v_campaign_performance AS
SELECT c.id, c.dealership_id, c.name, c.channel, c.actual_spend,
       COUNT(DISTINCT cr.customer_id) AS recipients,
       COUNT(DISTINCT l.id)           AS leads,
       COUNT(DISTINCT d.id) FILTER (WHERE d.status IN ('funded','finalized')) AS deals_sold,
       c.actual_spend / NULLIF(COUNT(DISTINCT d.id) FILTER (WHERE d.status IN ('funded','finalized')), 0) AS cost_per_sale
FROM sales.campaign c
LEFT JOIN sales.campaign_recipient cr ON cr.campaign_id = c.id
LEFT JOIN sales.lead l ON l.campaign_id = c.id
LEFT JOIN sales.deal d ON d.lead_id = l.id
GROUP BY c.id;

-- BHPH portfolio aging (the number every BHPH owner watches)
CREATE VIEW bhph.v_portfolio_aging AS
SELECT dealership_id,
       COUNT(*)                                                     AS active_accounts,
       SUM(principal_balance)                                       AS total_principal,
       SUM(principal_balance) FILTER (WHERE days_past_due = 0)                  AS current_amt,
       SUM(principal_balance) FILTER (WHERE days_past_due BETWEEN 1 AND 30)     AS dpd_1_30,
       SUM(principal_balance) FILTER (WHERE days_past_due BETWEEN 31 AND 60)    AS dpd_31_60,
       SUM(principal_balance) FILTER (WHERE days_past_due BETWEEN 61 AND 90)    AS dpd_61_90,
       SUM(principal_balance) FILTER (WHERE days_past_due > 90)                 AS dpd_90_plus,
       ROUND(100.0 * COUNT(*) FILTER (WHERE days_past_due > 30) / NULLIF(COUNT(*),0), 1) AS pct_over_30
FROM bhph.loan_account
WHERE status = 'active'
GROUP BY dealership_id;

-- Today's collection queue
CREATE VIEW bhph.v_collection_queue AS
SELECT la.id, la.dealership_id, la.account_number, c.first_name, c.last_name,
       la.days_past_due, la.payment_amount, la.next_due_date,
       la.interest_due + la.fees_due AS past_due_charges,
       la.principal_balance, la.last_payment_at, la.collector_id,
       (SELECT MAX(occurred_at) FROM bhph.collection_activity ca WHERE ca.loan_account_id = la.id) AS last_contact_at,
       EXISTS (SELECT 1 FROM bhph.promise_to_pay p
               WHERE p.loan_account_id = la.id AND p.status = 'open' AND p.promised_date >= CURRENT_DATE) AS has_open_promise,
       EXISTS (SELECT 1 FROM bhph.insurance_policy ip
               WHERE ip.loan_account_id = la.id AND ip.status = 'active'
                 AND (ip.expiration_date IS NULL OR ip.expiration_date >= CURRENT_DATE)) AS insured
FROM bhph.loan_account la
JOIN master.customer c ON c.id = la.borrower_id
WHERE la.status = 'active' AND la.days_past_due > 0;

-- ---------- Service reports
-- Open repair orders with their running totals
CREATE VIEW service.v_open_ros AS
SELECT ro.id, ro.dealership_id, ro.ro_number, ro.ro_type, ro.status, ro.promised_at,
       c.last_name, v.year_make_model, iu.stock_number,
       COALESCE(SUM(j.labor_sale) FILTER (WHERE j.status <> 'declined'),0) AS labor,
       COALESCE((SELECT SUM(pl.quantity*pl.unit_price) FROM service.part_line pl
                 JOIN service.ro_job j2 ON j2.id = pl.ro_job_id
                 WHERE j2.repair_order_id = ro.id AND j2.status <> 'declined'),0) AS parts,
       COUNT(j.id) FILTER (WHERE j.status IN ('recommended')) AS awaiting_approval
FROM service.repair_order ro
JOIN (SELECT id, model_year || ' ' || make || ' ' || model AS year_make_model FROM master.vehicle) v ON v.id = ro.vehicle_id
LEFT JOIN master.customer c ON c.id = ro.customer_id
LEFT JOIN sales.inventory_unit iu ON iu.id = ro.inventory_unit_id
LEFT JOIN service.ro_job j ON j.repair_order_id = ro.id
WHERE ro.status NOT IN ('closed','voided')
GROUP BY ro.id, c.last_name, v.year_make_model, iu.stock_number;

-- Technician productivity: hours billed vs. hours on the clock
CREATE VIEW service.v_tech_productivity AS
SELECT t.user_id, u.first_name || ' ' || u.last_name AS technician,
       date_trunc('week', jt.clock_in_at)::date AS week,
       SUM(jt.flagged_hours) AS flagged_hours,
       ROUND(SUM(EXTRACT(EPOCH FROM (jt.clock_out_at - jt.clock_in_at)) / 3600.0)::numeric, 2) AS clocked_hours,
       ROUND(100 * SUM(jt.flagged_hours) /
             NULLIF(SUM(EXTRACT(EPOCH FROM (jt.clock_out_at - jt.clock_in_at)) / 3600.0), 0)::numeric, 0) AS efficiency_pct
FROM service.ro_job_technician jt
JOIN service.technician t ON t.user_id = jt.technician_id
JOIN platform.app_user u ON u.id = t.user_id
WHERE jt.clock_out_at IS NOT NULL
GROUP BY t.user_id, u.first_name, u.last_name, week;

-- Declined work worth following up (customer ROs only)
CREATE VIEW service.v_declined_work AS
SELECT ro.dealership_id, ro.ro_number, ro.closed_at, c.id AS customer_id, c.first_name, c.last_name,
       j.line_code, COALESCE(lo.description, j.complaint) AS work, j.labor_sale AS quoted_labor
FROM service.ro_job j
JOIN service.repair_order ro ON ro.id = j.repair_order_id
JOIN master.customer c ON c.id = ro.customer_id
LEFT JOIN service.labor_operation lo ON lo.id = j.labor_operation_id
WHERE j.status = 'declined' AND ro.ro_type = 'customer';

-- Full history of a vehicle in our shop, including before we sold it
CREATE VIEW service.v_vehicle_history AS
SELECT v.vin, ro.dealership_id, ro.ro_number, ro.ro_type, ro.opened_at, ro.mileage_in,
       j.line_code, j.pay_type, COALESCE(lo.description, j.complaint) AS work, j.correction, j.status
FROM service.repair_order ro
JOIN master.vehicle v ON v.id = ro.vehicle_id
JOIN service.ro_job j ON j.repair_order_id = ro.id
LEFT JOIN service.labor_operation lo ON lo.id = j.labor_operation_id;

-- #####################################################################
-- DEFAULT POSTING CODES (map each to the dealer's QuickBooks accounts
-- in platform.gl_account_map during onboarding)
-- #####################################################################
INSERT INTO platform.posting_code (code, name, qb_account_type, normal_balance, control_type, description) VALUES
-- cash & receivables
('CASH',                  'Cash / undeposited funds',        'Other Current Assets',     'D', 'none',     'Payments received before bank deposit'),
('BANK',                  'Operating bank account',          'Bank',                     'D', 'none',     NULL),
('CONTRACTS_IN_TRANSIT',  'Contracts in transit',            'Other Current Assets',     'D', 'deal',     'Owed by outside lender until funded'),
('DEFERRED_DOWN_RECV',    'Deferred down payments receivable','Other Current Assets',    'D', 'customer', 'Pick-up payments not yet collected'),
('BHPH_NOTES_RECV',       'BHPH notes receivable',           'Other Current Assets',     'D', 'loan',     'Principal owed on in-house loans'),
('BHPH_INTEREST_RECV',    'BHPH accrued interest receivable','Other Current Assets',     'D', 'loan',     NULL),
('BHPH_FEES_RECV',        'BHPH fees receivable',            'Other Current Assets',     'D', 'loan',     'Late / NSF / repo fees owed'),
('BHPH_LOSS_RESERVE',     'Allowance for BHPH credit losses','Other Current Assets',     'C', 'none',     'Contra-asset against notes receivable'),
-- inventory
('VEHICLE_INVENTORY',     'Vehicle inventory',               'Other Current Assets',     'D', 'stock',    'Purchase cost + fees + recon + pack'),
('REPO_INVENTORY',        'Repossessed vehicles held for sale','Other Current Assets',   'D', 'stock',    NULL),
-- liabilities
('FLOORPLAN_PAYABLE',     'Floorplan notes payable',         'Other Current Liabilities','C', 'stock',    NULL),
('AUCTION_PAYABLE',       'Auction / wholesaler payable',    'Accounts payable (A/P)',   'C', 'vendor',   NULL),
('VENDOR_PAYABLE',        'Recon & other vendors payable',   'Accounts payable (A/P)',   'C', 'vendor',   NULL),
('TRADE_PAYOFF_PAYABLE',  'Trade-in lien payoffs owed',      'Other Current Liabilities','C', 'deal',     NULL),
('SALES_TAX_PAYABLE',     'Sales tax payable',               'Other Current Liabilities','C', 'none',     NULL),
('TITLE_FEES_PAYABLE',    'Title / registration fees owed to state','Other Current Liabilities','C','none', NULL),
('FI_PRODUCT_PAYABLE',    'Service contract / GAP premiums owed','Other Current Liabilities','C','vendor',NULL),
('CUSTOMER_DEPOSITS',     'Customer deposits',               'Other Current Liabilities','C', 'customer', NULL),
('UNEARNED_INTEREST',     'Unearned interest (precomputed loans)','Other Current Liabilities','C','loan', NULL),
-- income
('VEHICLE_SALES_RETAIL',  'Vehicle sales — retail',          'Income',                   'C', 'stock',    NULL),
('VEHICLE_SALES_WHOLESALE','Vehicle sales — wholesale',      'Income',                   'C', 'stock',    NULL),
('DOC_FEE_INCOME',        'Documentation fee income',        'Income',                   'C', 'none',     NULL),
('FI_PRODUCT_INCOME',     'Service contract / GAP income',   'Income',                   'C', 'none',     NULL),
('LENDER_RESERVE_INCOME', 'Finance reserve income',          'Income',                   'C', 'none',     NULL),
('BHPH_INTEREST_INCOME',  'BHPH interest income',            'Income',                   'C', 'none',     NULL),
('BHPH_FEE_INCOME',       'BHPH late / NSF fee income',      'Other Income',             'C', 'none',     NULL),
-- cost of sales & expenses
('VEHICLE_COST_RETAIL',   'Cost of vehicles sold — retail',  'Cost of Goods Sold',       'D', 'stock',    NULL),
('VEHICLE_COST_WHOLESALE','Cost of vehicles sold — wholesale','Cost of Goods Sold',      'D', 'stock',    NULL),
('FI_PRODUCT_COST',       'Service contract / GAP cost',     'Cost of Goods Sold',       'D', 'none',     NULL),
('LENDER_DISCOUNT',       'Outside lender discount fees',    'Cost of Goods Sold',       'D', 'deal',     'Subprime lender acquisition fees'),
('RECON_IN_HOUSE_CLEARING','In-house recon labor clearing',  'Other Current Liabilities','C', 'stock',    'Offsets in-house labor capitalised into inventory'),
('FLOORPLAN_INTEREST',    'Floorplan interest expense',      'Expenses',                 'D', 'stock',    NULL),
('BHPH_BAD_DEBT',         'BHPH credit loss expense',        'Expenses',                 'D', 'none',     'Provision / charge-offs'),
('REPO_EXPENSE',          'Repossession expense',            'Expenses',                 'D', 'loan',     NULL),
('GPS_EXPENSE',           'GPS / starter-interrupt devices', 'Expenses',                 'D', 'stock',    NULL),
('COMMISSION_EXPENSE',    'Sales commissions',               'Expenses',                 'D', 'none',     NULL),
('ADVERTISING_EXPENSE',   'Advertising',                     'Expenses',                 'D', 'none',     NULL),
('CARD_FEES_EXPENSE',     'Card / ACH processing fees',      'Expenses',                 'D', 'none',     NULL),
-- service department
('SERVICE_LABOR_SALES',   'Service labor sales — customer',  'Income',                   'C', 'none',     NULL),
('SERVICE_PARTS_SALES',   'Service parts sales — customer',  'Income',                   'C', 'none',     NULL),
('SUBLET_SALES',          'Sublet sales',                    'Income',                   'C', 'none',     NULL),
('SHOP_FEE_INCOME',       'Shop supplies / disposal fees',   'Income',                   'C', 'none',     NULL),
('SERVICE_CONTRACT_LABOR','Service contract claim labor',    'Income',                   'C', 'none',     NULL),
('SERVICE_CONTRACT_PARTS','Service contract claim parts',    'Income',                   'C', 'none',     NULL),
('SERVICE_CONTRACT_RECV', 'Service contract claims receivable','Accounts receivable (A/R)','D','vendor',   'Owed by warranty companies'),
('CUSTOMER_CHARGE_RECV',  'Customer charge accounts',        'Accounts receivable (A/R)','D', 'customer', NULL),
('PARTS_INVENTORY',       'Parts inventory (shelf stock)',   'Other Current Assets',     'D', 'none',     NULL),
('SERVICE_LABOR_COST',    'Technician labor cost',           'Cost of Goods Sold',       'D', 'none',     'Tech pay on customer & claim work'),
('SERVICE_PARTS_COST',    'Cost of parts sold',              'Cost of Goods Sold',       'D', 'none',     NULL),
('SUBLET_COST',           'Cost of sublet',                  'Cost of Goods Sold',       'D', 'vendor',   NULL),
('TECH_WAGES_CLEARING',   'Technician wages clearing',       'Other Current Liabilities','C', 'none',     'Offsets tech pay booked to jobs; cleared by payroll'),
('DEALER_WARRANTY_EXPENSE','Dealer warranty / policy repairs','Expenses',                'D', 'stock',    'Repairs on cars we sold under our own warranty'),
('GOODWILL_EXPENSE',      'Goodwill repairs',                'Expenses',                 'D', 'none',     NULL);

-- migrate:down
-- Initial schema: no automatic rollback. Restore from backup instead.
