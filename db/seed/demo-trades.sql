-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Demo trade-ins, on top of demo.sql and demo-deals.sql (load all with ./db/seed/load-demo.sh).
-- Not a migration: real installs never get it. Names and VINs are made up.
--   * 4 more cars bought and sold, each with a trade-in, posted exactly like the deal desk's finalize:
--     a trade with a payoff, negative equity with over-allowance, a straight cash-deal trade, and an
--     under-allowance trade that is still in recon. The other trades are priced and for sale.
--   * an open quote with a trade a manager hasn't appraised yet (no ACV), with negative equity
-- Kept separate from demo-deals.sql so it can be added to a dealership that already has the demo deals
-- (finalized deals and posted entries are never edited).
\set ON_ERROR_STOP 1
BEGIN;
SELECT set_config('seed.dealership_id', :'dealership_id', true);

DO $$
DECLARE
  d uuid := current_setting('seed.dealership_id')::uuid;
  org uuid; doc_fee numeric; tax_rate numeric; state char(2); seller uuid; v_auction uuid; floor_lender uuid;
  r record; veh uuid; acq uuid; unit uuid; entry uuid; deal uuid; buyer uuid; lender uuid;
  t_veh uuid; t_acq uuid; t_unit uuid; t_stock text;
  cost numeric; vehicle numeric; gov numeric := 84.75; taxable numeric; tax numeric; total numeric;
  paid numeric; financed numeric; over numeric; pay numeric; mrate numeric; deal_no text;
BEGIN
  SELECT organization_id, coalesce(default_doc_fee, 0), coalesce(sales_tax_rate, 0), dealership.state
    INTO org, doc_fee, tax_rate, state FROM platform.dealership WHERE id = d;
  IF org IS NULL THEN RAISE EXCEPTION 'dealership % not found', d; END IF;
  IF NOT EXISTS (SELECT 1 FROM master.customer WHERE dealership_id = d AND customer_number = 'C1001') THEN
    RAISE EXCEPTION 'load demo-deals.sql first';
  END IF;
  IF EXISTS (SELECT 1 FROM master.vehicle WHERE vin = '2HGFB2F59CH512340') THEN
    RAISE EXCEPTION 'demo trade-ins are already loaded';
  END IF;
  PERFORM set_config('app.dealership_id', d::text, true);

  SELECT u.id INTO seller FROM platform.app_user u JOIN platform.user_role ur ON ur.user_id = u.id AND ur.dealership_id = d
   ORDER BY u.created_at LIMIT 1;
  SELECT id INTO v_auction FROM master.vendor WHERE organization_id = org AND vendor_number = 'V-1001';
  SELECT id INTO floor_lender FROM sales.lender WHERE organization_id = org AND lender_type = 'floorplan' ORDER BY name LIMIT 1;

  FOR r IN SELECT * FROM (VALUES
    -- the car sold: stock, vin, year, make, model, trim, body, color, miles in, bought (days ago), sold (days ago),
    -- purchase price, buyer fee, floored?, list, sold for, deal type, buyer, down (NULL = cash deal pays the rest),
    -- lender, apr, term, lender discount, paid by
    -- the trade: vin, year, make, model, trim, body, color, miles, allowance, ACV, payoff, owed to, list price (NULL = in recon)
    ('0987','2T1BURHE0JC043512',2018,'Toyota','Corolla','SE','Sedan','Silver',      61200, 70, 47, 10400, 350, false, 14995, 14495,
     'outside_finance','C1001', 1000::numeric,'Capital Area Credit Union', 7.49, 60,   0::numeric,'cash',
     '2HGFB2F59CH512340',2012,'Honda','Civic','LX','Sedan','Blue',              142300,  4500::numeric,  3800::numeric,  1850.00::numeric,'Bluebonnet Federal Credit Union', 6995),
    ('0988','1FMCU9GD5JUA21877',2018,'Ford','Escape','SE','SUV','White',             69800, 58, 36, 11800, 395, true,  16495, 15995,
     'outside_finance','C1009', 1500,'Lonestar Auto Credit',     16.90, 60, 495,'card',
     '1N4AL2AP8AN417735',2010,'Nissan','Altima','2.5 S','Sedan','Gray',         171400,  2500,  1600,  4120.35,'Sun Belt Auto Finance', 4995),
    ('0989','5NPE34AF4JH620915',2018,'Hyundai','Sonata','SEL','Sedan','Black',       55300, 50, 25,  9700, 350, false, 14495, 14495,
     'cash',           'C1012', NULL,NULL,                       NULL, NULL,   0,'check',
     '4T1BF1FK5DU274561',2013,'Toyota','Camry','SE','Sedan','Red',              131200,  5000,  5000,     0, NULL, 7995),
    ('0990','1GCVKREC6HZ238104',2017,'Chevrolet','Silverado 1500','LT 4x4','Crew Cab','Black', 98200, 30, 4, 22500, 450, false, 28995, 27995,
     'outside_finance','C1003', 5000,'First Hill Country Bank',   7.99, 72,   0,'ach',
     '1FTFX1EF4EKD63218',2014,'Ford','F-150','XLT 4x4','Crew Cab','Blue',      148900,  9000,  9500,     0, NULL, NULL)
  ) AS t(stock, vin, yr, make, model, trim, body, color, miles, bought, sold, price, fee, floored, list, sell,
         dtype, cust, down, lender_name, apr, term, ldisc, method,
         t_vin, t_yr, t_make, t_model, t_trim, t_body, t_color, t_miles, allowance, acv, payoff, payoff_lender, t_list)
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

    -- the sale, as @dmsamurai/shared/deal computes it: Texas taxes the price minus the trade allowance
    vehicle := r.sell;
    taxable := greatest(0, vehicle - r.allowance);
    tax := round(taxable * tax_rate / 100, 2);
    total := vehicle + doc_fee + gov + tax;
    paid := coalesce(r.down, total - r.allowance + r.payoff);          -- cash deals collect the rest
    financed := CASE WHEN r.dtype = 'outside_finance' THEN total - r.allowance + r.payoff - paid END;
    over := r.allowance - r.acv;                                         -- over-allowance comes off the gross
    SELECT id INTO buyer FROM master.customer WHERE dealership_id = d AND customer_number = r.cust;
    SELECT id INTO lender FROM sales.lender WHERE organization_id = org AND name = r.lender_name;
    deal_no := 'D' || platform.next_document_number('deal');

    INSERT INTO sales.deal (dealership_id, deal_number, deal_type, status, inventory_unit_id, buyer_id, salesperson_id,
                            selling_price, discount, total_down, taxable_amount, sales_tax_rate, sales_tax, tax_jurisdiction,
                            amount_financed, odometer_out, odometer_status, buyers_guide_type, vehicle_cost_snapshot,
                            front_gross, back_gross, contract_date, delivered_at, finalized_at, created_at, trade_tax_credit)
    VALUES (d, deal_no, r.dtype, 'finalized', unit, buyer, seller,
            r.sell, 0, paid, taxable, tax_rate, tax, state,
            financed, r.miles + 40, 'actual', 'as_is', cost,
            vehicle + doc_fee - cost - over, -r.ldisc, CURRENT_DATE - r.sold,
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

    -- the trade goes into stock at ACV, as a trade-in from the buyer
    t_stock := platform.next_document_number('stock')::text;
    WHILE EXISTS (SELECT 1 FROM sales.inventory_unit WHERE dealership_id = d AND stock_number = t_stock) LOOP
      t_stock := platform.next_document_number('stock')::text;
    END LOOP;
    INSERT INTO master.vehicle (vin, model_year, make, model, trim, body_style, exterior_color, fuel_type)
    VALUES (r.t_vin, r.t_yr, r.t_make, r.t_model, r.t_trim, r.t_body, r.t_color, 'gas') RETURNING id INTO t_veh;
    INSERT INTO sales.vehicle_acquisition (dealership_id, vehicle_id, source, seller_customer_id, purchase_date,
                                           purchase_price, odometer, paid_status)
    VALUES (d, t_veh, 'trade_in', buyer, CURRENT_DATE - r.sold, r.acv, r.t_miles, 'paid') RETURNING id INTO t_acq;
    INSERT INTO sales.inventory_unit (dealership_id, vehicle_id, acquisition_id, stock_number, status, keys_count,
                                      odometer_in, received_date, base_cost, list_price, min_price)
    VALUES (d, t_veh, t_acq, t_stock, CASE WHEN r.t_list IS NULL THEN 'in_recon' ELSE 'available' END, 1,
            r.t_miles, CURRENT_DATE - r.sold, r.acv, r.t_list, r.t_list - 500)
    RETURNING id INTO t_unit;
    UPDATE sales.inventory_price_history SET changed_at = now() - make_interval(days => r.sold - 3) WHERE inventory_unit_id = t_unit;
    INSERT INTO sales.deal_trade_in (deal_id, vehicle_id, odometer, allowance, acv, payoff_amount, payoff_lender,
                                     payoff_good_through, resulting_inventory_unit_id)
    VALUES (deal, t_veh, r.t_miles, r.allowance, r.acv, r.payoff, r.payoff_lender,
            CASE WHEN r.payoff > 0 THEN CURRENT_DATE - r.sold + 10 END, t_unit);

    -- the sale entry, line for line as the deal desk's finalize posts it
    INSERT INTO platform.accounting_entry (dealership_id, journal_code, accounting_date, source_type, source_id, description)
    VALUES (d, 'SALES', CURRENT_DATE - r.sold, 'deal', deal,
            'Deal ' || deal_no || ', stock #' || r.stock || ', ' ||
            (SELECT CASE WHEN customer_type = 'business' THEN business_name ELSE first_name || ' ' || last_name END FROM master.customer WHERE id = buyer))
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
      ('VEHICLE_INVENTORY',    t_stock, r.acv,                                    0),
      ('VEHICLE_SALES_RETAIL', r.stock, greatest(over, 0),                        greatest(-over, 0)),
      ('TRADE_PAYOFF_PAYABLE', deal_no, 0,                                        r.payoff)
    ) AS l(code, ctl, dr, cr) WHERE dr <> 0 OR cr <> 0;
  END LOOP;

  -- ---------------- an open quote with a trade waiting for the manager's appraisal ----------------
  -- Priya Patel (C1012) comes back with her Silverado, which she owes more on than it's worth
  SELECT iu.id, iu.list_price INTO unit, vehicle FROM sales.inventory_unit iu
   WHERE iu.dealership_id = d AND iu.status = 'available' AND iu.list_price IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM sales.deal x WHERE x.inventory_unit_id = iu.id AND x.status = 'quote')
     AND NOT EXISTS (SELECT 1 FROM sales.vehicle_acquisition a WHERE a.id = iu.acquisition_id AND a.source = 'trade_in')
   ORDER BY iu.list_price DESC LIMIT 1;
  IF unit IS NOT NULL THEN
    SELECT id INTO buyer FROM master.customer WHERE dealership_id = d AND customer_number = 'C1012';
    taxable := greatest(0, vehicle - 11000);
    tax := round(taxable * tax_rate / 100, 2);
    total := vehicle + doc_fee + tax;
    INSERT INTO sales.deal (dealership_id, deal_number, deal_type, status, inventory_unit_id, buyer_id, salesperson_id,
                            selling_price, discount, total_down, taxable_amount, sales_tax_rate, sales_tax, tax_jurisdiction,
                            amount_financed, odometer_out, odometer_status, buyers_guide_type, contract_date, created_at, trade_tax_credit)
    SELECT d, 'D' || platform.next_document_number('deal'), 'outside_finance', 'quote', unit, buyer, seller,
           vehicle, 0, 1000, taxable, tax_rate, tax, state, total - 11000 + 13450.60 - 1000,
           odometer_in, 'actual', 'as_is', CURRENT_DATE, now() - interval '1 day', true
      FROM sales.inventory_unit WHERE id = unit
    RETURNING id INTO deal;
    INSERT INTO sales.deal_fee (deal_id, fee_code, description, amount) VALUES (deal, 'doc_fee', 'Documentation fee', doc_fee);
    INSERT INTO sales.deal_payment (deal_id, payment_type, method, amount, received_by) VALUES (deal, 'down_payment', 'cash', 1000, seller);
    INSERT INTO master.vehicle (vin, model_year, make, model, trim, body_style, exterior_color, fuel_type)
    VALUES ('3GCUKREC8GG184923', 2016, 'Chevrolet', 'Silverado 1500', 'LT', 'Crew Cab', 'White', 'gas') RETURNING id INTO t_veh;
    INSERT INTO sales.deal_trade_in (deal_id, vehicle_id, odometer, allowance, acv, payoff_amount, payoff_lender, payoff_good_through)
    VALUES (deal, t_veh, 121700, 11000, NULL, 13450.60, 'Sun Belt Auto Finance', CURRENT_DATE + 10);
    UPDATE sales.inventory_unit SET status = 'pending_sale' WHERE id = unit;
  END IF;
END $$;

COMMIT;
\echo 'demo trade-ins loaded'
