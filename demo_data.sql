-- =============================================================================
-- DM Samurai DMS — demo data
-- Matches the demo screens (inventory list, deal D-24121, deal pipeline).
-- All names, VINs, phone numbers and emails are fictional.
-- Dates are relative to the day you load it, so aging stays realistic.
--
--   psql -d dm_samurai -v ON_ERROR_STOP=1 -f seed/demo_data.sql
-- =============================================================================
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL app.user_id = '';

-- Lookup helpers (session-only)
CREATE FUNCTION pg_temp.usr(p text)  RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM core.app_user WHERE email = p || '@lonestarauto.example' $$;
CREATE FUNCTION pg_temp.emp(p text)  RETURNS bigint LANGUAGE sql AS $$ SELECT e.id FROM hr.employee e JOIN core.app_user u ON u.id = e.user_id WHERE u.email = p || '@lonestarauto.example' $$;
CREATE FUNCTION pg_temp.unit(p text) RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM inv.inventory_unit WHERE stock_number = p $$;
CREATE FUNCTION pg_temp.veh(p text)  RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM inv.vehicle WHERE vin = p $$;
CREATE FUNCTION pg_temp.cust(p text) RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM crm.customer WHERE customer_number = p $$;
CREATE FUNCTION pg_temp.deal(p text) RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM sales.deal WHERE deal_number = p $$;
CREATE FUNCTION pg_temp.lender(p text) RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM core.lender WHERE short_name = p $$;
CREATE FUNCTION pg_temp.vendor(p text) RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM core.vendor WHERE name = p $$;
CREATE FUNCTION pg_temp.acct(p text) RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM acct.gl_account WHERE rooftop_id = 1 AND account_number = p $$;
CREATE FUNCTION pg_temp.part(p text) RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM parts.part WHERE rooftop_id = 1 AND part_number = p $$;
CREATE FUNCTION pg_temp.op(p text)   RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM svc.op_code WHERE rooftop_id = 1 AND code = p $$;
CREATE FUNCTION pg_temp.ro(p text)   RETURNS bigint LANGUAGE sql AS $$ SELECT id FROM svc.repair_order WHERE ro_number = p $$;

-- =============================================================================
-- Organisation
-- =============================================================================
INSERT INTO core.dealer_group (name, legal_name) VALUES ('Lone Star Auto Group', 'Lone Star Auto Group, LLC');

INSERT INTO core.tax_jurisdiction (name, state, county, city, motor_vehicle_tax_rate, general_sales_tax_rate, trade_in_credit, doc_fee_taxable, effective_from)
VALUES ('Texas — Austin (Travis County)', 'TX', 'Travis', 'Austin', 0.0625, 0.0825, true, false, '2020-01-01'),
       ('Texas — Round Rock (Williamson County)', 'TX', 'Williamson', 'Round Rock', 0.0625, 0.0825, true, false, '2020-01-01');

INSERT INTO core.rooftop (dealer_group_id, code, name, legal_name, franchise_makes, address_line1, city, state, postal_code, phone, timezone, dealer_license_no, tax_jurisdiction_id, default_doc_fee, default_labor_rate)
VALUES (1, 'LSTA', 'Lone Star Toyota — Austin', 'Lone Star Toyota of Austin, LLC', '{Toyota}', '9100 Research Blvd', 'Austin', 'TX', '78758', '(512) 555-0100', 'America/Chicago', 'P-104455', 1, 150, 165),
       (1, 'LSHR', 'Lone Star Honda — Round Rock', 'Lone Star Honda of Round Rock, LLC', '{Honda}', '2400 N IH-35', 'Round Rock', 'TX', '78681', '(512) 555-0200', 'America/Chicago', 'P-104456', 2, 150, 159);

INSERT INTO core.department (rooftop_id, code, name)
SELECT r.id, d.code, d.name FROM core.rooftop r
CROSS JOIN (VALUES ('NEW','New Vehicles'),('USED','Used Vehicles'),('FI','Finance & Insurance'),('SERVICE','Service'),
                   ('PARTS','Parts'),('BDC','Business Development'),('ACCOUNTING','Accounting'),('ADMIN','Administration')) d(code, name);

INSERT INTO core.document_counter (rooftop_id, doc_type, prefix, next_value, pad_width) VALUES
  (1, 'DEAL', 'D-', 24128, 5), (1, 'RO', 'RO-', 58823, 5), (1, 'PO', 'PO-', 1043, 5),
  (1, 'COUNTER', 'CT-', 312, 5), (1, 'JE', 'JE-', 1, 6), (1, 'RECEIPT', 'CR-', 1, 6), (1, 'CUSTOMER', 'C-', 10001, 6),
  (2, 'DEAL', 'D-', 51001, 5), (2, 'RO', 'RO-', 30001, 5), (2, 'PO', 'PO-', 1, 5),
  (2, 'COUNTER', 'CT-', 1, 5), (2, 'JE', 'JE-', 1, 6), (2, 'RECEIPT', 'CR-', 1, 6);

-- Roles and a starter set of permissions
INSERT INTO core.role (code, name) VALUES
  ('gm','General Manager'), ('sales_manager','Sales / Desk Manager'), ('salesperson','Salesperson'),
  ('fi_manager','F&I Manager'), ('bdc_rep','BDC Representative'), ('service_advisor','Service Advisor'),
  ('technician','Technician'), ('parts_counter','Parts Counter'), ('accounting','Accounting'), ('admin','System Administrator');

INSERT INTO core.permission (code, description) VALUES
  ('inventory.view','See inventory'), ('inventory.edit','Add and edit vehicles'), ('inventory.price.edit','Change vehicle prices'),
  ('inventory.cost.view','See vehicle cost and gross'),
  ('deal.create','Start deals'), ('deal.desk','Desk deals and change pricing'), ('deal.fi','Work F&I menu and lender submissions'),
  ('deal.void','Void or unwind deals'), ('deal.book','Book deals to accounting'),
  ('credit.view_ssn','Decrypt and view full SSN'),
  ('crm.view','See customers and leads'), ('crm.edit','Edit customers, leads, activities'),
  ('service.ro.write','Open and edit repair orders'), ('service.ro.close','Close repair orders'), ('service.tech_time','Clock on jobs'),
  ('parts.sell','Sell parts and issue to ROs'), ('parts.purchase','Create and receive purchase orders'),
  ('gl.view','See the general ledger'), ('gl.post','Post journal entries'), ('gl.close_period','Close accounting periods'),
  ('payroll.view','See payroll'), ('payroll.approve','Approve payroll runs'),
  ('admin.users','Manage users and roles');

INSERT INTO core.role_permission (role_id, permission_id)
SELECT r.id, p.id FROM core.role r JOIN core.permission p ON
  CASE r.code
    WHEN 'gm'              THEN p.code NOT IN ('admin.users','credit.view_ssn')
    WHEN 'admin'           THEN true
    WHEN 'sales_manager'   THEN p.code IN ('inventory.view','inventory.edit','inventory.price.edit','inventory.cost.view','deal.create','deal.desk','deal.void','crm.view','crm.edit')
    WHEN 'salesperson'     THEN p.code IN ('inventory.view','deal.create','crm.view','crm.edit')
    WHEN 'fi_manager'      THEN p.code IN ('inventory.view','inventory.cost.view','deal.fi','deal.book','credit.view_ssn','crm.view')
    WHEN 'bdc_rep'         THEN p.code IN ('inventory.view','crm.view','crm.edit')
    WHEN 'service_advisor' THEN p.code IN ('service.ro.write','service.ro.close','crm.view','crm.edit','parts.sell')
    WHEN 'technician'      THEN p.code IN ('service.tech_time')
    WHEN 'parts_counter'   THEN p.code IN ('parts.sell','parts.purchase','crm.view')
    WHEN 'accounting'      THEN p.code IN ('gl.view','gl.post','gl.close_period','payroll.view','payroll.approve','deal.book','inventory.cost.view')
  END;

INSERT INTO core.app_user (dealer_group_id, email, first_name, last_name, phone, auth_subject, default_rooftop_id, last_login_at) VALUES
  (1, 'elena.vargas@lonestarauto.example',  'Elena',  'Vargas', '(512) 555-0111', 'idp|ev001', 1, now() - interval '2 hours'),
  (1, 'marcus.hill@lonestarauto.example',   'Marcus', 'Hill',   '(512) 555-0112', 'idp|mh002', 1, now() - interval '30 minutes'),
  (1, 'jordan.park@lonestarauto.example',   'Jordan', 'Park',   '(512) 555-0113', 'idp|jp003', 1, now() - interval '10 minutes'),
  (1, 'ana.ruiz@lonestarauto.example',      'Ana',    'Ruiz',   '(512) 555-0114', 'idp|ar004', 1, now() - interval '1 hour'),
  (1, 'derek.cole@lonestarauto.example',    'Derek',  'Cole',   '(512) 555-0115', 'idp|dc005', 1, now() - interval '3 hours'),
  (1, 'priya.shah@lonestarauto.example',    'Priya',  'Shah',   '(512) 555-0116', 'idp|ps006', 1, now() - interval '20 minutes'),
  (1, 'luis.ortega@lonestarauto.example',   'Luis',   'Ortega', '(512) 555-0117', 'idp|lo007', 1, now() - interval '5 minutes'),
  (1, 'tom.becker@lonestarauto.example',    'Tom',    'Becker', '(512) 555-0118', 'idp|tb008', 1, now() - interval '15 minutes'),
  (1, 'chris.nguyen@lonestarauto.example',  'Chris',  'Nguyen', '(512) 555-0119', 'idp|cn009', 1, now() - interval '25 minutes'),
  (1, 'rachel.kim@lonestarauto.example',    'Rachel', 'Kim',    '(512) 555-0120', 'idp|rk010', 1, now() - interval '1 day'),
  (1, 'sam.patel@lonestarauto.example',     'Sam',    'Patel',  '(512) 555-0121', 'idp|sp011', 1, now() - interval '2 days');

INSERT INTO core.user_rooftop_role (user_id, rooftop_id, role_id)
SELECT pg_temp.usr(x.u), 1, (SELECT id FROM core.role WHERE code = x.r) FROM (VALUES
  ('elena.vargas','gm'), ('marcus.hill','sales_manager'), ('jordan.park','salesperson'), ('ana.ruiz','salesperson'),
  ('derek.cole','salesperson'), ('priya.shah','fi_manager'), ('luis.ortega','bdc_rep'), ('tom.becker','service_advisor'),
  ('chris.nguyen','technician'), ('rachel.kim','accounting'), ('sam.patel','parts_counter')) x(u, r);
-- The GM and controller also cover the Honda store
INSERT INTO core.user_rooftop_role (user_id, rooftop_id, role_id) VALUES
  (pg_temp.usr('elena.vargas'), 2, (SELECT id FROM core.role WHERE code = 'gm')),
  (pg_temp.usr('rachel.kim'),   2, (SELECT id FROM core.role WHERE code = 'accounting'));

INSERT INTO core.lender (dealer_group_id, name, short_name, is_retail, is_lease, is_floorplan, is_captive, routing_id, max_reserve_points, phone) VALUES
  (1, 'Toyota Financial Services', 'TFS',  true, true,  true,  true,  'R1-TFS',  2.000, '(800) 555-0301'),
  (1, 'Ally Financial',            'ALLY', true, true,  true,  false, 'R1-ALLY', 2.500, '(800) 555-0302'),
  (1, 'Capital One Auto Finance',  'COAF', true, false, false, false, 'R1-COAF', 2.000, '(800) 555-0303'),
  (1, 'Hill Country Credit Union', 'HCCU', true, false, false, false, 'DT-HCCU', 1.500, '(512) 555-0304');

INSERT INTO core.vendor (dealer_group_id, name, vendor_type, account_number, phone, payment_terms_days, is_1099) VALUES
  (1, 'Toyota Motor Sales — Parts',  'parts',       'TMS-44821',  '(800) 555-0401', 30, false),
  (1, 'Capitol Glass & Tint',        'sublet',      'CGT-1188',   '(512) 555-0402', 15, true),
  (1, 'Precision Dent & Detail',     'recon',       'PDD-0091',   '(512) 555-0403', 15, true),
  (1, 'Central Texas Auto Auction',  'auction',     'CTAA-7731',  '(512) 555-0404', 7,  false),
  (1, 'Patriot Vehicle Protection',  'fi_provider', 'PVP-20455',  '(800) 555-0405', 30, false);

-- =============================================================================
-- Vehicles and inventory  (rooftop 1 — Lone Star Toyota)
-- =============================================================================
INSERT INTO inv.vehicle (vin, model_year, make, model, trim, body_style, cab_style, drivetrain, engine, transmission, fuel_type, exterior_color, interior_color, doors) VALUES
  ('3TMLB5JN4SM012847', 2025, 'Toyota',    'Tacoma',   'TRD Off-Road', 'pickup', 'Double Cab', '4WD', '2.4L I4 Turbo',  '8-speed automatic', 'gas',    'Bronze Oxide',   'Black',     4),
  ('2HKRW2H82MH603115', 2021, 'Honda',     'CR-V',     'EX-L',         'suv',    NULL,         'AWD', '1.5L I4 Turbo',  'CVT',               'gas',    'Platinum White', 'Black',     4),
  ('2T3P1RFV5SW118402', 2025, 'Toyota',    'RAV4',     'XLE',          'suv',    NULL,         'AWD', '2.5L I4',        '8-speed automatic', 'gas',    'Lunar Rock',     'Black',     4),
  ('1FTFW1E5XPKD44210', 2023, 'Ford',      'F-150',    'XLT',          'pickup', 'SuperCrew',  '4WD', '3.5L V6 EcoBoost','10-speed automatic','gas',    'Agate Black',    'Medium Dark Slate', 4),
  ('3GNAXKEV7NL230981', 2022, 'Chevrolet', 'Equinox',  'LT',           'suv',    NULL,         'FWD', '1.5L I4 Turbo',  '6-speed automatic', 'gas',    'Mosaic Black',   'Jet Black', 4),
  ('4T1G11AK2SU702316', 2025, 'Toyota',    'Camry',    'SE',           'sedan',  NULL,         'FWD', '2.5L I4 Hybrid', 'eCVT',              'hybrid', 'Reservoir Blue', 'Black',     4),
  ('3TYKD5HN6ST004112', 2025, 'Toyota',    'Tacoma',   'TRD Sport',    'pickup', 'Double Cab', '4WD', '2.4L I4 Turbo',  '8-speed automatic', 'gas',    'Ice Cap',        'Black',     4),
  ('4T1G11AK8RU889034', 2024, 'Toyota',    'Camry',    'SE',           'sedan',  NULL,         'FWD', '2.5L I4',        '8-speed automatic', 'gas',    'Celestial Silver','Black',    4),
  ('5TDGZRBH1NS214470', 2022, 'Toyota',    'Highlander','XLE',         'suv',    NULL,         'AWD', '3.5L V6',        '8-speed automatic', 'gas',    'Magnetic Gray',  'Black',     4),
  ('2HGFC2F5XHH512233', 2017, 'Honda',     'Civic',    'LX',           'sedan',  NULL,         'FWD', '2.0L I4',        'CVT',               'gas',    'Lunar Silver',   'Black',     4),
  ('5TDJZRFH3KS620118', 2019, 'Toyota',    'Highlander','XLE',         'suv',    NULL,         'AWD', '3.5L V6',        '8-speed automatic', 'gas',    'Celestial Silver','Ash',      4),
  ('4T1C11AK1LU912345', 2020, 'Toyota',    'Camry',    'LE',           'sedan',  NULL,         'FWD', '2.5L I4',        '8-speed automatic', 'gas',    'Super White',    'Ash',       4);

INSERT INTO inv.inventory_unit (rooftop_id, vehicle_id, stock_number, condition, status, acquisition_source, acquired_on, in_stock_on, odometer, msrp, invoice_amount, holdback, acquisition_cost, list_price, internet_price, floorplan_lender_id, floorplan_amount, lot_location, key_tag) VALUES
  (1, pg_temp.veh('3TMLB5JN4SM012847'), 'T25-0418', 'new',  'available',  'factory',         current_date - 15, current_date - 12, 12,    46240, 43315, 925, 43315, 44985, 44985, pg_temp.lender('TFS'),  43315, 'Row A-04', 'K-118'),
  (1, pg_temp.veh('2HKRW2H82MH603115'), 'U21-1142', 'used', 'available',  'auction',         current_date - 80, current_date - 74, 41208, NULL,  NULL,  0,   23605, 26450, 26450, pg_temp.lender('ALLY'), 21000, 'Row U-11', 'K-142'),
  (1, pg_temp.veh('2T3P1RFV5SW118402'), 'T25-0433', 'new',  'in_transit', 'factory',         current_date - 3,  NULL,              6,     35180, 33190, 704, 33190, 34210, 34210, pg_temp.lender('TFS'),  33190, NULL,       NULL),
  (1, pg_temp.veh('1FTFW1E5XPKD44210'), 'U23-0987', 'used', 'available',  'street_purchase', current_date - 50, current_date - 47, 28551, NULL,  NULL,  0,   38900, 41780, 41780, pg_temp.lender('ALLY'), 35000, 'Row U-03', 'K-087'),
  (1, pg_temp.veh('3GNAXKEV7NL230981'), 'U22-1201', 'used', 'available',  'trade_in',        current_date - 40, current_date - 36, 33904, NULL,  NULL,  0,   20450, 22995, 22995, NULL,                  NULL,  'Row U-07', 'K-201'),
  (1, pg_temp.veh('4T1G11AK2SU702316'), 'T25-0441', 'new',  'available',  'factory',         current_date - 6,  current_date - 4,  9,     32415, 30480, 648, 30480, 31560, 31560, pg_temp.lender('TFS'),  30480, 'Row A-11', 'K-141'),
  (1, pg_temp.veh('3TYKD5HN6ST004112'), 'T25-0402', 'new',  'available',  'factory',         current_date - 40, current_date - 37, 14,    42690, 38080, 854, 38080, 41890, 41200, pg_temp.lender('TFS'),  38080, 'Row A-02', 'K-102'),
  (1, pg_temp.veh('4T1G11AK8RU889034'), 'U24-0311', 'used', 'available',  'lease_return',    current_date - 25, current_date - 21, 18744, NULL,  NULL,  0,   24000, 24950, 24950, pg_temp.lender('ALLY'), 21000, 'Row U-14', 'K-311'),
  (1, pg_temp.veh('5TDGZRBH1NS214470'), 'U22-0877', 'used', 'in_recon',   'auction',         current_date - 2,  current_date - 1,  36120, NULL,  NULL,  0,   31750, NULL,  NULL,  pg_temp.lender('ALLY'), 28000, 'Recon bay', 'K-877');

INSERT INTO inv.unit_option (inventory_unit_id, option_code, description, msrp, invoice) VALUES
  (pg_temp.unit('T25-0418'), 'TP',  'Technology Package', 1225, 1066),
  (pg_temp.unit('T25-0418'), 'RB',  'Premium Audio by JBL', 565, 492),
  (pg_temp.unit('T25-0441'), 'PW',  'Power moonroof', 1100, 957),
  (pg_temp.unit('T25-0402'), 'TW',  'Tow Package', 650, 566);

INSERT INTO inv.recon_item (inventory_unit_id, description, vendor_id, status, estimated_cost, actual_cost, completed_on) VALUES
  (pg_temp.unit('U21-1142'), 'Used vehicle inspection, front brakes, LOF', NULL,                                   'done', 640, 640, current_date - 70),
  (pg_temp.unit('U21-1142'), 'Paintless dent repair and full detail',     pg_temp.vendor('Precision Dent & Detail'), 'done', 360, 360, current_date - 68),
  (pg_temp.unit('U23-0987'), 'Detail and windshield chip repair',         pg_temp.vendor('Capitol Glass & Tint'),    'done', 470, 470, current_date - 44),
  (pg_temp.unit('U22-1201'), 'Inspection, tires (2), detail',             NULL,                                   'done', 380, 380, current_date - 33),
  (pg_temp.unit('U24-0311'), 'Detail',                                    pg_temp.vendor('Precision Dent & Detail'), 'done', 0, 0, current_date - 20),
  (pg_temp.unit('U22-0877'), 'Used vehicle inspection',                   NULL,                                   'in_progress', 450, NULL, NULL),
  (pg_temp.unit('U22-0877'), 'Replace rear tires',                        NULL,                                   'approved', 520, NULL, NULL);

-- A price drop on the aging CR-V (writes inv.price_change via trigger)
UPDATE inv.inventory_unit SET list_price = 27450, internet_price = 27450 WHERE stock_number = 'U21-1142';
UPDATE inv.inventory_unit SET list_price = 26450, internet_price = 26450 WHERE stock_number = 'U21-1142';
UPDATE inv.price_change SET reason = CASE WHEN new_price = 26450 THEN '60-day market adjustment' ELSE 'Initial pricing correction' END,
                            changed_by = pg_temp.usr('marcus.hill');

-- =============================================================================
-- Customers, leads, activities, appointments
-- =============================================================================
INSERT INTO crm.customer (dealer_group_id, customer_number, first_name, last_name, email, phone_mobile, date_of_birth, drivers_license_no, drivers_license_state, preferred_contact, consent_call_at, consent_text_at, consent_email_at, primary_rooftop_id) VALUES
  (1, 'C-010001', 'Maria',    'Delgado',  'maria.delgado@example.com',  '(512) 555-0148', '1986-04-12', 'TX40118822', 'TX', 'text',  now() - interval '30 days', now() - interval '30 days', now() - interval '30 days', 1),
  (1, 'C-010002', 'Kevin',    'Osei',     'kevin.osei@example.com',     '(512) 555-0149', '1990-09-03', 'TX40229913', 'TX', 'phone', now() - interval '20 days', NULL,                     now() - interval '20 days', 1),
  (1, 'C-010003', 'Ama',      'Osei',     'ama.osei@example.com',       '(512) 555-0150', '1991-02-17', 'TX40229914', 'TX', 'email', NULL,                      NULL,                     now() - interval '6 days',  1),
  (1, 'C-010004', 'Linh',     'Tran',     'linh.tran@example.com',      '(512) 555-0151', '1995-11-28', 'TX40331207', 'TX', 'text',  now() - interval '3 days',  now() - interval '3 days',  NULL,                      1),
  (1, 'C-010005', 'Sam',      'Whitaker', 'sam.whitaker@example.com',   '(512) 555-0152', '1979-06-08', 'TX40442380', 'TX', 'phone', now() - interval '12 days', NULL,                     NULL,                      1),
  (1, 'C-010006', 'Grace',    'Holloway', 'grace.holloway@example.com', '(512) 555-0153', '1968-01-30', 'TX40553311', 'TX', 'email', NULL,                      NULL,                     now() - interval '9 days',  1),
  (1, 'C-010007', 'Daniel',   'Brooks',   'daniel.brooks@example.com',  '(512) 555-0154', '1982-07-21', NULL,         NULL, 'text',  now() - interval '2 years', now() - interval '2 years', now() - interval '2 years', 1),
  (1, 'C-010008', 'Monica',   'Reyes',    'monica.reyes@example.com',   '(512) 555-0155', '1993-03-14', NULL,         NULL, 'text',  NULL,                      now() - interval '1 year',  NULL,                      1),
  (1, 'C-010009', 'Priyanka', 'Rao',      'priyanka.rao@example.com',   '(512) 555-0156', NULL,         NULL,         NULL, 'email', NULL,                      NULL,                     now() - interval '40 minutes', 1),
  (1, 'C-010010', 'Brian',    'Castillo', 'brian.castillo@example.com', '(512) 555-0157', NULL,         NULL,         NULL, 'phone', now() - interval '18 days', NULL,                     NULL,                      1);

INSERT INTO crm.customer_address (customer_id, address_type, line1, city, state, postal_code, county, months_at_address) VALUES
  (pg_temp.cust('C-010001'), 'home', '1407 Kinney Ave',          'Austin',     'TX', '78704', 'Travis',     38),
  (pg_temp.cust('C-010002'), 'home', '8820 Burnet Rd Apt 214',   'Austin',     'TX', '78757', 'Travis',     27),
  (pg_temp.cust('C-010003'), 'home', '8820 Burnet Rd Apt 214',   'Austin',     'TX', '78757', 'Travis',     27),
  (pg_temp.cust('C-010004'), 'home', '3201 Speedway',            'Austin',     'TX', '78705', 'Travis',     14),
  (pg_temp.cust('C-010005'), 'home', '512 Oak Bluff Dr',         'Round Rock', 'TX', '78681', 'Williamson', 96),
  (pg_temp.cust('C-010006'), 'home', '4106 Avenue F',            'Austin',     'TX', '78751', 'Travis',     140),
  (pg_temp.cust('C-010007'), 'home', '11302 Pecan Creek Pkwy',   'Austin',     'TX', '78750', 'Williamson', 61),
  (pg_temp.cust('C-010008'), 'home', '2215 E Cesar Chavez St',   'Austin',     'TX', '78702', 'Travis',     22);

INSERT INTO crm.customer_vehicle (customer_id, vehicle_id, owned_from, purchased_here, last_odometer, lienholder, payoff_estimate) VALUES
  (pg_temp.cust('C-010002'), pg_temp.veh('2HGFC2F5XHH512233'), '2019-05-10', false, 88412, 'Honda Financial Services', 6210),
  (pg_temp.cust('C-010007'), pg_temp.veh('5TDJZRFH3KS620118'), '2019-08-02', true,  61870, NULL, NULL),
  (pg_temp.cust('C-010008'), pg_temp.veh('4T1C11AK1LU912345'), '2020-03-15', true,  47220, 'Toyota Financial Services', 4100);

INSERT INTO crm.lead_source (dealer_group_id, name, channel, monthly_cost) VALUES
  (1, 'Website',       'internet',    0),
  (1, 'Cars.com',      'third_party', 2400),
  (1, 'Walk-in',       'walk_in',     0),
  (1, 'Phone',         'phone',       0),
  (1, 'Service drive', 'service',     0),
  (1, 'Referral',      'referral',    0);

INSERT INTO crm.lead (rooftop_id, customer_id, lead_source_id, source_detail, interest_condition, interest_unit_id, interest_description, has_trade, status, lost_reason, salesperson_id, bdc_rep_id, received_at, first_response_at, closed_at) VALUES
  (1, pg_temp.cust('C-010001'), (SELECT id FROM crm.lead_source WHERE name = 'Website'),  'Tacoma VDP — Get e-price', 'new',  pg_temp.unit('T25-0402'), NULL, false, 'sold', NULL, pg_temp.usr('jordan.park'), pg_temp.usr('luis.ortega'), now() - interval '16 days', now() - interval '16 days' + interval '6 minutes', now() - interval '9 days'),
  (1, pg_temp.cust('C-010002'), (SELECT id FROM crm.lead_source WHERE name = 'Cars.com'), 'Listing inquiry',          'used', pg_temp.unit('U21-1142'), NULL, true,  'working', NULL, pg_temp.usr('ana.ruiz'), pg_temp.usr('luis.ortega'), now() - interval '8 days', now() - interval '8 days' + interval '11 minutes', NULL),
  (1, pg_temp.cust('C-010004'), (SELECT id FROM crm.lead_source WHERE name = 'Walk-in'),  NULL,                       'used', pg_temp.unit('U24-0311'), NULL, false, 'working', NULL, pg_temp.usr('jordan.park'), NULL, now() - interval '1 day', now() - interval '1 day', NULL),
  (1, pg_temp.cust('C-010005'), (SELECT id FROM crm.lead_source WHERE name = 'Phone'),    'Called about F-150',       'used', pg_temp.unit('U23-0987'), NULL, false, 'working', NULL, pg_temp.usr('derek.cole'), NULL, now() - interval '5 days', now() - interval '5 days', NULL),
  (1, pg_temp.cust('C-010009'), (SELECT id FROM crm.lead_source WHERE name = 'Website'),  'RAV4 XLE — Check availability', 'new', pg_temp.unit('T25-0433'), NULL, true, 'new', NULL, NULL, pg_temp.usr('luis.ortega'), now() - interval '40 minutes', NULL, NULL),
  (1, pg_temp.cust('C-010010'), (SELECT id FROM crm.lead_source WHERE name = 'Cars.com'), 'Camry inquiry',            'new',  NULL, '2025 Camry hybrid under $33k', false, 'lost', 'Bought elsewhere', pg_temp.usr('derek.cole'), pg_temp.usr('luis.ortega'), now() - interval '18 days', now() - interval '18 days' + interval '2 hours', now() - interval '4 days'),
  (1, pg_temp.cust('C-010006'), (SELECT id FROM crm.lead_source WHERE name = 'Referral'), 'Referred by Daniel Brooks', 'used', pg_temp.unit('U22-1201'), NULL, false, 'sold', NULL, pg_temp.usr('derek.cole'), NULL, now() - interval '9 days', now() - interval '9 days' + interval '20 minutes', now() - interval '2 days');

INSERT INTO crm.activity (rooftop_id, customer_id, lead_id, user_id, activity_type, direction, outcome, body, due_at, completed_at, occurred_at) VALUES
  (1, pg_temp.cust('C-010002'), (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010002')), pg_temp.usr('luis.ortega'), 'call',  'outbound', 'appointment set', 'Confirmed CR-V still available; trade is a 2017 Civic.', NULL, NULL, now() - interval '8 days'),
  (1, pg_temp.cust('C-010002'), (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010002')), pg_temp.usr('ana.ruiz'),    'visit', 'inbound',  'test drive',      'Test drove CR-V with co-buyer Ama.', NULL, NULL, now() - interval '2 days'),
  (1, pg_temp.cust('C-010003'), (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010002')), pg_temp.usr('priya.shah'),  'task',  NULL,       NULL,              'Get co-buyer signature on the retail installment contract.', now() + interval '4 hours', NULL, now() - interval '3 hours'),
  (1, pg_temp.cust('C-010009'), (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010009')), pg_temp.usr('luis.ortega'), 'task',  NULL,       NULL,              'Respond to new RAV4 internet lead.', now() - interval '25 minutes', NULL, now() - interval '40 minutes'),
  (1, pg_temp.cust('C-010004'), (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010004')), pg_temp.usr('jordan.park'), 'text',  'outbound', 'replied',         'Sent three payment options for the 2024 Camry.', NULL, NULL, now() - interval '20 hours');

INSERT INTO crm.appointment (rooftop_id, customer_id, appointment_type, lead_id, vehicle_id, assigned_user_id, starts_at, ends_at, status, transport, notes, created_by) VALUES
  (1, pg_temp.cust('C-010004'), 'test_drive', (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010004')), pg_temp.veh('4T1G11AK8RU889034'), pg_temp.usr('jordan.park'), date_trunc('day', now()) + interval '1 day 17 hours', date_trunc('day', now()) + interval '1 day 18 hours', 'confirmed', NULL, 'Bring proof of insurance.', pg_temp.usr('jordan.park')),
  (1, pg_temp.cust('C-010007'), 'service',    NULL, pg_temp.veh('5TDJZRFH3KS620118'), pg_temp.usr('tom.becker'), now() - interval '6 days', now() - interval '6 days' + interval '2 hours', 'completed', 'waiter', '60k service', pg_temp.usr('tom.becker')),
  (1, pg_temp.cust('C-010008'), 'service',    NULL, pg_temp.veh('4T1C11AK1LU912345'), pg_temp.usr('tom.becker'), date_trunc('day', now()) + interval '8 hours', NULL, 'arrived', 'drop_off', 'Check engine light', pg_temp.usr('luis.ortega'));

-- =============================================================================
-- People on payroll
-- =============================================================================
INSERT INTO hr.employee (rooftop_id, user_id, employee_number, first_name, last_name, department_id, job_title, pay_type, hourly_rate, annual_salary, flat_rate, draw_amount, pay_frequency, hire_date)
SELECT 1, u.id, x.num, u.first_name, u.last_name,
       (SELECT id FROM core.department WHERE rooftop_id = 1 AND code = x.dept), x.title, x.pay_type, x.hourly, x.salary, x.flat, x.draw, 'semi_monthly', x.hired::date
  FROM (VALUES
    ('elena.vargas', 'E1001', 'ADMIN',      'General Manager',     'salary_plus_commission', NULL::numeric, 140000::numeric, NULL::numeric, NULL::numeric, '2016-03-01'),
    ('marcus.hill',  'E1002', 'USED',       'Sales Manager',       'salary_plus_commission', NULL, 72000, NULL, NULL, '2018-07-16'),
    ('jordan.park',  'E1003', 'NEW',        'Sales Consultant',    'draw_against_commission', NULL, NULL, NULL, 1500, '2022-01-10'),
    ('ana.ruiz',     'E1004', 'USED',       'Sales Consultant',    'draw_against_commission', NULL, NULL, NULL, 1500, '2021-05-03'),
    ('derek.cole',   'E1005', 'USED',       'Sales Consultant',    'draw_against_commission', NULL, NULL, NULL, 1500, '2023-09-18'),
    ('priya.shah',   'E1006', 'FI',         'F&I Manager',         'commission', NULL, NULL, NULL, NULL, '2019-02-11'),
    ('luis.ortega',  'E1007', 'BDC',        'BDC Representative',  'hourly', 19.50, NULL, NULL, NULL, '2024-04-01'),
    ('tom.becker',   'E1008', 'SERVICE',    'Service Advisor',     'salary_plus_commission', NULL, 42000, NULL, NULL, '2017-10-02'),
    ('chris.nguyen', 'E1009', 'SERVICE',    'Master Technician',   'flat_rate', NULL, NULL, 38.00, NULL, '2015-06-22'),
    ('rachel.kim',   'E1010', 'ACCOUNTING', 'Controller',          'salary', NULL, 98000, NULL, NULL, '2019-11-04'),
    ('sam.patel',    'E1011', 'PARTS',      'Parts Counter',       'hourly', 22.00, NULL, NULL, NULL, '2020-08-17')
  ) x(u, num, dept, title, pay_type, hourly, salary, flat, draw, hired)
  JOIN core.app_user u ON u.email = x.u || '@lonestarauto.example';

INSERT INTO hr.employee (rooftop_id, user_id, employee_number, first_name, last_name, department_id, job_title, pay_type, hourly_rate, pay_frequency, hire_date)
VALUES (1, NULL, 'E1012', 'Jamal', 'Harris', (SELECT id FROM core.department WHERE rooftop_id = 1 AND code = 'SERVICE'), 'Lube Technician', 'hourly', 18.00, 'semi_monthly', '2025-02-03');

INSERT INTO hr.pay_plan (rooftop_id, name, plan_role, rules, effective_from) VALUES
  (1, 'Sales Consultant 2026', 'salesperson', '{"basis":"front_gross","tiers":[{"from":0,"to":1500,"pct":20},{"from":1500,"pct":25}],"mini":150,"per_unit_bonus":[{"units":12,"amount":500},{"units":18,"amount":1000}]}', '2026-01-01'),
  (1, 'F&I Manager 2026',      'fi_manager',  '{"basis":"back_gross","tiers":[{"from":0,"pct":15}],"penetration_bonus":{"service_contract_pct":50,"amount":750}}', '2026-01-01'),
  (1, 'Sales Manager 2026',    'sales_manager','{"basis":"department_net","tiers":[{"from":0,"pct":4}]}', '2026-01-01'),
  (1, 'Technician Flat Rate',  'technician',  '{"basis":"flag_hours","rate_from_employee":true,"efficiency_bonus":{"over_pct":120,"amount_per_hour":2}}', '2026-01-01');

INSERT INTO hr.employee_pay_plan (employee_id, pay_plan_id, effective_from)
SELECT pg_temp.emp(x.u), (SELECT id FROM hr.pay_plan WHERE name = x.p), '2026-01-01'
  FROM (VALUES ('jordan.park','Sales Consultant 2026'), ('ana.ruiz','Sales Consultant 2026'), ('derek.cole','Sales Consultant 2026'),
               ('priya.shah','F&I Manager 2026'), ('marcus.hill','Sales Manager 2026'), ('chris.nguyen','Technician Flat Rate')) x(u, p);

-- =============================================================================
-- F&I products
-- =============================================================================
INSERT INTO sales.fi_product (rooftop_id, provider_id, product_type, name, default_cost, default_price, max_price, is_taxable) VALUES
  (1, pg_temp.vendor('Patriot Vehicle Protection'), 'service_contract', 'Patriot Platinum Vehicle Service Contract', 900, 2195, 3495, false),
  (1, pg_temp.vendor('Patriot Vehicle Protection'), 'gap',              'Patriot GAP Protection',                    250,  795, 995, false),
  (1, pg_temp.vendor('Patriot Vehicle Protection'), 'tire_wheel',       'Patriot Tire & Wheel',                      180,  599, 899, false),
  (1, pg_temp.vendor('Patriot Vehicle Protection'), 'appearance',       'Patriot Appearance Protection',             120,  499, 799, false),
  (1, pg_temp.vendor('Patriot Vehicle Protection'), 'key_replacement',  'Patriot Key Replacement',                    60,  299, 399, false);

-- =============================================================================
-- Deals
-- =============================================================================
INSERT INTO sales.deal (rooftop_id, deal_number, deal_type, stage, inventory_unit_id, buyer_id, co_buyer_id, lead_id, salesperson_id, sales_manager_id, fi_manager_id,
                        selling_price, cash_down, tax_rate, lender_id, term_months, apr, buy_rate, finance_reserve, contract_date, created_at)
VALUES
  -- Funded: Maria Delgado, 2025 Tacoma TRD Sport
  (1, 'D-24118', 'finance', 'desking', pg_temp.unit('T25-0402'), pg_temp.cust('C-010001'), NULL,
     (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010001')), pg_temp.usr('jordan.park'), pg_temp.usr('marcus.hill'), pg_temp.usr('priya.shah'),
     41200, 3000, 0.0625, pg_temp.lender('TFS'), 60, 5.990, 4.990, 412.00, current_date - 9, now() - interval '10 days'),
  -- In F&I: Kevin Osei (co-buyer Ama Osei), 2021 CR-V EX-L, trading a 2017 Civic
  (1, 'D-24121', 'finance', 'desking', pg_temp.unit('U21-1142'), pg_temp.cust('C-010002'), pg_temp.cust('C-010003'),
     (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010002')), pg_temp.usr('ana.ruiz'), pg_temp.usr('marcus.hill'), pg_temp.usr('priya.shah'),
     26450, 0, 0.0625, pg_temp.lender('TFS'), 72, 6.490, 5.490, 0, NULL, now() - interval '2 days'),
  -- Desking: Linh Tran, 2024 Camry SE
  (1, 'D-24124', 'finance', 'desking', pg_temp.unit('U24-0311'), pg_temp.cust('C-010004'), NULL,
     (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010004')), pg_temp.usr('jordan.park'), pg_temp.usr('marcus.hill'), NULL,
     24950, 2000, 0.0625, NULL, 72, 7.490, NULL, 0, NULL, now() - interval '20 hours'),
  -- Contracting, contract rejected: Sam Whitaker, 2023 F-150 XLT
  (1, 'D-24127', 'finance', 'desking', pg_temp.unit('U23-0987'), pg_temp.cust('C-010005'), NULL,
     (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010005')), pg_temp.usr('derek.cole'), pg_temp.usr('marcus.hill'), pg_temp.usr('priya.shah'),
     41780, 5000, 0.0625, pg_temp.lender('COAF'), 72, 8.990, 7.990, 298.00, current_date - 3, now() - interval '5 days'),
  -- Delivered cash deal: Grace Holloway, 2022 Equinox LT
  (1, 'D-24110', 'cash', 'desking', pg_temp.unit('U22-1201'), pg_temp.cust('C-010006'), NULL,
     (SELECT id FROM crm.lead WHERE customer_id = pg_temp.cust('C-010006')), pg_temp.usr('derek.cole'), pg_temp.usr('marcus.hill'), pg_temp.usr('priya.shah'),
     22995, 0, 0.0625, NULL, NULL, NULL, NULL, 0, current_date - 2, now() - interval '3 days');

-- Fees (doc fee + Texas title/registration/inspection)
INSERT INTO sales.deal_fee (deal_id, fee_type, description, amount, is_taxable)
SELECT d.id, f.fee_type, f.descr, f.amount, false
  FROM sales.deal d
 CROSS JOIN (VALUES ('doc','Documentary fee',150.00), ('title','Title application',33.00),
                    ('registration','Registration and county road/bridge',51.75), ('inspection','State inspection',7.50)) f(fee_type, descr, amount)
 WHERE d.deal_number IN ('D-24118','D-24121','D-24124','D-24127','D-24110');

INSERT INTO sales.deal_trade (deal_id, vehicle_id, odometer, allowance, acv, payoff_amount, payoff_lender, payoff_good_through, appraised_by, appraised_at)
VALUES (pg_temp.deal('D-24121'), pg_temp.veh('2HGFC2F5XHH512233'), 88412, 9400, 9400, 6210, 'Honda Financial Services', current_date + 8, pg_temp.usr('marcus.hill'), now() - interval '2 days');

INSERT INTO sales.deal_rebate (deal_id, program_code, description, amount, rebate_type, is_taxable)
VALUES (pg_temp.deal('D-24118'), 'TMS-TAC-1225', 'Toyota Tacoma Customer Cash', 500, 'customer_cash', true);

INSERT INTO sales.deal_addon (deal_id, description, cost, price, is_taxable) VALUES
  (pg_temp.deal('D-24118'), 'All-weather floor liners', 95, 245, true);

INSERT INTO sales.deal_quote (deal_id, term_months, apr, cash_down, amount_financed, payment_amount, is_selected, created_by)
SELECT pg_temp.deal('D-24124'), q.term, 7.490, q.down, 0, 0, q.sel, pg_temp.usr('jordan.park')
  FROM (VALUES (60, 2000, false), (72, 2000, true), (72, 4000, false)) q(term, down, sel);

INSERT INTO sales.credit_application (deal_id, customer_id, applicant_role, ssn_encrypted, ssn_last4, housing_status, monthly_housing_payment, employer_name, job_title, employment_months, gross_monthly_income, consent_at, credit_score, credit_pulled_at) VALUES
  (pg_temp.deal('D-24118'), pg_temp.cust('C-010001'), 'buyer',    NULL, '4471', 'own',  1850, 'Austin Independent School District', 'Teacher',            94, 6400,  now() - interval '10 days', 742, now() - interval '10 days'),
  (pg_temp.deal('D-24121'), pg_temp.cust('C-010002'), 'buyer',    NULL, '2208', 'rent', 1625, 'Dell Technologies',                  'Support Engineer',   31, 5900,  now() - interval '2 days',  688, now() - interval '2 days'),
  (pg_temp.deal('D-24121'), pg_temp.cust('C-010003'), 'co_buyer', NULL, '9134', 'rent', 0,    'St. David''s Medical Center',        'Registered Nurse',   22, 6800,  now() - interval '2 days',  731, now() - interval '2 days'),
  (pg_temp.deal('D-24127'), pg_temp.cust('C-010005'), 'buyer',    NULL, '6620', 'own',  2100, 'Sweeney Electrical Contractors',     'Foreman',           140, 7300,  now() - interval '5 days',  655, now() - interval '5 days');

INSERT INTO sales.lender_submission (deal_id, lender_id, submitted_at, submitted_by, decision, decision_at, approved_amount, buy_rate, max_term_months, stipulations, external_reference, contract_status, contract_rejection_reason) VALUES
  (pg_temp.deal('D-24118'), pg_temp.lender('TFS'),  now() - interval '10 days', pg_temp.usr('priya.shah'), 'approved',    now() - interval '10 days' + interval '8 minutes', 42000, 4.990, 72, '{}', 'R1-77810231', 'funded', NULL),
  (pg_temp.deal('D-24121'), pg_temp.lender('TFS'),  now() - interval '2 days',  pg_temp.usr('priya.shah'), 'conditioned', now() - interval '2 days' + interval '14 minutes', 26500, 5.490, 72, '{"Proof of income (buyer)","Co-buyer signature on contract"}', 'R1-77811904', 'not_sent', NULL),
  (pg_temp.deal('D-24121'), pg_temp.lender('ALLY'), now() - interval '2 days',  pg_temp.usr('priya.shah'), 'countered',   now() - interval '2 days' + interval '31 minutes', 24000, 6.240, 66, '{"Max advance $24,000"}', 'R1-77811905', NULL, NULL),
  (pg_temp.deal('D-24127'), pg_temp.lender('COAF'), now() - interval '5 days',  pg_temp.usr('priya.shah'), 'approved',    now() - interval '5 days' + interval '20 minutes', 38000, 7.990, 72, '{"Proof of residence"}', 'R1-77812655', 'rejected', 'Odometer disclosure statement not signed by buyer');

INSERT INTO sales.deal_fi_product (deal_id, fi_product_id, term_months, term_miles, deductible, cost, price, contract_number, status) VALUES
  (pg_temp.deal('D-24118'), (SELECT id FROM sales.fi_product WHERE product_type = 'service_contract'), 84, 100000, 100, 900, 2195, 'PVP-SC-4418201', 'sold'),
  (pg_temp.deal('D-24118'), (SELECT id FROM sales.fi_product WHERE product_type = 'gap'),              60, NULL,   NULL, 250, 795,  'PVP-GP-4418202', 'sold'),
  (pg_temp.deal('D-24118'), (SELECT id FROM sales.fi_product WHERE product_type = 'tire_wheel'),       60, NULL,   NULL, 180, 599,  NULL,             'declined'),
  (pg_temp.deal('D-24121'), (SELECT id FROM sales.fi_product WHERE product_type = 'service_contract'), 60, 75000,  100, 900, 2195, NULL,             'quoted'),
  (pg_temp.deal('D-24121'), (SELECT id FROM sales.fi_product WHERE product_type = 'gap'),              72, NULL,   NULL, 250, 795,  NULL,             'quoted'),
  (pg_temp.deal('D-24127'), (SELECT id FROM sales.fi_product WHERE product_type = 'service_contract'), 72, 100000, 100, 1100, 2495, 'PVP-SC-4418377', 'sold');

INSERT INTO sales.deal_document (deal_id, doc_type, status, required_by_lender_id, signed_at, notes) VALUES
  (pg_temp.deal('D-24121'), 'buyers_order',                'signed',   NULL,                 now() - interval '1 day', NULL),
  (pg_temp.deal('D-24121'), 'retail_installment_contract', 'generated', pg_temp.lender('TFS'), NULL, NULL),
  (pg_temp.deal('D-24121'), 'co_buyer_signature',          'required', pg_temp.lender('TFS'), NULL, 'Lender requires a co-buyer signature. Add it before resubmitting the contract.'),
  (pg_temp.deal('D-24121'), 'proof_of_income',             'received', pg_temp.lender('TFS'), NULL, 'Two recent pay stubs'),
  (pg_temp.deal('D-24127'), 'odometer_statement',          'rejected', pg_temp.lender('COAF'), NULL, 'Buyer signature missing'),
  (pg_temp.deal('D-24127'), 'proof_of_residence',          'received', pg_temp.lender('COAF'), NULL, 'Utility bill'),
  (pg_temp.deal('D-24118'), 'retail_installment_contract', 'signed',   pg_temp.lender('TFS'), now() - interval '9 days', NULL);

INSERT INTO sales.we_owe (deal_id, description, cost, due_on, completed_at) VALUES
  (pg_temp.deal('D-24118'), 'Second key fob', 0, current_date - 2, now() - interval '3 days');

-- Tax from the jurisdiction, then payment from the amount financed
UPDATE sales.deal SET dealer_discount = 150 WHERE deal_number = 'D-24118';  -- matched the add-on profit to keep front gross at $3,120
UPDATE sales.deal SET tax_amount = sales.calc_vehicle_tax(id);
UPDATE sales.deal d SET payment_amount = sales.calc_payment(s.amount_financed, d.apr, d.term_months)
  FROM sales.v_deal_summary s WHERE s.deal_id = d.id AND d.deal_type IN ('finance','lease');
UPDATE sales.deal_quote q SET
  amount_financed = s.amount_financed + d.cash_down - q.cash_down,
  payment_amount  = sales.calc_payment(s.amount_financed + d.cash_down - q.cash_down, q.apr, q.term_months)
  FROM sales.v_deal_summary s JOIN sales.deal d ON d.id = s.deal_id
 WHERE q.deal_id = d.id;

-- Move deals to their stages (the trigger updates each vehicle's status)
UPDATE sales.deal SET stage = 'fi' WHERE deal_number = 'D-24121';
UPDATE sales.deal SET stage = 'contracting' WHERE deal_number = 'D-24127';
UPDATE sales.deal SET stage = 'contracting' WHERE deal_number = 'D-24118';
UPDATE sales.deal d SET stage = 'funded', funded_at = now() - interval '5 days', funded_amount = s.amount_financed,
                        first_payment_on = current_date + 36, booked_at = now() - interval '8 days'
  FROM sales.v_deal_summary s WHERE s.deal_id = d.id AND d.deal_number = 'D-24118';
UPDATE sales.deal SET stage = 'delivered', delivered_at = now() - interval '2 days', booked_at = now() - interval '2 days'
 WHERE deal_number = 'D-24110';

-- The Equinox was sold to Grace; flag her as its owner
INSERT INTO crm.customer_vehicle (customer_id, vehicle_id, owned_from, purchased_here, last_odometer)
VALUES (pg_temp.cust('C-010006'), pg_temp.veh('3GNAXKEV7NL230981'), current_date - 2, true, 33904),
       (pg_temp.cust('C-010001'), pg_temp.veh('3TYKD5HN6ST004112'), current_date - 9, true, 14);

-- =============================================================================
-- Parts
-- =============================================================================
INSERT INTO parts.part (rooftop_id, manufacturer, part_number, description, source_code, bin_location, min_qty, max_qty, unit_cost, list_price, is_taxable) VALUES
  (1, 'TOY', '04152-YZZA1',    'Oil filter element',                 '10', 'A-01-03', 20, 60, 0, 11.95, true),
  (1, 'TOY', '00279-0WQTE-01', 'ToyotaCare 0W-20 synthetic oil, 1 qt', '10', 'B-02-01', 48, 144, 0, 10.95, true),
  (1, 'TOY', '04465-0E070',    'Front disc brake pad set',            '12', 'C-04-07', 2, 6, 0, 109.95, true),
  (1, 'TOY', '43512-0E040',    'Front brake rotor',                   '12', 'C-05-02', 2, 6, 0, 148.50, true),
  (1, 'TOY', '87139-0E040',    'Cabin air filter',                    '10', 'A-03-11', 6, 20, 0, 32.95, true),
  (1, 'TOY', '85222-0E120',    'Wiper blade, 26 in',                  '10', 'A-06-02', 4, 12, 0, 29.95, true),
  (1, 'TOY', '89467-06240',    'Air/fuel ratio sensor',               '30', 'D-01-09', 0, 2, 0, 289.00, true);

INSERT INTO parts.purchase_order (rooftop_id, po_number, vendor_id, order_type, status, ordered_at, expected_on, created_by) VALUES
  (1, 'PO-01041', pg_temp.vendor('Toyota Motor Sales — Parts'), 'stock',     'received',  now() - interval '12 days', current_date - 10, pg_temp.usr('sam.patel')),
  (1, 'PO-01042', pg_temp.vendor('Toyota Motor Sales — Parts'), 'emergency', 'submitted', now() - interval '3 hours',  current_date + 1,  pg_temp.usr('sam.patel'));

INSERT INTO parts.purchase_order_line (purchase_order_id, part_id, qty_ordered, qty_received, unit_cost)
SELECT (SELECT id FROM parts.purchase_order WHERE po_number = 'PO-01041'), pg_temp.part(x.pn), x.q, x.q, x.c
  FROM (VALUES ('04152-YZZA1', 40, 6.10), ('00279-0WQTE-01', 96, 6.50), ('04465-0E070', 4, 58.00),
               ('43512-0E040', 4, 79.00), ('87139-0E040', 12, 14.00), ('85222-0E120', 8, 12.40)) x(pn, q, c);
INSERT INTO parts.purchase_order_line (purchase_order_id, part_id, qty_ordered, qty_received, unit_cost, special_order_customer_id)
VALUES ((SELECT id FROM parts.purchase_order WHERE po_number = 'PO-01042'), pg_temp.part('89467-06240'), 1, 0, 172.00, pg_temp.cust('C-010008'));
UPDATE parts.part SET qty_on_order = 1 WHERE part_number = '89467-06240';

-- Receive PO-01041 into stock (trigger sets qty_on_hand and average cost)
INSERT INTO parts.stock_movement (part_id, movement_type, quantity, unit_cost, reference_type, reference_id, user_id, occurred_at)
SELECT l.part_id, 'receipt', l.qty_received, l.unit_cost, 'po_line', l.id, pg_temp.usr('sam.patel'), now() - interval '10 days'
  FROM parts.purchase_order_line l JOIN parts.purchase_order p ON p.id = l.purchase_order_id WHERE p.po_number = 'PO-01041';

-- Over-the-counter sale
INSERT INTO parts.counter_ticket (rooftop_id, ticket_number, customer_id, sale_type, counter_person_id, status, tax_amount, closed_at)
VALUES (1, 'CT-00311', pg_temp.cust('C-010010'), 'retail', pg_temp.usr('sam.patel'), 'closed', round(2 * 29.95 * 0.0825, 2), now() - interval '1 day');
INSERT INTO parts.counter_ticket_line (counter_ticket_id, part_id, quantity, unit_cost, unit_price)
VALUES ((SELECT id FROM parts.counter_ticket WHERE ticket_number = 'CT-00311'), pg_temp.part('85222-0E120'), 2, 12.40, 29.95);
INSERT INTO parts.stock_movement (part_id, movement_type, quantity, unit_cost, reference_type, reference_id, user_id, occurred_at)
SELECT l.part_id, 'counter_sale', -l.quantity, l.unit_cost, 'counter_line', l.id, pg_temp.usr('sam.patel'), now() - interval '1 day'
  FROM parts.counter_ticket_line l JOIN parts.counter_ticket t ON t.id = l.counter_ticket_id WHERE t.ticket_number = 'CT-00311';

-- =============================================================================
-- Service
-- =============================================================================
INSERT INTO svc.op_code (rooftop_id, code, description, default_hours, default_pay_type, is_menu_item, menu_price) VALUES
  (1, 'LOF',      'Synthetic oil and filter change',          0.3, 'customer', true,  79.95),
  (1, 'ROTATE',   'Rotate and balance tires',                 0.5, 'customer', true,  39.95),
  (1, 'MPI',      'Multi-point inspection',                   0.2, 'internal', false, NULL),
  (1, 'FBRAKE',   'Replace front brake pads and rotors',      1.6, 'customer', false, NULL),
  (1, 'CABIN',    'Replace cabin air filter',                 0.2, 'customer', true,  64.95),
  (1, 'DIAG',     'Diagnose check engine light',              1.0, 'customer', false, NULL),
  (1, 'UVI',      'Used vehicle inspection and recon',        2.0, 'internal', false, NULL),
  (1, 'AFSENSOR', 'Replace air/fuel ratio sensor (warranty)', 0.9, 'warranty', false, NULL);

INSERT INTO svc.repair_order (rooftop_id, ro_number, ro_type, customer_id, vehicle_id, inventory_unit_id, appointment_id, advisor_id, status, tag_number, odometer_in, odometer_out, promised_at, opened_at, closed_at, labor_rate, shop_supplies, hazmat_fee) VALUES
  -- Closed customer-pay RO: Daniel Brooks, 2019 Highlander
  (1, 'RO-58819', 'customer', pg_temp.cust('C-010007'), pg_temp.veh('5TDJZRFH3KS620118'), NULL,
     (SELECT id FROM crm.appointment WHERE customer_id = pg_temp.cust('C-010007')), pg_temp.usr('tom.becker'),
     'open', 'T-14', 61870, 61872, now() - interval '6 days' + interval '3 hours', now() - interval '6 days', NULL, 165, 18.50, 4.00),
  -- Internal recon RO on the Highlander that just came in
  (1, 'RO-58820', 'internal', NULL, pg_temp.veh('5TDGZRBH1NS214470'), pg_temp.unit('U22-0877'), NULL, pg_temp.usr('tom.becker'),
     'in_progress', 'R-03', 36120, NULL, now() + interval '1 day', now() - interval '20 hours', NULL, 95, 0, 0),
  -- Open RO waiting on a special-order part: Monica Reyes, 2020 Camry
  (1, 'RO-58822', 'customer', pg_temp.cust('C-010008'), pg_temp.veh('4T1C11AK1LU912345'), NULL,
     (SELECT id FROM crm.appointment WHERE customer_id = pg_temp.cust('C-010008')), pg_temp.usr('tom.becker'),
     'waiting_parts', 'T-22', 47220, NULL, now() + interval '1 day', now() - interval '4 hours', NULL, 165, 0, 0);

INSERT INTO svc.ro_job (repair_order_id, line_code, op_code_id, pay_type, complaint, cause, correction, technician_id, status, hours_sold, labor_amount, declined_reason) VALUES
  (pg_temp.ro('RO-58819'), 'A', pg_temp.op('LOF'),    'customer', '60,000-mile service: oil change and tire rotation', 'Scheduled maintenance', 'Changed oil and filter, rotated tires, performed MPI', pg_temp.emp('chris.nguyen'), 'completed', 0.8, 119.90, NULL),
  (pg_temp.ro('RO-58819'), 'B', pg_temp.op('FBRAKE'), 'customer', 'Brakes squeal when stopping', 'Front pads at 2 mm, rotors below spec', 'Replaced front pads and rotors', pg_temp.emp('chris.nguyen'), 'completed', 1.6, 264.00, NULL),
  (pg_temp.ro('RO-58819'), 'C', pg_temp.op('CABIN'),  'customer', 'Recommended: cabin air filter dirty', NULL, NULL, NULL, 'declined', 0, 0, 'Customer will do it next visit'),
  (pg_temp.ro('RO-58820'), 'A', pg_temp.op('UVI'),    'internal', 'Used vehicle inspection for retail', NULL, NULL, pg_temp.emp('chris.nguyen'), 'in_progress', 2.0, 190.00, NULL),
  (pg_temp.ro('RO-58822'), 'A', pg_temp.op('DIAG'),   'customer', 'Check engine light on', 'Code P2195: A/F sensor stuck lean', 'Diagnosed; sensor covered by emissions warranty', pg_temp.emp('chris.nguyen'), 'completed', 1.0, 165.00, NULL),
  (pg_temp.ro('RO-58822'), 'B', pg_temp.op('AFSENSOR'),'warranty','Replace A/F ratio sensor', 'Sensor failed', NULL, pg_temp.emp('chris.nguyen'), 'approved', 0.9, 112.50, NULL);

INSERT INTO svc.tech_time (ro_job_id, technician_id, clock_in, clock_out)
SELECT j.id, pg_temp.emp('chris.nguyen'), t.ci, t.co
  FROM svc.ro_job j JOIN svc.repair_order r ON r.id = j.repair_order_id
  JOIN (VALUES ('RO-58819','A', now() - interval '6 days' + interval '20 minutes', now() - interval '6 days' + interval '58 minutes'),
               ('RO-58819','B', now() - interval '6 days' + interval '1 hour',     now() - interval '6 days' + interval '2 hours 20 minutes'),
               ('RO-58820','A', now() - interval '18 hours',                       NULL),
               ('RO-58822','A', now() - interval '3 hours 40 minutes',             now() - interval '2 hours 50 minutes')) t(ro, line, ci, co)
    ON t.ro = r.ro_number AND t.line = j.line_code;

INSERT INTO svc.ro_part (ro_job_id, part_id, quantity, unit_cost, unit_price, issued_at)
SELECT j.id, pg_temp.part(x.pn), x.q, p.unit_cost, p.list_price, now() - interval '6 days' + interval '30 minutes'
  FROM (VALUES ('A','04152-YZZA1',1), ('A','00279-0WQTE-01',6), ('B','04465-0E070',1), ('B','43512-0E040',2)) x(line, pn, q)
  JOIN svc.ro_job j ON j.repair_order_id = pg_temp.ro('RO-58819') AND j.line_code = x.line
  JOIN parts.part p ON p.id = pg_temp.part(x.pn);
INSERT INTO parts.stock_movement (part_id, movement_type, quantity, unit_cost, reference_type, reference_id, user_id, occurred_at)
SELECT rp.part_id, 'ro_issue', -rp.quantity, rp.unit_cost, 'ro_part', rp.id, pg_temp.usr('sam.patel'), rp.issued_at
  FROM svc.ro_part rp;

INSERT INTO svc.inspection_item (repair_order_id, category, item, result, measurement, notes) VALUES
  (pg_temp.ro('RO-58819'), 'Brakes', 'Front pads',     'needs_now',      '2 mm',  'Replaced on line B'),
  (pg_temp.ro('RO-58819'), 'Brakes', 'Rear pads',      'attention_soon', '4 mm',  'Recheck at next service'),
  (pg_temp.ro('RO-58819'), 'Tires',  'Tread depth LF', 'ok',             '6/32"', NULL),
  (pg_temp.ro('RO-58819'), 'Tires',  'Tread depth RR', 'ok',             '5/32"', NULL),
  (pg_temp.ro('RO-58819'), 'Filters','Cabin filter',   'attention_soon', NULL,    'Declined today'),
  (pg_temp.ro('RO-58819'), 'Fluids', 'Coolant',        'ok',             NULL,    NULL);

INSERT INTO svc.warranty_claim (ro_job_id, claim_type, status, amount_claimed)
SELECT j.id, 'factory', 'draft', 112.50 + 172.00 FROM svc.ro_job j WHERE j.repair_order_id = pg_temp.ro('RO-58822') AND j.line_code = 'B';

UPDATE inv.recon_item SET repair_order_id = pg_temp.ro('RO-58820')
 WHERE inventory_unit_id = pg_temp.unit('U22-0877') AND description = 'Used vehicle inspection';

-- Close RO-58819 with sales tax on parts (labor is not taxed on repairs in Texas)
UPDATE svc.repair_order r SET
  tax_amount = round((t.parts_sale + r.shop_supplies) * 0.0825, 2),
  status = 'closed', closed_at = now() - interval '6 days' + interval '2 hours 40 minutes'
  FROM svc.v_ro_totals t WHERE t.repair_order_id = r.id AND r.ro_number = 'RO-58819';

-- =============================================================================
-- Accounting (Lone Star Toyota)
-- =============================================================================
INSERT INTO acct.journal (rooftop_id, code, name) VALUES
  (1,'SJ','Vehicle sales'), (1,'SVC','Service sales'), (1,'PTS','Parts sales'), (1,'PUR','Purchases'),
  (1,'CR','Cash receipts'), (1,'CD','Cash disbursements'), (1,'PR','Payroll'), (1,'GJ','General journal');

INSERT INTO acct.gl_account (rooftop_id, account_number, name, account_type, normal_balance, is_control, department_id)
SELECT 1, a.num, a.name, a.typ, a.nb, a.ctl, (SELECT id FROM core.department WHERE rooftop_id = 1 AND code = a.dept)
  FROM (VALUES
    ('1000','Cash in bank',                        'asset',         'debit',  false, NULL),
    ('1100','Contracts in transit',                'asset',         'debit',  true,  'FI'),
    ('1200','Accounts receivable — customers',     'asset',         'debit',  true,  NULL),
    ('1210','Warranty claims receivable',          'asset',         'debit',  true,  'SERVICE'),
    ('1220','Manufacturer rebates receivable',     'asset',         'debit',  true,  'NEW'),
    ('1310','Inventory — new vehicles',            'asset',         'debit',  true,  'NEW'),
    ('1320','Inventory — used vehicles',           'asset',         'debit',  true,  'USED'),
    ('1330','Inventory — parts',                   'asset',         'debit',  false, 'PARTS'),
    ('2010','Floorplan notes payable',             'liability',     'credit', true,  NULL),
    ('2100','Accounts payable',                    'liability',     'credit', true,  NULL),
    ('2400','Trade-in payoffs payable',            'liability',     'credit', true,  'USED'),
    ('2520','F&I products payable',                'liability',     'credit', true,  'FI'),
    ('2700','Sales tax payable',                   'liability',     'credit', false, NULL),
    ('2710','Title and registration fees payable', 'liability',     'credit', false, NULL),
    ('3000','Owner''s equity',                     'equity',        'credit', false, NULL),
    ('4010','Sales — new vehicles',                'revenue',       'credit', false, 'NEW'),
    ('4020','Sales — used vehicles',               'revenue',       'credit', false, 'USED'),
    ('4030','Sales — accessories and add-ons',     'revenue',       'credit', false, 'NEW'),
    ('4510','F&I product income',                  'revenue',       'credit', false, 'FI'),
    ('4520','Finance reserve income',              'revenue',       'credit', false, 'FI'),
    ('4900','Documentary fee income',              'revenue',       'credit', false, NULL),
    ('4610','Service labor — customer pay',        'revenue',       'credit', false, 'SERVICE'),
    ('4620','Service labor — warranty',            'revenue',       'credit', false, 'SERVICE'),
    ('4630','Service — shop supplies and fees',    'revenue',       'credit', false, 'SERVICE'),
    ('4710','Parts sales — service',               'revenue',       'credit', false, 'PARTS'),
    ('4720','Parts sales — counter',               'revenue',       'credit', false, 'PARTS'),
    ('6010','Cost of sales — new vehicles',        'cost_of_sales', 'debit',  false, 'NEW'),
    ('6020','Cost of sales — used vehicles',       'cost_of_sales', 'debit',  false, 'USED'),
    ('6030','Cost of sales — accessories',         'cost_of_sales', 'debit',  false, 'NEW'),
    ('6510','Cost of F&I products',                'cost_of_sales', 'debit',  false, 'FI'),
    ('6710','Cost of parts sold',                  'cost_of_sales', 'debit',  false, 'PARTS'),
    ('7000','Sales commissions',                   'expense',       'debit',  false, NULL)
  ) a(num, name, typ, nb, ctl, dept);

-- Post entries. Each helper call creates one balanced journal entry.
CREATE FUNCTION pg_temp.post(p_journal text, p_date date, p_desc text, p_src text, p_src_id bigint, p_lines jsonb)
RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE v_id bigint; l jsonb;
BEGIN
  INSERT INTO acct.journal_entry (rooftop_id, journal_id, entry_number, posting_date, description, source_type, source_id, posted_by)
  VALUES (1, (SELECT id FROM acct.journal WHERE rooftop_id = 1 AND code = p_journal), core.next_document_number(1, 'JE'),
          p_date, p_desc, p_src, p_src_id, (SELECT id FROM core.app_user WHERE email = 'rachel.kim@lonestarauto.example'))
  RETURNING id INTO v_id;
  FOR l IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    IF coalesce((l->>'amt')::numeric, 0) <> 0 THEN
      INSERT INTO acct.journal_line (journal_entry_id, gl_account_id, control_number, debit, credit, memo)
      VALUES (v_id, pg_temp.acct(l->>'acct'), l->>'ctl',
              CASE WHEN (l->>'amt')::numeric > 0 THEN (l->>'amt')::numeric ELSE 0 END,
              CASE WHEN (l->>'amt')::numeric < 0 THEN -(l->>'amt')::numeric ELSE 0 END,
              l->>'memo');
    END IF;
  END LOOP;
  RETURN v_id;
END $$;

-- Opening equity
SELECT pg_temp.post('GJ', date_trunc('month', current_date - interval '2 month')::date, 'Opening capital', 'manual', NULL,
  '[{"acct":"1000","amt":750000},{"acct":"3000","amt":-750000}]');

-- Vehicle purchases (inventory in, floorplan or cash out)
DO $$
DECLARE u record;
BEGIN
  FOR u IN SELECT iu.*, v.make FROM inv.inventory_unit iu JOIN inv.vehicle v ON v.id = iu.vehicle_id WHERE iu.rooftop_id = 1 ORDER BY iu.acquired_on LOOP
    PERFORM pg_temp.post('PUR', u.acquired_on, 'Purchase ' || u.stock_number, 'manual', u.id,
      jsonb_build_array(
        jsonb_build_object('acct', CASE WHEN u.condition = 'new' THEN '1310' ELSE '1320' END, 'ctl', u.stock_number, 'amt', u.acquisition_cost),
        jsonb_build_object('acct', '2010', 'ctl', u.stock_number, 'amt', -coalesce(u.floorplan_amount, 0)),
        jsonb_build_object('acct', '1000', 'amt', -(u.acquisition_cost - coalesce(u.floorplan_amount, 0)))));
  END LOOP;
  -- Completed recon capitalised into used inventory
  FOR u IN SELECT r.*, iu.stock_number, iu.condition FROM inv.recon_item r JOIN inv.inventory_unit iu ON iu.id = r.inventory_unit_id
            WHERE r.status = 'done' AND r.actual_cost > 0 LOOP
    PERFORM pg_temp.post('GJ', u.completed_on, 'Recon ' || u.stock_number || ': ' || u.description, 'manual', u.id,
      jsonb_build_array(
        jsonb_build_object('acct', CASE WHEN u.condition = 'new' THEN '1310' ELSE '1320' END, 'ctl', u.stock_number, 'amt', u.actual_cost),
        jsonb_build_object('acct', '1000', 'amt', -u.actual_cost)));
  END LOOP;
END $$;

-- Book the funded and delivered deals: sale, cost of sale, funding/receipt, floorplan payoff
DO $$
DECLARE d record; v_fi_price numeric; v_fi_cost numeric; v_addon_price numeric; v_addon_cost numeric; v_rebate numeric;
BEGIN
  FOR d IN SELECT s.*, dl.contract_date, dl.funded_at, dl.finance_reserve, dl.deal_type AS dtype, dl.cash_down AS down,
                  u.stock_number, u.condition, u.floorplan_amount, u.id AS unit_id, dl.id AS did
             FROM sales.v_deal_summary s
             JOIN sales.deal dl ON dl.id = s.deal_id
             JOIN inv.inventory_unit u ON u.id = dl.inventory_unit_id
            WHERE dl.stage IN ('funded','delivered') AND dl.rooftop_id = 1 LOOP
    SELECT coalesce(sum(price),0), coalesce(sum(cost),0) INTO v_fi_price, v_fi_cost FROM sales.deal_fi_product WHERE deal_id = d.did AND status = 'sold';
    SELECT coalesce(sum(price),0), coalesce(sum(cost),0) INTO v_addon_price, v_addon_cost FROM sales.deal_addon WHERE deal_id = d.did;
    SELECT coalesce(sum(amount),0) INTO v_rebate FROM sales.deal_rebate WHERE deal_id = d.did AND rebate_type <> 'dealer_cash';

    PERFORM pg_temp.post('SJ', d.contract_date, 'Deal ' || d.deal_number || ' — sale', 'deal', d.did, jsonb_build_array(
      -- what the customer pays: financed amount (to the lender) or cash
      jsonb_build_object('acct', CASE WHEN d.dtype = 'cash' THEN '1200' ELSE '1100' END, 'ctl', d.deal_number, 'amt', d.amount_financed + CASE WHEN d.dtype = 'cash' THEN d.down ELSE 0 END),
      jsonb_build_object('acct', '1000', 'amt', CASE WHEN d.dtype = 'cash' THEN 0 ELSE d.down END),
      jsonb_build_object('acct', '1220', 'ctl', d.deal_number, 'amt', v_rebate, 'memo', 'Manufacturer rebate due'),
      jsonb_build_object('acct', '1320', 'ctl', 'TRADE-' || d.deal_number, 'amt', d.trade_allowance, 'memo', 'Trade-in taken at allowance'),
      jsonb_build_object('acct', CASE WHEN d.condition = 'new' THEN '4010' ELSE '4020' END, 'amt', -(d.selling_price - d.dealer_discount)),
      jsonb_build_object('acct', '4030', 'amt', -v_addon_price),
      jsonb_build_object('acct', '4900', 'amt', -d.doc_fee),
      jsonb_build_object('acct', '2700', 'amt', -d.tax_amount),
      jsonb_build_object('acct', '2710', 'amt', -d.government_fees),
      jsonb_build_object('acct', '4510', 'amt', -v_fi_price),
      jsonb_build_object('acct', '2400', 'ctl', d.deal_number, 'amt', -d.trade_payoff),
      jsonb_build_object('acct', '6510', 'amt', v_fi_cost),
      jsonb_build_object('acct', '2520', 'ctl', d.deal_number, 'amt', -v_fi_cost)));

    PERFORM pg_temp.post('SJ', d.contract_date, 'Deal ' || d.deal_number || ' — cost of sale', 'deal', d.did, jsonb_build_array(
      jsonb_build_object('acct', CASE WHEN d.condition = 'new' THEN '6010' ELSE '6020' END, 'amt', d.vehicle_cost),
      jsonb_build_object('acct', CASE WHEN d.condition = 'new' THEN '1310' ELSE '1320' END, 'ctl', d.stock_number, 'amt', -d.vehicle_cost),
      jsonb_build_object('acct', '6030', 'amt', v_addon_cost),
      jsonb_build_object('acct', '1000', 'amt', -v_addon_cost)));

    IF d.dtype = 'cash' THEN
      PERFORM pg_temp.post('CR', d.contract_date, 'Deal ' || d.deal_number || ' — customer payment', 'payment', d.did, jsonb_build_array(
        jsonb_build_object('acct', '1000', 'amt', d.amount_financed + d.down),
        jsonb_build_object('acct', '1200', 'ctl', d.deal_number, 'amt', -(d.amount_financed + d.down))));
    ELSIF d.funded_at IS NOT NULL THEN
      PERFORM pg_temp.post('CR', d.funded_at::date, 'Deal ' || d.deal_number || ' — lender funding', 'payment', d.did, jsonb_build_array(
        jsonb_build_object('acct', '1000', 'amt', d.amount_financed + d.finance_reserve),
        jsonb_build_object('acct', '1100', 'ctl', d.deal_number, 'amt', -d.amount_financed),
        jsonb_build_object('acct', '4520', 'amt', -d.finance_reserve)));
    END IF;

    IF coalesce(d.floorplan_amount, 0) > 0 THEN
      PERFORM pg_temp.post('CD', coalesce(d.funded_at::date, d.contract_date), 'Floorplan payoff ' || d.stock_number, 'manual', d.unit_id, jsonb_build_array(
        jsonb_build_object('acct', '2010', 'ctl', d.stock_number, 'amt', d.floorplan_amount),
        jsonb_build_object('acct', '1000', 'amt', -d.floorplan_amount)));
      UPDATE inv.inventory_unit SET floorplan_paid_on = coalesce(d.funded_at::date, d.contract_date) WHERE id = d.unit_id;
    END IF;
  END LOOP;
END $$;

-- Receipts for the funded deal and the cash deal
INSERT INTO acct.receipt (rooftop_id, receipt_number, payer_type, customer_id, lender_id, applies_to_type, applies_to_id, method, amount, reference, received_at, received_by, journal_entry_id)
SELECT 1, core.next_document_number(1, 'RECEIPT'), 'lender', NULL, d.lender_id, 'deal', d.id, 'ach', d.funded_amount + d.finance_reserve, 'TFS ACH 88120455', d.funded_at, pg_temp.usr('rachel.kim'),
       (SELECT id FROM acct.journal_entry WHERE source_type = 'payment' AND source_id = d.id)
  FROM sales.deal d WHERE d.deal_number = 'D-24118';
INSERT INTO acct.receipt (rooftop_id, receipt_number, payer_type, customer_id, applies_to_type, applies_to_id, method, amount, reference, received_at, received_by, journal_entry_id)
SELECT 1, core.next_document_number(1, 'RECEIPT'), 'customer', d.buyer_id, 'deal', d.id, 'check', s.amount_financed, 'Cashier''s check 004471', d.delivered_at, pg_temp.usr('rachel.kim'),
       (SELECT id FROM acct.journal_entry WHERE source_type = 'payment' AND source_id = d.id)
  FROM sales.deal d JOIN sales.v_deal_summary s ON s.deal_id = d.id WHERE d.deal_number = 'D-24110';

-- Parts purchase PO-01041 (received on account)
INSERT INTO acct.vendor_invoice (rooftop_id, vendor_id, invoice_number, invoice_date, due_date, amount, status, purchase_order_id)
SELECT 1, p.vendor_id, 'TMS-INV-77104', current_date - 10, current_date + 20, sum(l.qty_received * l.unit_cost), 'approved', p.id
  FROM parts.purchase_order p JOIN parts.purchase_order_line l ON l.purchase_order_id = p.id WHERE p.po_number = 'PO-01041' GROUP BY p.id;
UPDATE acct.vendor_invoice vi SET journal_entry_id = pg_temp.post('PUR', current_date - 10, 'Parts receipt PO-01041', 'vendor_invoice', vi.id,
  jsonb_build_array(jsonb_build_object('acct','1330','amt', vi.amount),
                    jsonb_build_object('acct','2100','ctl','TMS-44821','amt', -vi.amount)))
 WHERE invoice_number = 'TMS-INV-77104';

-- Close RO-58819 to accounting and collect payment
DO $$
DECLARE t record; v_cust text;
BEGIN
  SELECT * INTO t FROM svc.v_ro_totals WHERE ro_number = 'RO-58819';
  SELECT c.customer_number INTO v_cust FROM svc.repair_order r JOIN crm.customer c ON c.id = r.customer_id WHERE r.ro_number = 'RO-58819';
  PERFORM pg_temp.post('SVC', (current_date - 6), 'RO-58819 closed', 'repair_order', pg_temp.ro('RO-58819'), jsonb_build_array(
    jsonb_build_object('acct','1200','ctl', v_cust, 'amt', t.ro_total),
    jsonb_build_object('acct','4610','amt', -t.customer_labor),
    jsonb_build_object('acct','4710','amt', -t.parts_sale),
    jsonb_build_object('acct','4630','amt', -t.fees),
    jsonb_build_object('acct','2700','amt', -t.tax_amount),
    jsonb_build_object('acct','6710','amt', t.parts_cost),
    jsonb_build_object('acct','1330','amt', -t.parts_cost)));
  PERFORM pg_temp.post('CR', (current_date - 6), 'RO-58819 customer payment', 'payment', pg_temp.ro('RO-58819'), jsonb_build_array(
    jsonb_build_object('acct','1000','amt', t.ro_total),
    jsonb_build_object('acct','1200','ctl', v_cust, 'amt', -t.ro_total)));
  INSERT INTO acct.receipt (rooftop_id, receipt_number, payer_type, customer_id, applies_to_type, applies_to_id, method, amount, reference, received_at, received_by, journal_entry_id)
  VALUES (1, core.next_document_number(1, 'RECEIPT'), 'customer', pg_temp.cust('C-010007'), 'repair_order', pg_temp.ro('RO-58819'), 'card', t.ro_total, 'Visa ••4417',
          now() - interval '6 days' + interval '3 hours', pg_temp.usr('tom.becker'),
          (SELECT max(id) FROM acct.journal_entry WHERE source_type = 'payment' AND source_id = pg_temp.ro('RO-58819')));
END $$;

-- Counter ticket CT-00311
DO $$
DECLARE v_sale numeric; v_cost numeric; v_tax numeric;
BEGIN
  SELECT sum(l.quantity * l.unit_price), sum(l.quantity * l.unit_cost), max(t.tax_amount) INTO v_sale, v_cost, v_tax
    FROM parts.counter_ticket t JOIN parts.counter_ticket_line l ON l.counter_ticket_id = t.id WHERE t.ticket_number = 'CT-00311';
  PERFORM pg_temp.post('PTS', current_date - 1, 'Counter ticket CT-00311', 'counter_ticket', (SELECT id FROM parts.counter_ticket WHERE ticket_number = 'CT-00311'),
    jsonb_build_array(jsonb_build_object('acct','1000','amt', v_sale + v_tax),
                      jsonb_build_object('acct','4720','amt', -v_sale),
                      jsonb_build_object('acct','2700','amt', -v_tax),
                      jsonb_build_object('acct','6710','amt', v_cost),
                      jsonb_build_object('acct','1330','amt', -v_cost)));
END $$;

-- Month-end periods: last-but-one month closed (postings into it are now rejected)
INSERT INTO acct.accounting_period (rooftop_id, period_start, period_end, closed_at, closed_by) VALUES
  (1, date_trunc('month', current_date - interval '2 month')::date, (date_trunc('month', current_date - interval '1 month') - interval '1 day')::date, now() - interval '25 days', pg_temp.usr('rachel.kim')),
  (1, date_trunc('month', current_date - interval '1 month')::date, (date_trunc('month', current_date) - interval '1 day')::date, NULL, NULL),
  (1, date_trunc('month', current_date)::date, (date_trunc('month', current_date + interval '1 month') - interval '1 day')::date, NULL, NULL);

-- =============================================================================
-- Commissions and payroll (current semi-monthly period, still in draft)
-- =============================================================================
INSERT INTO hr.payroll_run (rooftop_id, period_start, period_end, pay_date, status)
VALUES (1,
        CASE WHEN extract(day FROM current_date) <= 15 THEN date_trunc('month', current_date)::date ELSE (date_trunc('month', current_date) + interval '15 days')::date END,
        CASE WHEN extract(day FROM current_date) <= 15 THEN (date_trunc('month', current_date) + interval '14 days')::date ELSE (date_trunc('month', current_date + interval '1 month') - interval '1 day')::date END,
        CASE WHEN extract(day FROM current_date) <= 15 THEN (date_trunc('month', current_date) + interval '19 days')::date ELSE (date_trunc('month', current_date + interval '1 month') + interval '4 days')::date END,
        'draft');

-- Salesperson: 20% of the first $1,500 front gross + 25% above. F&I: 15% of back gross.
INSERT INTO hr.deal_commission (deal_id, employee_id, commission_role, split_percent, gross_basis, amount, payroll_run_id)
SELECT d.id, e.id, 'salesperson', 100, s.front_gross,
       greatest(150, round(least(s.front_gross, 1500) * 0.20 + greatest(s.front_gross - 1500, 0) * 0.25, 2)),
       (SELECT id FROM hr.payroll_run WHERE rooftop_id = 1 AND status = 'draft')
  FROM sales.deal d JOIN sales.v_deal_summary s ON s.deal_id = d.id
  JOIN hr.employee e ON e.user_id = d.salesperson_id
 WHERE d.stage IN ('funded','delivered')
UNION ALL
SELECT d.id, e.id, 'fi_manager', 100, s.back_gross, round(s.back_gross * 0.15, 2),
       (SELECT id FROM hr.payroll_run WHERE rooftop_id = 1 AND status = 'draft')
  FROM sales.deal d JOIN sales.v_deal_summary s ON s.deal_id = d.id
  JOIN hr.employee e ON e.user_id = d.fi_manager_id
 WHERE d.stage IN ('funded','delivered') AND s.back_gross > 0;

INSERT INTO hr.payroll_item (payroll_run_id, employee_id, item_type, hours, rate, amount, source_type, source_id, memo)
SELECT c.payroll_run_id, c.employee_id, 'commission', NULL, NULL, c.amount, 'deal_commission', c.id, 'Deal ' || d.deal_number
  FROM hr.deal_commission c JOIN sales.deal d ON d.id = c.deal_id;
INSERT INTO hr.payroll_item (payroll_run_id, employee_id, item_type, hours, rate, amount, source_type, memo)
SELECT (SELECT id FROM hr.payroll_run WHERE rooftop_id = 1 AND status = 'draft'), pg_temp.emp('chris.nguyen'), 'flat_rate',
       sum(j.hours_sold), 38.00, round(sum(j.hours_sold) * 38.00, 2), 'ro_job', 'Flag hours, completed jobs'
  FROM svc.ro_job j WHERE j.technician_id = pg_temp.emp('chris.nguyen') AND j.status = 'completed';
INSERT INTO hr.payroll_item (payroll_run_id, employee_id, item_type, amount, source_type, memo)
SELECT (SELECT id FROM hr.payroll_run WHERE rooftop_id = 1 AND status = 'draft'), pg_temp.emp(x.u), 'draw', x.amt, 'manual', 'Semi-monthly draw'
  FROM (VALUES ('jordan.park', 1500), ('ana.ruiz', 1500), ('derek.cole', 1500)) x(u, amt);

INSERT INTO hr.time_punch (employee_id, clock_in, clock_out)
SELECT pg_temp.emp(x.u), date_trunc('day', now()) - (x.d || ' days')::interval + interval '9 hours',
       date_trunc('day', now()) - (x.d || ' days')::interval + interval '17 hours 30 minutes'
  FROM (VALUES ('luis.ortega', 1), ('luis.ortega', 2), ('luis.ortega', 3), ('sam.patel', 1), ('sam.patel', 2)) x(u, d);

COMMIT;
