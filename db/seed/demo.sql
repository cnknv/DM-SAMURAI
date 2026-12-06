-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Demo data for trying DM Samurai: an independent used-car lot's inventory. Not a migration —
-- real installs never get it. Load with ./db/seed/load-demo.sh (runs as the owner, once).
-- All VINs, names and vendors are made up. Dates are relative to today so aging looks right.
-- Purchases and added costs are posted to the books (balanced entries), like the app does.
\set ON_ERROR_STOP 1
BEGIN;
SELECT set_config('seed.dealership_id', :'dealership_id', true);

DO $$
DECLARE
  d uuid := current_setting('seed.dealership_id')::uuid;
  org uuid;
  v_auction uuid; v_online uuid; v_wholesale uuid; v_detail uuid; v_tires uuid; v_transport uuid;
  floor_lender uuid;
  r record; veh uuid; acq uuid; unit uuid; entry uuid; cost numeric; credit_code text;
BEGIN
  SELECT organization_id INTO org FROM platform.dealership WHERE id = d;
  IF org IS NULL THEN RAISE EXCEPTION 'dealership % not found', d; END IF;
  IF EXISTS (SELECT 1 FROM master.vehicle WHERE vin = '2HGFC2F70KH512483') THEN
    RAISE EXCEPTION 'demo data is already loaded';
  END IF;

  INSERT INTO master.vendor (organization_id, vendor_number, name, vendor_type, phone, payment_terms) VALUES
    (org, 'V-1001', 'Lone Star Auto Auction',     'auction',    '+15125550101', 'Due in 7 days'),
    (org, 'V-1002', 'Capitol Online Auctions',    'auction',    '+15125550102', 'Due in 3 days'),
    (org, 'V-1003', 'Hill Country Wholesale',     'wholesaler', '+15125550103', 'Net 15'),
    (org, 'V-1004', 'Bluebonnet Detail Co.',      'detail',     '+15125550104', 'Net 30'),
    (org, 'V-1005', 'Round Rock Tire & Brake',    'mechanic',   '+15125550105', 'Net 30'),
    (org, 'V-1006', 'Pecan Street Transport',     'transport',  '+15125550106', 'Net 15');
  SELECT id INTO v_auction   FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1001';
  SELECT id INTO v_online    FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1002';
  SELECT id INTO v_wholesale FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1003';
  SELECT id INTO v_detail    FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1004';
  SELECT id INTO v_tires     FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1005';
  SELECT id INTO v_transport FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1006';

  INSERT INTO sales.lender (organization_id, name, lender_type) VALUES (org, 'Prairie Floorplan Finance', 'floorplan')
  RETURNING id INTO floor_lender;

  FOR r IN SELECT * FROM (VALUES
    -- stock, vin, year, make, model, trim, body, color, miles, status, received (days ago; NULL = not here yet),
    -- bought (days ago), source, price, buyer fee, paid, list price, lot
    ('1001','2HGFC2F70KH512483',2019,'Honda','Civic','EX','Sedan','White',68412,'available',12,14,'auction',13200,395,'paid',16995,'A3'),
    ('1002','4T1B11HK5JU608215',2018,'Toyota','Camry','SE','Sedan','Silver',81230,'available',47,49,'auction',14100,395,'floored',17495,'A5'),
    ('1003','1FTEW1EG3HFB40912',2017,'Ford','F-150','XLT 4x4','Crew Cab','Blue',112480,'available',74,77,'auction',19800,450,'paid',24995,'Front line'),
    ('1004','1N4BL4BV8LC173350',2020,'Nissan','Altima','2.5 S','Sedan','Gray',59870,'available',28,28,'street_purchase',12900,0,'paid',16495,'B1'),
    ('1005','3GCUKREC6GG227814',2016,'Chevrolet','Silverado 1500','LT 4x4','Crew Cab','Black',128900,'available',95,98,'auction',17500,450,'paid',21995,'Front line'),
    ('1006','5NPD84LF2KH409771',2019,'Hyundai','Elantra','SEL','Sedan','Red',72110,'available',4,6,'online_auction',9800,350,'unpaid',13495,'B4'),
    ('1007','1C4RJFAG8JC318045',2018,'Jeep','Grand Cherokee','Laredo 4x4','SUV','White',94300,'in_recon',6,8,'auction',15400,450,'paid',NULL,'Shop'),
    ('1008','2T1BURHE5FC392166',2015,'Toyota','Corolla','LE','Sedan','Blue',132050,'in_recon',9,10,'wholesaler',6200,300,'unpaid',NULL,'Shop'),
    ('1009','3KPF24AD1ME301587',2021,'Kia','Forte','LXS','Sedan','Silver',41220,'in_transit',NULL,2,'online_auction',13600,395,'floored',NULL,NULL),
    ('1010','2HKRW2H85HH620934',2017,'Honda','CR-V','EX AWD','SUV','Gray',99870,'in_transit',NULL,1,'auction',15900,395,'unpaid',NULL,NULL),
    ('1011','1FMCU0GX0EUB71205',2014,'Ford','Escape','SE','SUV','Black',141800,'hold',33,35,'auction',5400,300,'paid',9995,'C2'),
    ('1012','2C4RDGCG4GR145578',2016,'Dodge','Grand Caravan','SXT','Minivan','Silver',118600,'pending_sale',52,52,'street_purchase',7100,0,'paid',11495,'C1')
  ) AS t(stock, vin, yr, make, model, trim, body, color, miles, status, recv, bought, source, price, fee, paid, list, lot)
  LOOP
    INSERT INTO master.vehicle (vin, model_year, make, model, trim, body_style, exterior_color, fuel_type)
    VALUES (r.vin, r.yr, r.make, r.model, r.trim, r.body, r.color, 'gas') RETURNING id INTO veh;

    INSERT INTO sales.vehicle_acquisition (dealership_id, vehicle_id, source, seller_vendor_id, auction_name,
                                           purchase_date, purchase_price, buyer_fee, odometer, arbitration_deadline, paid_status)
    VALUES (d, veh, r.source,
            CASE r.source WHEN 'auction' THEN v_auction WHEN 'online_auction' THEN v_online WHEN 'wholesaler' THEN v_wholesale END,
            CASE r.source WHEN 'auction' THEN 'Lone Star Auto Auction' WHEN 'online_auction' THEN 'Capitol Online Auctions' END,
            CURRENT_DATE - r.bought, r.price, r.fee, r.miles,
            CASE WHEN r.source IN ('auction', 'online_auction') THEN CURRENT_DATE - r.bought + 7 END, r.paid)
    RETURNING id INTO acq;

    cost := r.price + r.fee;
    INSERT INTO sales.inventory_unit (dealership_id, vehicle_id, acquisition_id, stock_number, status, lot_location,
                                      keys_count, odometer_in, received_date, base_cost, list_price, min_price, photos_count,
                                      floorplan_lender_id, floorplan_amount, floorplan_start_date, floorplan_curtailment_due,
                                      listed_online_at)
    VALUES (d, veh, acq, r.stock, r.status, r.lot, 2, r.miles, CURRENT_DATE - r.recv, cost, r.list,
            r.list - 1000, CASE WHEN r.list IS NULL THEN 0 ELSE 24 END,
            CASE WHEN r.paid = 'floored' THEN floor_lender END,
            CASE WHEN r.paid = 'floored' THEN cost END,
            CASE WHEN r.paid = 'floored' THEN CURRENT_DATE - r.bought END,
            CASE WHEN r.paid = 'floored' THEN CURRENT_DATE - r.bought + 90 END,
            CASE WHEN r.list IS NOT NULL THEN now() - make_interval(days => r.recv) END)
    RETURNING id INTO unit;
    -- the price-history trigger stamped "now"; the car was priced when it arrived
    UPDATE sales.inventory_price_history SET changed_at = now() - make_interval(days => r.recv) WHERE inventory_unit_id = unit;

    credit_code := CASE r.paid WHEN 'paid' THEN 'BANK' WHEN 'floored' THEN 'FLOORPLAN_PAYABLE' ELSE 'AUCTION_PAYABLE' END;
    INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
    VALUES (d, 'PURCHASE', CURRENT_DATE - r.bought, 'vehicle_acquisition', acq, 'Purchase stock #' || r.stock)
    RETURNING id INTO entry;
    INSERT INTO platform.accounting_line (entry_id, posting_code, control_number, debit, credit) VALUES
      (entry, 'VEHICLE_INVENTORY', r.stock, cost, 0),
      (entry, credit_code, r.stock, 0, cost);
  END LOOP;

  -- costs added after purchase: transport, tires, detail (vendor bills, posted to the books)
  FOR r IN SELECT * FROM (VALUES
    ('1001','transport','Auction to lot',            v_transport, 175.00, 13),
    ('1001','detail',   'Full detail',               v_detail,    189.00, 11),
    ('1002','recon',    'Front brakes and rotors',   v_tires,     412.50, 45),
    ('1002','detail',   'Full detail',               v_detail,    189.00, 44),
    ('1003','recon',    '4 tires, alignment',        v_tires,     986.00, 72),
    ('1003','detail',   'Full detail, headlight restore', v_detail, 265.00, 70),
    ('1004','inspection','State inspection',         NULL,         25.50, 27),
    ('1005','recon',    'Rear shocks, wiper blades', v_tires,     538.75, 93),
    ('1005','transport','Auction to lot',            v_transport, 225.00, 96),
    ('1007','transport','Auction to lot',            v_transport, 175.00, 7),
    ('1011','recon',    'Battery and serpentine belt', v_tires,   311.20, 31),
    ('1012','detail',   'Interior shampoo',          v_detail,    145.00, 50)
  ) AS t(stock, cost_type, descr, vendor, amount, ago)
  LOOP
    SELECT id INTO unit FROM sales.inventory_unit WHERE dealership_id = d AND stock_number = r.stock;
    -- 'detail' isn't a cost type of its own: it's recon work
    INSERT INTO sales.inventory_cost_entry (inventory_unit_id, cost_type, description, amount, vendor_id, posted_at)
    VALUES (unit, CASE r.cost_type WHEN 'detail' THEN 'recon' ELSE r.cost_type END, r.descr, r.amount, r.vendor,
            now() - make_interval(days => r.ago))
    RETURNING id INTO acq;
    INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
    VALUES (d, 'RECON', CURRENT_DATE - r.ago, 'inventory_cost_entry', acq, r.descr || ', stock #' || r.stock)
    RETURNING id INTO entry;
    INSERT INTO platform.accounting_line (entry_id, posting_code, control_number, debit, credit) VALUES
      (entry, 'VEHICLE_INVENTORY', r.stock, r.amount, 0),
      (entry, CASE WHEN r.vendor IS NULL THEN 'BANK' ELSE 'VENDOR_PAYABLE' END, r.stock, 0, r.amount);
  END LOOP;

  -- price drops on the aged trucks
  FOR r IN SELECT * FROM (VALUES ('1003', 23995, 44), ('1003', 22995, 14), ('1005', 20495, 60), ('1005', 19995, 30))
             AS t(stock, price, ago) LOOP
    UPDATE sales.inventory_unit SET list_price = r.price, min_price = r.price - 1000
     WHERE dealership_id = d AND stock_number = r.stock RETURNING id INTO unit;
    UPDATE sales.inventory_price_history SET changed_at = now() - make_interval(days => r.ago)
     WHERE inventory_unit_id = unit AND list_price = r.price;
  END LOOP;

  -- auto-numbering continues after the demo stock numbers
  INSERT INTO platform.document_counter (dealership_id, doc_type, next_value) VALUES (d, 'stock', 1013)
  ON CONFLICT (dealership_id, doc_type) DO UPDATE SET next_value = GREATEST(platform.document_counter.next_value, 1013);
END $$;

COMMIT;
\echo 'demo inventory loaded'
