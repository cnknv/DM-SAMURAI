-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Demo customers, lenders and deals, on top of demo.sql (load both with ./db/seed/load-demo.sh).
-- Not a migration: real installs never get it. Names, phones, emails and VINs are made up
-- (phones use the 555-01xx range reserved for fiction).
--   * 8 cars bought and sold over the last two months (cash and financed), posted to the books
--     exactly like the deal desk does: sale, doc fee, state fees, tax, cost of sale, floorplan payoff
--   * open quotes on stock #1012 (financed, waiting on the lender) and #1001 (cash)
--   * one cancelled deal
-- Totals use the dealership's own doc fee and sales-tax rate, rounded like @dmsamurai/shared/deal.
\set ON_ERROR_STOP 1
BEGIN;
SELECT set_config('seed.dealership_id', :'dealership_id', true);

DO $$
DECLARE
  d uuid := current_setting('seed.dealership_id')::uuid;
  org uuid; doc_fee numeric; tax_rate numeric; state char(2); seller uuid;
  v_auction uuid; floor_lender uuid;
  r record; veh uuid; acq uuid; unit uuid; entry uuid; deal uuid; buyer uuid; lender uuid;
  cost numeric; vehicle numeric; gov numeric := 84.75; taxable numeric; tax numeric; total numeric;
  financed numeric; pay numeric; mrate numeric; n int := 0; odo int;
  deal_seq int := 1001; deal_no text;
BEGIN
  SELECT organization_id, coalesce(default_doc_fee, 0), coalesce(sales_tax_rate, 0), dealership.state
    INTO org, doc_fee, tax_rate, state FROM platform.dealership WHERE id = d;
  IF org IS NULL THEN RAISE EXCEPTION 'dealership % not found', d; END IF;
  IF NOT EXISTS (SELECT 1 FROM sales.inventory_unit WHERE dealership_id = d AND stock_number = '1012') THEN
    RAISE EXCEPTION 'load demo.sql first';
  END IF;
  IF EXISTS (SELECT 1 FROM master.customer WHERE dealership_id = d AND customer_number = 'C1001') THEN
    RAISE EXCEPTION 'demo deals are already loaded';
  END IF;
  PERFORM set_config('app.dealership_id', d::text, true); -- next_document_number() and RLS-aware functions

  -- whoever runs the lot: the first owner/manager at this rooftop sells the demo cars
  SELECT u.id INTO seller FROM platform.app_user u JOIN platform.user_role ur ON ur.user_id = u.id AND ur.dealership_id = d
   ORDER BY u.created_at LIMIT 1;
  SELECT id INTO v_auction FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1001';
  SELECT id INTO floor_lender FROM sales.lender WHERE organization_id = org AND lender_type = 'floorplan' ORDER BY name LIMIT 1;

  INSERT INTO sales.lender (organization_id, name, lender_type, dealer_fee) VALUES
    (org, 'Capital Area Credit Union', 'credit_union', NULL),
    (org, 'First Hill Country Bank',   'bank',         NULL),
    (org, 'Lonestar Auto Credit',      'subprime',     495.00);

  -- ---------------- customers ----------------
  FOR r IN SELECT * FROM (VALUES
    -- #, type, first, last, business, phone, phone type, email, street, city, zip, county, language
    ('C1001','individual','Maria',   'Lopez',     NULL, '+15125550123','mobile','maria.lopez@example.com',   '1408 E 6th St',        'Austin',      '78702','Travis',    'es'),
    ('C1002','individual','James',   'Carter',    NULL, '+15125550124','mobile','jcarter@example.com',       '9012 Brodie Ln',       'Austin',      '78748','Travis',    'en'),
    ('C1003','individual','Aisha',   'Thompson',  NULL, '+15125550125','mobile','aisha.t@example.net',       '215 W Pecan St',       'Pflugerville','78660','Travis',    'en'),
    ('C1004','individual','Daniel',  'Nguyen',    NULL, '+15125550126','mobile',NULL,                        '3300 Sunrise Rd',      'Round Rock',  '78665','Williamson','en'),
    ('C1005','individual','Rosa',    'Hernandez', NULL, '+15125550127','home',  'rosa.h@example.com',        '702 Main St',          'Georgetown',  '78626','Williamson','es'),
    ('C1006','individual','Kevin',   'Brooks',    NULL, '+15125550128','mobile','kbrooks@example.org',       '41 Lakeway Dr',        'Lakeway',     '78734','Travis',    'en'),
    ('C1007','business',  NULL,      NULL, 'Hill Country Landscaping LLC', '+15125550129','work','office@hclandscaping.example', '1800 Industrial Blvd', 'Cedar Park', '78613','Williamson','en'),
    ('C1008','individual','Tamika',  'Wells',     NULL, '+15125550130','mobile','tamika.wells@example.com',  '5506 Manor Rd',        'Austin',      '78723','Travis',    'en'),
    ('C1009','individual','Luis',    'Ramirez',   NULL, '+15125550131','mobile',NULL,                        '88 Old Kyle Rd',       'Buda',        '78610','Hays',      'es'),
    ('C1010','individual','Emily',   'Schmidt',   NULL, '+15125550132','mobile','emily.schmidt@example.com', '1201 Hunters Chase',   'Leander',     '78641','Williamson','en'),
    ('C1011','individual','Robert',  'King',      NULL, '+15125550133','mobile','rking@example.net',         '400 Cypress Creek Rd', 'Cedar Park',  '78613','Williamson','en'),
    ('C1012','individual','Priya',   'Patel',     NULL, '+15125550134','mobile','priya.patel@example.com',   '7105 Wood Hollow Dr',  'Austin',      '78731','Travis',    'en')
  ) AS t(num, ctype, first, last, biz, phone, ptype, email, street, city, zip, county, lang)
  LOOP
    INSERT INTO master.customer (dealership_id, customer_number, customer_type, first_name, last_name, business_name,
                                 preferred_language, source, created_at)
    VALUES (d, r.num, r.ctype, r.first, r.last, r.biz, r.lang, 'walk_in', now() - make_interval(days => 70 - n * 5))
    RETURNING id INTO buyer;
    INSERT INTO master.customer_contact_point (customer_id, channel, value, is_primary) VALUES (buyer, r.ptype, r.phone, true);
    IF r.email IS NOT NULL THEN
      INSERT INTO master.customer_contact_point (customer_id, channel, value, is_primary) VALUES (buyer, 'email', r.email, true);
    END IF;
    INSERT INTO master.customer_address (customer_id, address_type, is_primary, line1, city, state, postal_code, county)
    VALUES (buyer, 'home', true, r.street, r.city, 'TX', r.zip, r.county);
    n := n + 1;
  END LOOP;

  -- ---------------- cars bought and already sold ----------------
  FOR r IN SELECT * FROM (VALUES
    -- stock, vin, year, make, model, trim, body, color, miles in, bought (days ago), sold (days ago), purchase price,
    -- buyer fee, floored?, list, sold for, discount, deal type, buyer, down, lender, apr, term, lender discount, paid by
    ('0991','1HGCV1F34KA021775',2019,'Honda','Accord','Sport','Sedan','Black',   58210, 88, 61, 15800, 395, false, 20995, 20495,   0,'outside_finance','C1002', 3000,'Capital Area Credit Union', 6.99, 60,   0,'check'),
    ('0992','5YFBURHE7KP863120',2019,'Toyota','Corolla','LE','Sedan','White',    47300, 80, 55,  9900, 350, false, 13995, 13995, 500,'cash',           'C1003', NULL, NULL,                      NULL,NULL,NULL,'check'),
    ('0993','1GNSKBKC4HR151903',2017,'Chevrolet','Tahoe','LT 4WD','SUV','Gray', 104500, 75, 40, 24100, 450, true,  30995, 29995,   0,'outside_finance','C1007', 6000,'First Hill Country Bank',   8.49, 48,   0,'ach'),
    ('0994','3N1AB7AP1KY209456',2019,'Nissan','Sentra','SV','Sedan','Blue',      61900, 60, 33,  8100, 350, false, 12495, 11995,   0,'outside_finance','C1008', 1500,'Lonestar Auto Credit',     18.90, 54, 495,'cash'),
    ('0995','1FA6P8TH0J5108822',2018,'Ford','Mustang','EcoBoost','Coupe','Red',  52880, 55, 21, 16300, 395, false, 21495, 21495, 250,'cash',           'C1006', NULL, NULL,                      NULL,NULL,NULL,'wire'),
    ('0996','KNDPM3AC9J7325018',2018,'Kia','Sportage','LX','SUV','Silver',       77420, 45, 15, 10200, 350, true,  14995, 14495,   0,'outside_finance','C1004', 2000,'Capital Area Credit Union', 9.49, 60,   0,'card'),
    ('0997','JM1BN1V7XK1302291',2019,'Mazda','Mazda3','Select','Hatchback','Gray',39100, 30,  8, 13400, 395, false, 17995, 17495,   0,'cash',           'C1010', NULL, NULL,                      NULL,NULL,NULL,'check'),
    ('0998','1C6RR7LT5HS604117',2017,'Ram','1500','Big Horn 4x4','Crew Cab','White',109300, 26, 3, 19900, 450, false, 25995, 24995,   0,'outside_finance','C1011', 4000,'Lonestar Auto Credit',     15.90, 66, 495,'cash')
  ) AS t(stock, vin, yr, make, model, trim, body, color, miles, bought, sold, price, fee, floored, list, sell, discount,
         dtype, cust, down, lender_name, apr, term, ldisc, method)
  LOOP
    -- the purchase, as demo.sql does it
    INSERT INTO master.vehicle (vin, model_year, make, model, trim, body_style, exterior_color, fuel_type)
    VALUES (r.vin, r.yr, r.make, r.model, r.trim, r.body, r.color, 'gas') RETURNING id INTO veh;
    INSERT INTO sales.vehicle_acquisition (dealership_id, vehicle_id, source, seller_vendor_id, auction_name,
                                           purchase_date, purchase_price, buyer_fee, odometer, paid_status)
    VALUES (d, veh, 'auction', v_auction, 'Lone Star Auto Auction', CURRENT_DATE - r.bought, r.price, r.fee, r.miles,
            CASE WHEN r.floored THEN 'floored' ELSE 'paid' END)
    RETURNING id INTO acq;
    cost := r.price + r.fee;
    INSERT INTO sales.inventory_unit (dealership_id, vehicle_id, acquisition_id, stock_number, status, lot_location, keys_count,
                                      odometer_in, received_date, base_cost, list_price, min_price, sold_date,
                                      floorplan_lender_id, floorplan_amount, floorplan_start_date)
    VALUES (d, veh, acq, r.stock, 'sold', NULL, 2, r.miles, CURRENT_DATE - r.bought + 2, cost, r.list, r.list - 1000,
            CURRENT_DATE - r.sold, CASE WHEN r.floored THEN floor_lender END, CASE WHEN r.floored THEN 0 END,
            CASE WHEN r.floored THEN CURRENT_DATE - r.bought END)
    RETURNING id INTO unit;
    UPDATE sales.inventory_price_history SET changed_at = now() - make_interval(days => r.bought - 2) WHERE inventory_unit_id = unit;
    INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
    VALUES (d, 'PURCHASE', CURRENT_DATE - r.bought, 'vehicle_acquisition', acq, 'Purchase stock #' || r.stock) RETURNING id INTO entry;
    INSERT INTO platform.accounting_line (entry_id, posting_code, control_number, debit, credit) VALUES
      (entry, 'VEHICLE_INVENTORY', r.stock, cost, 0),
      (entry, CASE WHEN r.floored THEN 'FLOORPLAN_PAYABLE' ELSE 'BANK' END, r.stock, 0, cost);

    -- the sale: same figures as the desk (tax rounded half-up once; Postgres round() on numeric does that)
    vehicle := r.sell - r.discount;
    taxable := vehicle;
    tax := round(taxable * tax_rate / 100, 2);
    total := vehicle + doc_fee + gov + tax;
    financed := CASE WHEN r.dtype = 'outside_finance' THEN total - r.down END;
    SELECT id INTO buyer FROM master.customer WHERE dealership_id = d AND customer_number = r.cust;
    deal_no := 'D' || deal_seq;
    deal_seq := deal_seq + 1;
    SELECT id INTO lender FROM sales.lender WHERE organization_id = org AND name = r.lender_name;

    INSERT INTO sales.deal (dealership_id, deal_number, deal_type, status, inventory_unit_id, buyer_id, salesperson_id,
                            selling_price, discount, total_down, taxable_amount, sales_tax_rate, sales_tax, tax_jurisdiction,
                            amount_financed, odometer_out, odometer_status, buyers_guide_type, vehicle_cost_snapshot,
                            front_gross, back_gross, contract_date, delivered_at, finalized_at, created_at)
    VALUES (d, deal_no, r.dtype, 'finalized', unit, buyer, seller,
            r.sell, r.discount, coalesce(r.down, total), taxable, tax_rate, tax, state,
            financed, r.miles + 40, 'actual', 'as_is', cost,
            vehicle + doc_fee - cost, -coalesce(r.ldisc, 0), CURRENT_DATE - r.sold,
            now() - make_interval(days => r.sold), now() - make_interval(days => r.sold), now() - make_interval(days => r.sold + 2))
    RETURNING id INTO deal;
    INSERT INTO sales.deal_fee (deal_id, fee_code, description, amount, taxable, is_government) VALUES
      (deal, 'doc_fee', 'Documentation fee', doc_fee, false, false),
      (deal, 'title_fee', 'Title fee', 33.00, false, true),
      (deal, 'registration_fee', 'Registration', 51.75, false, true);
    INSERT INTO sales.deal_payment (deal_id, payment_type, method, amount, received_at, received_by)
    VALUES (deal, 'down_payment', r.method, coalesce(r.down, total), now() - make_interval(days => r.sold), seller);
    IF r.dtype = 'outside_finance' THEN
      mrate := r.apr / 1200;
      pay := round(financed * mrate / (1 - power(1 + mrate, -r.term)), 2);
      INSERT INTO sales.deal_outside_financing (deal_id, lender_id, amount_financed, apr, term_months, payment,
                                                first_payment_date, lender_discount, approval_number, contract_status)
      VALUES (deal, lender, financed, r.apr, r.term, pay, CURRENT_DATE - r.sold + 45, nullif(r.ldisc, 0),
              'APP-' || r.stock || '-' || r.term, 'approved');
    END IF;

    INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
    VALUES (d, 'SALES', CURRENT_DATE - r.sold, 'deal', deal,
            'Deal ' || deal_no || ', stock #' || r.stock || ', ' ||
            (SELECT CASE WHEN customer_type = 'business' THEN business_name ELSE first_name || ' ' || last_name END FROM master.customer WHERE id = buyer))
    RETURNING id INTO entry;
    INSERT INTO platform.accounting_line (entry_id, posting_code, control_number, debit, credit)
    SELECT entry, code, ctl, dr, cr FROM (VALUES
      ('CASH',                 r.cust,              coalesce(r.down, total),                 0::numeric),
      ('CONTRACTS_IN_TRANSIT', deal_no, coalesce(financed - coalesce(r.ldisc, 0), 0), 0),
      ('LENDER_DISCOUNT',      deal_no, coalesce(r.ldisc, 0),                 0),
      ('VEHICLE_SALES_RETAIL', r.stock,             0,                                       vehicle),
      ('DOC_FEE_INCOME',       r.stock,             0,                                       doc_fee),
      ('TITLE_FEES_PAYABLE',   r.stock,             0,                                       gov),
      ('SALES_TAX_PAYABLE',    r.stock,             0,                                       tax),
      ('VEHICLE_COST_RETAIL',  r.stock,             cost,                                    0),
      ('VEHICLE_INVENTORY',    r.stock,             0,                                       cost),
      ('FLOORPLAN_PAYABLE',    r.stock,             CASE WHEN r.floored THEN cost ELSE 0 END, 0),
      ('BANK',                 r.stock,             0,                                       CASE WHEN r.floored THEN cost ELSE 0 END)
    ) AS l(code, ctl, dr, cr) WHERE dr <> 0 OR cr <> 0;
  END LOOP;

  -- ---------------- open and cancelled deals on the demo lot ----------------
  -- #1012 (already "pending sale" in demo.sql): financed, waiting on the lender's terms
  -- #1001: cash quote just started; #1004: a quote the customer walked away from
  FOR r IN SELECT * FROM (VALUES
    ('1012','C1005','outside_finance','quote',     11495, 500, 1500, 'Lonestar Auto Credit', 2),
    ('1001','C1009','cash',           'quote',     16995, 0,   NULL, NULL,                   0),
    ('1004','C1012','cash',           'cancelled', 16495, 0,   NULL, NULL,                   9)
  ) AS t(stock, cust, dtype, status, sell, discount, down, lender_name, ago)
  LOOP
    SELECT id, odometer_in INTO unit, odo FROM sales.inventory_unit WHERE dealership_id = d AND stock_number = r.stock;
    SELECT id INTO buyer FROM master.customer WHERE dealership_id = d AND customer_number = r.cust;
    vehicle := r.sell - r.discount;
    tax := round(vehicle * tax_rate / 100, 2);
    total := vehicle + doc_fee + tax;
    INSERT INTO sales.deal (dealership_id, deal_number, deal_type, status, inventory_unit_id, buyer_id, salesperson_id,
                            selling_price, discount, total_down, taxable_amount, sales_tax_rate, sales_tax, tax_jurisdiction,
                            amount_financed, odometer_out, odometer_status, buyers_guide_type, contract_date, created_at)
    VALUES (d, 'D' || deal_seq, r.dtype, r.status, unit, buyer, seller, r.sell, r.discount, coalesce(r.down, 0),
            vehicle, tax_rate, tax, state, CASE WHEN r.dtype = 'outside_finance' THEN total - coalesce(r.down, 0) END,
            odo, 'actual', 'as_is', CURRENT_DATE - r.ago, now() - make_interval(days => r.ago))
    RETURNING id INTO deal;
    deal_seq := deal_seq + 1;
    INSERT INTO sales.deal_fee (deal_id, fee_code, description, amount) VALUES (deal, 'doc_fee', 'Documentation fee', doc_fee);
    IF r.down IS NOT NULL THEN
      INSERT INTO sales.deal_payment (deal_id, payment_type, method, amount, received_by) VALUES (deal, 'down_payment', 'cash', r.down, seller);
    END IF;
    IF r.status = 'quote' THEN
      UPDATE sales.inventory_unit SET status = 'pending_sale' WHERE id = unit;
    END IF;
  END LOOP;

  -- auto-numbering continues after the demo numbers
  INSERT INTO platform.document_counter (dealership_id, doc_type, next_value) VALUES
    (d, 'customer', 1013), (d, 'deal', deal_seq)
  ON CONFLICT (dealership_id, doc_type) DO UPDATE SET next_value = GREATEST(platform.document_counter.next_value, EXCLUDED.next_value);
END $$;

COMMIT;
\echo 'demo customers and deals loaded'
