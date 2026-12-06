-- SPDX-License-Identifier: AGPL-3.0-or-later
-- A second demo rooftop: a smaller lot for trying the rooftop switcher. Not a migration.
-- Load into another rooftop of the same dealer group, after the first one has demo.sql and demo-deals.sql
-- (it reuses the group's demo vendors and lenders):
--   ./db/seed/load-demo.sh <first-rooftop-id>        # first
--   ./db/seed/load-rooftop2.sh <second-rooftop-id>
-- Its own number range so the two lots are easy to tell apart: stock #2001+, customers C2001+, deals D2001+.
-- All VINs, names and phones are made up (555-01xx). Posted to the books like the app does.
\set ON_ERROR_STOP 1
BEGIN;
SELECT set_config('seed.dealership_id', :'dealership_id', true);

DO $$
DECLARE
  d uuid := current_setting('seed.dealership_id')::uuid;
  org uuid; doc_fee numeric; tax_rate numeric; state char(2); seller uuid;
  v_auction uuid; v_online uuid; v_detail uuid; floor_lender uuid;
  r record; veh uuid; acq uuid; unit uuid; entry uuid; deal uuid; buyer uuid; lender uuid; n int := 0;
  t_veh uuid; t_acq uuid; t_unit uuid;
  cost numeric; vehicle numeric; gov numeric := 84.75; taxable numeric; tax numeric; total numeric;
  paid numeric; financed numeric; over numeric; pay numeric; mrate numeric; deal_no text; deal_seq int := 2001;
BEGIN
  SELECT organization_id, coalesce(default_doc_fee, 0), coalesce(sales_tax_rate, 0), dealership.state
    INTO org, doc_fee, tax_rate, state FROM platform.dealership WHERE id = d;
  IF org IS NULL THEN RAISE EXCEPTION 'dealership % not found', d; END IF;
  IF EXISTS (SELECT 1 FROM sales.inventory_unit WHERE dealership_id = d) THEN
    RAISE EXCEPTION 'this rooftop already has cars: the second demo lot only goes into an empty rooftop';
  END IF;
  SELECT id INTO v_auction FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1001';
  SELECT id INTO v_online  FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1002';
  SELECT id INTO v_detail  FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1004';
  SELECT id INTO floor_lender FROM sales.lender WHERE organization_id = org AND lender_type = 'floorplan' ORDER BY name LIMIT 1;
  IF v_auction IS NULL OR floor_lender IS NULL THEN
    RAISE EXCEPTION 'load the demo data into the group''s first rooftop first (it adds the vendors and lenders)';
  END IF;
  PERFORM set_config('app.dealership_id', d::text, true);
  SELECT u.id INTO seller FROM platform.app_user u JOIN platform.user_role ur ON ur.user_id = u.id AND ur.dealership_id = d
   ORDER BY u.created_at LIMIT 1;

  -- ---------------- customers ----------------
  FOR r IN SELECT * FROM (VALUES
    ('C2001','Marcus', 'Bell',     '+15125550140','mobile','marcus.bell@example.com',  '2210 S Lamar Blvd',  'Austin',    '78704','Travis','en'),
    ('C2002','Sofia',  'Garza',    '+15125550141','mobile','sofia.garza@example.net',  '614 Cheatham St',    'San Marcos','78666','Hays',  'es'),
    ('C2003','Derek',  'Olson',    '+15125550142','mobile',NULL,                       '93 Hidden Valley Dr','Kyle',      '78640','Hays',  'en'),
    ('C2004','Hannah', 'Brewer',   '+15125550143','home',  'hbrewer@example.org',      '1500 Ranch Rd 12',   'Wimberley', '78676','Hays',  'en'),
    ('C2005','Jorge',  'Medina',   '+15125550144','mobile','jorge.medina@example.com', '407 Center St',      'Kyle',      '78640','Hays',  'es')
  ) AS t(num, first, last, phone, ptype, email, street, city, zip, county, lang)
  LOOP
    INSERT INTO master.customer (dealership_id, customer_number, customer_type, first_name, last_name, preferred_language, source, created_at)
    VALUES (d, r.num, 'individual', r.first, r.last, r.lang, 'walk_in', now() - make_interval(days => 50 - n * 8))
    RETURNING id INTO buyer;
    INSERT INTO master.customer_contact_point (customer_id, channel, value, is_primary) VALUES (buyer, r.ptype, r.phone, true);
    IF r.email IS NOT NULL THEN
      INSERT INTO master.customer_contact_point (customer_id, channel, value, is_primary) VALUES (buyer, 'email', r.email, true);
    END IF;
    INSERT INTO master.customer_address (customer_id, address_type, is_primary, line1, city, state, postal_code, county)
    VALUES (buyer, 'home', true, r.street, r.city, 'TX', r.zip, r.county);
    n := n + 1;
  END LOOP;

  -- ---------------- the lot ----------------
  FOR r IN SELECT * FROM (VALUES
    -- stock, vin, year, make, model, trim, body, color, miles, status, received (days ago; NULL = not here yet),
    -- bought (days ago), source, price, buyer fee, paid, list price, lot
    ('2001','JTMBFREV5JD215508',2018,'Toyota','RAV4','XLE AWD','SUV','White',        71240,'available', 18, 20,'auction',       17200,450,'paid',    20995,'1'),
    ('2002','1HGCR2F53HA081377',2017,'Honda','Accord','LX','Sedan','Gray',            88310,'available', 39, 41,'online_auction',11300,350,'floored', 14495,'2'),
    ('2003','3FA6P0H71JR214658',2018,'Ford','Fusion','SE','Sedan','Blue',             67500,'available', 63, 66,'auction',        9400,350,'paid',    12495,'3'),
    ('2004','1GNEVHKW5JJ190334',2018,'Chevrolet','Traverse','LT AWD','SUV','Black',   84960,'in_recon',   5,  7,'auction',       16900,450,'paid',     NULL,'Shop'),
    ('2005','KM8J3CA46KU951286',2019,'Hyundai','Tucson','SE','SUV','Red',             52370,'in_transit',NULL,1,'online_auction',13800,395,'unpaid',   NULL,NULL),
    ('2006','1C6SRFFT8KN784213',2019,'Ram','1500','Big Horn 4x4','Crew Cab','Silver',  76880,'hold',      22, 24,'auction',       24600,450,'floored', 29995,'Front line')
  ) AS t(stock, vin, yr, make, model, trim, body, color, miles, status, recv, bought, source, price, fee, paid, list, lot)
  LOOP
    INSERT INTO master.vehicle (vin, model_year, make, model, trim, body_style, exterior_color, fuel_type)
    VALUES (r.vin, r.yr, r.make, r.model, r.trim, r.body, r.color, 'gas') RETURNING id INTO veh;
    INSERT INTO sales.vehicle_acquisition (dealership_id, vehicle_id, source, seller_vendor_id, auction_name,
                                           purchase_date, purchase_price, buyer_fee, odometer, arbitration_deadline, paid_status)
    VALUES (d, veh, r.source, CASE r.source WHEN 'auction' THEN v_auction ELSE v_online END,
            CASE r.source WHEN 'auction' THEN 'Lone Star Auto Auction' ELSE 'Capitol Online Auctions' END,
            CURRENT_DATE - r.bought, r.price, r.fee, r.miles, CURRENT_DATE - r.bought + 7, r.paid)
    RETURNING id INTO acq;
    cost := r.price + r.fee;
    INSERT INTO sales.inventory_unit (dealership_id, vehicle_id, acquisition_id, stock_number, status, lot_location,
                                      keys_count, odometer_in, received_date, base_cost, list_price, min_price,
                                      floorplan_lender_id, floorplan_amount, floorplan_start_date, floorplan_curtailment_due,
                                      listed_online_at)
    VALUES (d, veh, acq, r.stock, r.status, r.lot, 2, r.miles, CURRENT_DATE - r.recv, cost, r.list, r.list - 1000,
            CASE WHEN r.paid = 'floored' THEN floor_lender END, CASE WHEN r.paid = 'floored' THEN cost END,
            CASE WHEN r.paid = 'floored' THEN CURRENT_DATE - r.bought END, CASE WHEN r.paid = 'floored' THEN CURRENT_DATE - r.bought + 90 END,
            CASE WHEN r.list IS NOT NULL THEN now() - make_interval(days => r.recv) END)
    RETURNING id INTO unit;
    UPDATE sales.inventory_price_history SET changed_at = now() - make_interval(days => coalesce(r.recv, 0)) WHERE inventory_unit_id = unit;
    INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
    VALUES (d, 'PURCHASE', CURRENT_DATE - r.bought, 'vehicle_acquisition', acq, 'Purchase stock #' || r.stock) RETURNING id INTO entry;
    INSERT INTO platform.accounting_line (entry_id, posting_code, control_number, debit, credit) VALUES
      (entry, 'VEHICLE_INVENTORY', r.stock, cost, 0),
      (entry, CASE r.paid WHEN 'paid' THEN 'BANK' WHEN 'floored' THEN 'FLOORPLAN_PAYABLE' ELSE 'AUCTION_PAYABLE' END, r.stock, 0, cost);
  END LOOP;

  -- a detail bill on the RAV4
  SELECT id INTO unit FROM sales.inventory_unit WHERE dealership_id = d AND stock_number = '2001';
  INSERT INTO sales.inventory_cost_entry (inventory_unit_id, cost_type, description, amount, vendor_id, posted_at)
  VALUES (unit, 'recon', 'Full detail', 189.00, v_detail, now() - interval '16 days') RETURNING id INTO acq;
  INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
  VALUES (d, 'RECON', CURRENT_DATE - 16, 'inventory_cost_entry', acq, 'Full detail, stock #2001') RETURNING id INTO entry;
  INSERT INTO platform.accounting_line (entry_id, posting_code, control_number, debit, credit) VALUES
    (entry, 'VEHICLE_INVENTORY', '2001', 189.00, 0), (entry, 'VENDOR_PAYABLE', '2001', 0, 189.00);

  -- ---------------- sold: a cash deal, a financed deal, and a financed deal with a trade-in ----------------
  FOR r IN SELECT * FROM (VALUES
    -- the car sold (as in demo-trades.sql), then the trade (NULL VIN = no trade): vin, year, make, model, trim, body,
    -- color, miles, allowance, ACV, payoff, owed to, list price
    ('2007','2T3BFREV1HW617240',2017,'Toyota','RAV4','LE','SUV','Silver',  79400, 55, 34, 14100, 395, false, 17995, 17495,
     'cash',           'C2001', NULL::numeric, NULL, NULL::numeric, NULL::int, 0::numeric, 'check',
     NULL, NULL::int, NULL, NULL, NULL, NULL, NULL, NULL::int, 0::numeric, 0::numeric, 0::numeric, NULL, NULL::numeric),
    ('2008','1N4BL4EV4KC118092',2019,'Nissan','Altima','2.5 SR','Sedan','Black', 48900, 44, 19, 13600, 395, true, 17495, 16995,
     'outside_finance','C2002', 2500, 'Capital Area Credit Union', 8.25, 60, 0, 'card',
     NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0, 0, 0, NULL, NULL),
    ('2009','1FMSK8DH6LGA31720',2020,'Ford','Explorer','XLT 4WD','SUV','White', 61800, 33, 6, 21900, 450, false, 27495, 26995,
     'outside_finance','C2003', 3000, 'Lonestar Auto Credit', 14.90, 72, 495, 'cash',
     '1GNKVGKD3EJ229846', 2014, 'Chevrolet', 'Traverse', 'LT', 'SUV', 'Gray', 139500, 6500, 5900, 2210.40, 'Sun Belt Auto Finance', 8495)
  ) AS t(stock, vin, yr, make, model, trim, body, color, miles, bought, sold, price, fee, floored, list, sell,
         dtype, cust, down, lender_name, apr, term, ldisc, method,
         t_vin, t_yr, t_make, t_model, t_trim, t_body, t_color, t_miles, allowance, acv, payoff, payoff_lender, t_list)
  LOOP
    INSERT INTO master.vehicle (vin, model_year, make, model, trim, body_style, exterior_color, fuel_type)
    VALUES (r.vin, r.yr, r.make, r.model, r.trim, r.body, r.color, 'gas') RETURNING id INTO veh;
    INSERT INTO sales.vehicle_acquisition (dealership_id, vehicle_id, source, seller_vendor_id, auction_name,
                                           purchase_date, purchase_price, buyer_fee, odometer, paid_status)
    VALUES (d, veh, 'auction', v_auction, 'Lone Star Auto Auction', CURRENT_DATE - r.bought, r.price, r.fee, r.miles,
            CASE WHEN r.floored THEN 'floored' ELSE 'paid' END)
    RETURNING id INTO acq;
    cost := r.price + r.fee;
    INSERT INTO sales.inventory_unit (dealership_id, vehicle_id, acquisition_id, stock_number, status, keys_count,
                                      odometer_in, received_date, base_cost, list_price, min_price, sold_date,
                                      floorplan_lender_id, floorplan_amount, floorplan_start_date)
    VALUES (d, veh, acq, r.stock, 'sold', 2, r.miles, CURRENT_DATE - r.bought + 2, cost, r.list, r.list - 1000,
            CURRENT_DATE - r.sold, CASE WHEN r.floored THEN floor_lender END, CASE WHEN r.floored THEN 0 END,
            CASE WHEN r.floored THEN CURRENT_DATE - r.bought END)
    RETURNING id INTO unit;
    UPDATE sales.inventory_price_history SET changed_at = now() - make_interval(days => r.bought - 2) WHERE inventory_unit_id = unit;
    INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
    VALUES (d, 'PURCHASE', CURRENT_DATE - r.bought, 'vehicle_acquisition', acq, 'Purchase stock #' || r.stock) RETURNING id INTO entry;
    INSERT INTO platform.accounting_line (entry_id, posting_code, control_number, debit, credit) VALUES
      (entry, 'VEHICLE_INVENTORY', r.stock, cost, 0),
      (entry, CASE WHEN r.floored THEN 'FLOORPLAN_PAYABLE' ELSE 'BANK' END, r.stock, 0, cost);

    -- the sale, as @dmsamurai/shared/deal computes it (Texas: tax on the price minus the trade)
    vehicle := r.sell;
    taxable := greatest(0, vehicle - r.allowance);
    tax := round(taxable * tax_rate / 100, 2);
    total := vehicle + doc_fee + gov + tax;
    paid := coalesce(r.down, total - r.allowance + r.payoff);
    financed := CASE WHEN r.dtype = 'outside_finance' THEN total - r.allowance + r.payoff - paid END;
    over := r.allowance - r.acv;
    SELECT id INTO buyer FROM master.customer WHERE dealership_id = d AND customer_number = r.cust;
    SELECT id INTO lender FROM sales.lender WHERE organization_id = org AND name = r.lender_name LIMIT 1;
    deal_no := 'D' || deal_seq;
    deal_seq := deal_seq + 1;

    INSERT INTO sales.deal (dealership_id, deal_number, deal_type, status, inventory_unit_id, buyer_id, salesperson_id,
                            selling_price, discount, total_down, taxable_amount, sales_tax_rate, sales_tax, tax_jurisdiction,
                            amount_financed, odometer_out, odometer_status, buyers_guide_type, vehicle_cost_snapshot,
                            front_gross, back_gross, contract_date, delivered_at, finalized_at, created_at, trade_tax_credit)
    VALUES (d, deal_no, r.dtype, 'finalized', unit, buyer, seller, r.sell, 0, paid, taxable, tax_rate, tax, state,
            financed, r.miles + 40, 'actual', 'as_is', cost, vehicle + doc_fee - cost - over, -r.ldisc, CURRENT_DATE - r.sold,
            now() - make_interval(days => r.sold), now() - make_interval(days => r.sold), now() - make_interval(days => r.sold + 2), true)
    RETURNING id INTO deal;
    INSERT INTO sales.deal_fee (deal_id, fee_code, description, amount, taxable, is_government) VALUES
      (deal, 'doc_fee', 'Documentation fee', doc_fee, false, false),
      (deal, 'title_fee', 'Title fee', 33.00, false, true),
      (deal, 'registration_fee', 'Registration', 51.75, false, true);
    INSERT INTO sales.deal_payment (deal_id, payment_type, method, amount, received_at, received_by)
    VALUES (deal, 'down_payment', r.method, paid, now() - make_interval(days => r.sold), seller);
    IF r.dtype = 'outside_finance' THEN
      mrate := r.apr / 1200;
      pay := round(financed * mrate / (1 - power(1 + mrate, -r.term)), 2);
      INSERT INTO sales.deal_outside_financing (deal_id, lender_id, amount_financed, apr, term_months, payment,
                                                first_payment_date, lender_discount, approval_number, contract_status)
      VALUES (deal, lender, financed, r.apr, r.term, pay, CURRENT_DATE - r.sold + 45, nullif(r.ldisc, 0),
              'APP-' || r.stock || '-' || r.term, 'approved');
    END IF;

    t_unit := NULL;
    IF r.t_vin IS NOT NULL THEN
      INSERT INTO master.vehicle (vin, model_year, make, model, trim, body_style, exterior_color, fuel_type)
      VALUES (r.t_vin, r.t_yr, r.t_make, r.t_model, r.t_trim, r.t_body, r.t_color, 'gas') RETURNING id INTO t_veh;
      INSERT INTO sales.vehicle_acquisition (dealership_id, vehicle_id, source, seller_customer_id, purchase_date,
                                             purchase_price, odometer, paid_status)
      VALUES (d, t_veh, 'trade_in', buyer, CURRENT_DATE - r.sold, r.acv, r.t_miles, 'paid') RETURNING id INTO t_acq;
      INSERT INTO sales.inventory_unit (dealership_id, vehicle_id, acquisition_id, stock_number, status, keys_count,
                                        odometer_in, received_date, base_cost, list_price, min_price)
      VALUES (d, t_veh, t_acq, '2010', 'available', 1, r.t_miles, CURRENT_DATE - r.sold, r.acv, r.t_list, r.t_list - 500)
      RETURNING id INTO t_unit;
      UPDATE sales.inventory_price_history SET changed_at = now() - make_interval(days => r.sold - 2) WHERE inventory_unit_id = t_unit;
      INSERT INTO sales.deal_trade_in (deal_id, vehicle_id, odometer, allowance, acv, payoff_amount, payoff_lender,
                                       payoff_good_through, resulting_inventory_unit_id)
      VALUES (deal, t_veh, r.t_miles, r.allowance, r.acv, r.payoff, r.payoff_lender, CURRENT_DATE - r.sold + 10, t_unit);
    END IF;

    INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
    VALUES (d, 'SALES', CURRENT_DATE - r.sold, 'deal', deal,
            'Deal ' || deal_no || ', stock #' || r.stock || ', ' || (SELECT first_name || ' ' || last_name FROM master.customer WHERE id = buyer))
    RETURNING id INTO entry;
    INSERT INTO platform.accounting_line (entry_id, posting_code, control_number, debit, credit)
    SELECT entry, code, ctl, dr, cr FROM (VALUES
      ('CASH',                 r.cust,  paid,                                     0::numeric),
      ('CONTRACTS_IN_TRANSIT', deal_no, coalesce(financed - r.ldisc, 0),          0),
      ('LENDER_DISCOUNT',      deal_no, r.ldisc,                                  0),
      ('VEHICLE_SALES_RETAIL', r.stock, 0,                                        vehicle),
      ('DOC_FEE_INCOME',       r.stock, 0,                                        doc_fee),
      ('TITLE_FEES_PAYABLE',   r.stock, 0,                                        gov),
      ('SALES_TAX_PAYABLE',    r.stock, 0,                                        tax),
      ('VEHICLE_COST_RETAIL',  r.stock, cost,                                     0),
      ('VEHICLE_INVENTORY',    r.stock, 0,                                        cost),
      ('FLOORPLAN_PAYABLE',    r.stock, CASE WHEN r.floored THEN cost ELSE 0 END, 0),
      ('BANK',                 r.stock, 0,                                        CASE WHEN r.floored THEN cost ELSE 0 END),
      ('VEHICLE_INVENTORY',    '2010',  r.acv,                                    0),
      ('VEHICLE_SALES_RETAIL', r.stock, greatest(over, 0),                        greatest(-over, 0)),
      ('TRADE_PAYOFF_PAYABLE', deal_no, 0,                                        r.payoff)
    ) AS l(code, ctl, dr, cr) WHERE dr <> 0 OR cr <> 0;
  END LOOP;

  -- ---------------- an open cash quote on the Accord ----------------
  SELECT id INTO unit FROM sales.inventory_unit WHERE dealership_id = d AND stock_number = '2002';
  SELECT id INTO buyer FROM master.customer WHERE dealership_id = d AND customer_number = 'C2004';
  tax := round(14495 * tax_rate / 100, 2);
  INSERT INTO sales.deal (dealership_id, deal_number, deal_type, status, inventory_unit_id, buyer_id, salesperson_id,
                          selling_price, discount, total_down, taxable_amount, sales_tax_rate, sales_tax, tax_jurisdiction,
                          odometer_out, odometer_status, buyers_guide_type, contract_date, created_at)
  VALUES (d, 'D' || deal_seq, 'cash', 'quote', unit, buyer, seller, 14495, 0, 0, 14495, tax_rate, tax, state,
          88310, 'actual', 'as_is', CURRENT_DATE, now() - interval '1 day')
  RETURNING id INTO deal;
  deal_seq := deal_seq + 1;
  INSERT INTO sales.deal_fee (deal_id, fee_code, description, amount) VALUES (deal, 'doc_fee', 'Documentation fee', doc_fee);
  UPDATE sales.inventory_unit SET status = 'pending_sale' WHERE id = unit;

  INSERT INTO platform.document_counter (dealership_id, doc_type, next_value) VALUES
    (d, 'stock', 2011), (d, 'customer', 2006), (d, 'deal', deal_seq)
  ON CONFLICT (dealership_id, doc_type) DO UPDATE SET next_value = GREATEST(platform.document_counter.next_value, EXCLUDED.next_value);
END $$;

COMMIT;
\echo 'second demo rooftop loaded'
