-- =============================================================================
-- DM Samurai DMS — 90 Views: the queries behind the app's screens and reports
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Inventory
-- -----------------------------------------------------------------------------

-- Total cost of a unit: acquisition + completed recon.
CREATE VIEW inv.v_unit_cost AS
SELECT u.id AS inventory_unit_id,
       u.acquisition_cost,
       coalesce(sum(r.actual_cost) FILTER (WHERE r.status = 'done'), 0) AS recon_cost,
       u.acquisition_cost + coalesce(sum(r.actual_cost) FILTER (WHERE r.status = 'done'), 0) AS total_cost
  FROM inv.inventory_unit u
  LEFT JOIN inv.recon_item r ON r.inventory_unit_id = u.id
 GROUP BY u.id;

-- The Inventory screen's table.
CREATE VIEW inv.v_inventory_list AS
SELECT u.id,
       u.rooftop_id,
       u.stock_number,
       u.condition,
       u.status,
       v.vin,
       right(v.vin, 8)                                   AS vin_last8,
       v.model_year, v.make, v.model, v.trim,
       concat_ws(' ', v.model_year, v.make, v.model, v.trim) AS vehicle_description,
       v.exterior_color,
       u.odometer,
       u.in_stock_on,
       CASE WHEN u.in_stock_on IS NOT NULL AND u.status IN ('in_recon','available','hold')
            THEN current_date - u.in_stock_on END        AS days_in_stock,
       -- Status shown in the Age column badge
       CASE
         WHEN u.status IN ('ordered','in_transit') THEN 'In transit'
         WHEN u.status IN ('sold','delivered')     THEN 'Sold'
         WHEN u.status = 'hold'                    THEN 'Hold'
         WHEN current_date - u.in_stock_on = 1 THEN '1 day'
         ELSE (current_date - u.in_stock_on) || ' days'
       END                                               AS age_label,
       CASE
         WHEN u.status IN ('ordered','in_transit')  THEN 'info'
         WHEN u.status IN ('sold','delivered')      THEN 'success'
         WHEN current_date - u.in_stock_on > 60     THEN 'danger'
         WHEN current_date - u.in_stock_on > 30     THEN 'warning'
         ELSE 'neutral'
       END                                               AS age_tone,
       coalesce(u.internet_price, u.list_price)          AS price,
       u.msrp,
       c.total_cost,
       (SELECT url FROM inv.unit_photo p WHERE p.inventory_unit_id = u.id AND p.is_primary) AS photo_url
  FROM inv.inventory_unit u
  JOIN inv.vehicle v ON v.id = u.vehicle_id
  JOIN inv.v_unit_cost c ON c.inventory_unit_id = u.id;
COMMENT ON VIEW inv.v_inventory_list IS 'Rows for the Inventory screen and vehicle cards. age_tone maps to badge theme: neutral ≤30 days, warning 31–60, danger 61+.';

-- KPI tiles on the Inventory screen.
CREATE VIEW inv.v_inventory_kpis AS
WITH stock AS (
  SELECT rooftop_id,
         count(*) FILTER (WHERE status IN ('in_recon','available','hold'))                                  AS units_in_stock,
         count(*) FILTER (WHERE status IN ('in_recon','available','hold') AND current_date - in_stock_on > 60) AS units_over_60_days,
         count(*) FILTER (WHERE status IN ('ordered','in_transit'))                                          AS units_in_transit
    FROM inv.inventory_unit GROUP BY rooftop_id
), sales30 AS (
  SELECT d.rooftop_id, count(*) AS retail_units_30d
    FROM sales.deal d
   WHERE d.sale_type = 'retail' AND d.stage IN ('funded','delivered')
     AND d.contract_date >= current_date - 30
   GROUP BY d.rooftop_id
)
SELECT s.rooftop_id, s.units_in_stock, s.units_over_60_days, s.units_in_transit,
       coalesce(x.retail_units_30d, 0) AS retail_units_30d,
       CASE WHEN coalesce(x.retail_units_30d, 0) = 0 THEN NULL
            ELSE round(s.units_in_stock / (x.retail_units_30d / 30.0)) END AS days_supply
  FROM stock s LEFT JOIN sales30 x USING (rooftop_id);
COMMENT ON VIEW inv.v_inventory_kpis IS 'Days supply = units in stock ÷ average retail units sold per day over the last 30 days.';

-- -----------------------------------------------------------------------------
-- Sales
-- -----------------------------------------------------------------------------

-- Every money figure on the Deal screen's summary card, plus gross.
CREATE VIEW sales.v_deal_summary AS
WITH t AS (SELECT deal_id, sum(allowance) allowance, sum(acv) acv, sum(payoff_amount) payoff FROM sales.deal_trade GROUP BY deal_id),
     f AS (SELECT deal_id,
                  sum(amount) FILTER (WHERE fee_type = 'doc')  AS doc_fee,
                  sum(amount) FILTER (WHERE is_government)     AS government_fees,
                  sum(amount) FILTER (WHERE fee_type = 'other_dealer') AS other_dealer_fees
             FROM sales.deal_fee GROUP BY deal_id),
     r AS (SELECT deal_id, sum(amount) FILTER (WHERE rebate_type <> 'dealer_cash') AS customer_rebates FROM sales.deal_rebate GROUP BY deal_id),
     a AS (SELECT deal_id, sum(price) price, sum(cost) cost FROM sales.deal_addon GROUP BY deal_id),
     p AS (SELECT deal_id, sum(price) price, sum(cost) cost FROM sales.deal_fi_product WHERE status = 'sold' GROUP BY deal_id),
     w AS (SELECT deal_id, sum(cost) cost FROM sales.we_owe GROUP BY deal_id)
SELECT d.id AS deal_id,
       d.rooftop_id,
       d.deal_number,
       d.stage,
       d.deal_type,
       d.selling_price,
       d.dealer_discount,
       coalesce(a.price, 0)              AS addons_total,
       coalesce(t.allowance, 0)          AS trade_allowance,
       coalesce(t.payoff, 0)             AS trade_payoff,
       coalesce(f.doc_fee, 0)            AS doc_fee,
       coalesce(f.government_fees, 0)   AS government_fees,
       d.tax_amount,
       d.tax_amount + coalesce(f.government_fees, 0) AS tax_and_title,
       coalesce(r.customer_rebates, 0)   AS rebates,
       d.cash_down,
       coalesce(p.price, 0)              AS fi_products_total,
       -- What the customer owes / finances
       d.selling_price - d.dealer_discount + coalesce(a.price,0)
         - coalesce(t.allowance,0) + coalesce(t.payoff,0)
         + coalesce(f.doc_fee,0) + coalesce(f.government_fees,0) + coalesce(f.other_dealer_fees,0)
         + d.tax_amount + coalesce(p.price,0)
         - coalesce(r.customer_rebates,0) - d.cash_down                AS amount_financed,
       d.apr, d.buy_rate, d.term_months, d.payment_amount,
       -- Gross
       c.total_cost                                                     AS vehicle_cost,
       coalesce(t.allowance,0) - coalesce(t.acv,0)                      AS trade_overallowance,
       d.selling_price - d.dealer_discount - c.total_cost
         + coalesce(a.price,0) - coalesce(a.cost,0)
         - (coalesce(t.allowance,0) - coalesce(t.acv,0))
         - coalesce(w.cost,0)                                           AS front_gross,
       coalesce(p.price,0) - coalesce(p.cost,0) + d.finance_reserve     AS back_gross
  FROM sales.deal d
  JOIN inv.v_unit_cost c ON c.inventory_unit_id = d.inventory_unit_id
  LEFT JOIN t ON t.deal_id = d.id
  LEFT JOIN f ON f.deal_id = d.id
  LEFT JOIN r ON r.deal_id = d.id
  LEFT JOIN a ON a.deal_id = d.id
  LEFT JOIN p ON p.deal_id = d.id
  LEFT JOIN w ON w.deal_id = d.id;
COMMENT ON VIEW sales.v_deal_summary IS 'Front gross = price − discount − unit cost + add-on profit − trade over-allowance − we-owe cost (doc fee excluded). Back gross = F&I product profit + finance reserve.';

-- The deal pipeline table (Deal · Customer · Vehicle · Stage · Salesperson · Front gross).
CREATE VIEW sales.v_deal_pipeline AS
SELECT d.id AS deal_id,
       d.rooftop_id,
       d.deal_number,
       concat_ws(' ', b.first_name, b.last_name) AS customer_name,
       concat_ws(' ', v.model_year, v.model, v.trim) AS vehicle,
       u.stock_number,
       d.stage,
       CASE
         WHEN d.stage = 'contracting' AND EXISTS (
              SELECT 1 FROM sales.lender_submission ls
               WHERE ls.deal_id = d.id AND ls.contract_status = 'rejected') THEN 'Contract rejected'
         WHEN d.stage = 'fi' THEN 'In F&I'
         ELSE initcap(replace(d.stage, '_', ' '))
       END AS stage_label,
       CASE
         WHEN d.stage IN ('funded','delivered') THEN 'success'
         WHEN d.stage IN ('voided','unwound') THEN 'danger'
         WHEN d.stage = 'contracting' AND EXISTS (
              SELECT 1 FROM sales.lender_submission ls
               WHERE ls.deal_id = d.id AND ls.contract_status = 'rejected') THEN 'danger'
         WHEN d.stage IN ('fi','contracting','credit_app') THEN 'warning'
         ELSE 'neutral'
       END AS stage_tone,
       sp.display_name AS salesperson,
       s.front_gross,
       s.back_gross,
       d.created_at
  FROM sales.deal d
  JOIN crm.customer b ON b.id = d.buyer_id
  JOIN inv.inventory_unit u ON u.id = d.inventory_unit_id
  JOIN inv.vehicle v ON v.id = u.vehicle_id
  LEFT JOIN core.app_user sp ON sp.id = d.salesperson_id
  JOIN sales.v_deal_summary s ON s.deal_id = d.id;

-- Contracts in transit: delivered/contracted finance deals not yet funded.
CREATE VIEW sales.v_contracts_in_transit AS
SELECT d.rooftop_id, d.deal_number, l.name AS lender, d.contract_date,
       current_date - d.contract_date AS days_out,
       s.amount_financed
  FROM sales.deal d
  JOIN sales.v_deal_summary s ON s.deal_id = d.id
  LEFT JOIN core.lender l ON l.id = d.lender_id
 WHERE d.deal_type IN ('finance','lease')
   AND d.contract_date IS NOT NULL
   AND d.funded_at IS NULL
   AND d.stage NOT IN ('voided','unwound');

-- Sales KPI tiles (month to date).
CREATE VIEW sales.v_sales_kpis_mtd AS
SELECT d.rooftop_id,
       count(*)                                    AS units_sold_mtd,
       round(avg(s.front_gross), 2)                AS front_gross_per_unit,
       round(avg(s.back_gross), 2)                 AS back_gross_per_unit,
       sum(s.front_gross + s.back_gross)           AS total_gross_mtd
  FROM sales.deal d
  JOIN sales.v_deal_summary s ON s.deal_id = d.id
 WHERE d.stage IN ('funded','delivered')
   AND d.contract_date >= date_trunc('month', current_date)
 GROUP BY d.rooftop_id;

-- -----------------------------------------------------------------------------
-- Service
-- -----------------------------------------------------------------------------
CREATE VIEW svc.v_ro_totals AS
WITH j AS (
  SELECT ro_job.repair_order_id, ro_job.pay_type,
         sum(ro_job.labor_amount) AS labor, sum(ro_job.hours_sold) AS hours
    FROM svc.ro_job WHERE status <> 'declined' GROUP BY 1, 2
), p AS (
  SELECT jb.repair_order_id, jb.pay_type,
         round(sum(rp.quantity * rp.unit_price), 2) AS parts_sale, round(sum(rp.quantity * rp.unit_cost), 2) AS parts_cost
    FROM svc.ro_part rp JOIN svc.ro_job jb ON jb.id = rp.ro_job_id
   WHERE jb.status <> 'declined' GROUP BY 1, 2
), s AS (
  SELECT jb.repair_order_id, sum(sb.price) price, sum(sb.cost) cost
    FROM svc.ro_sublet sb JOIN svc.ro_job jb ON jb.id = sb.ro_job_id
   WHERE jb.status <> 'declined' GROUP BY 1
)
SELECT ro.id AS repair_order_id, ro.rooftop_id, ro.ro_number, ro.status,
       coalesce(sum(j.labor) FILTER (WHERE j.pay_type = 'customer'), 0)  AS customer_labor,
       coalesce(sum(j.labor) FILTER (WHERE j.pay_type = 'warranty'), 0)  AS warranty_labor,
       coalesce(sum(j.labor) FILTER (WHERE j.pay_type = 'internal'), 0)  AS internal_labor,
       coalesce(sum(j.hours), 0)                                          AS hours_sold,
       coalesce((SELECT sum(parts_sale) FROM p WHERE p.repair_order_id = ro.id), 0) AS parts_sale,
       coalesce((SELECT sum(parts_cost) FROM p WHERE p.repair_order_id = ro.id), 0) AS parts_cost,
       coalesce((SELECT price FROM s WHERE s.repair_order_id = ro.id), 0) AS sublet_sale,
       ro.shop_supplies + ro.hazmat_fee AS fees,
       ro.discount_amount,
       ro.tax_amount,
       coalesce(sum(j.labor), 0)
         + coalesce((SELECT sum(parts_sale) FROM p WHERE p.repair_order_id = ro.id), 0)
         + coalesce((SELECT price FROM s WHERE s.repair_order_id = ro.id), 0)
         + ro.shop_supplies + ro.hazmat_fee - ro.discount_amount + ro.tax_amount AS ro_total
  FROM svc.repair_order ro
  LEFT JOIN j ON j.repair_order_id = ro.id
 GROUP BY ro.id;

-- Technician productivity: flag hours sold vs. clock hours worked on jobs.
CREATE VIEW svc.v_tech_efficiency AS
SELECT e.id AS technician_id, e.rooftop_id,
       e.first_name || ' ' || e.last_name AS technician,
       date_trunc('week', tt.clock_in)::date AS week_of,
       round(sum(extract(epoch FROM (coalesce(tt.clock_out, now()) - tt.clock_in)) / 3600)::numeric, 2) AS clock_hours,
       (SELECT coalesce(sum(j.hours_sold), 0) FROM svc.ro_job j
          JOIN svc.repair_order ro ON ro.id = j.repair_order_id
         WHERE j.technician_id = e.id AND j.status = 'completed'
           AND date_trunc('week', ro.opened_at) = date_trunc('week', min(tt.clock_in))) AS flag_hours
  FROM hr.employee e
  JOIN svc.tech_time tt ON tt.technician_id = e.id
 GROUP BY e.id, date_trunc('week', tt.clock_in);

-- -----------------------------------------------------------------------------
-- Accounting
-- -----------------------------------------------------------------------------
CREATE VIEW acct.v_trial_balance AS
SELECT a.rooftop_id, a.account_number, a.name, a.account_type,
       coalesce(sum(l.debit), 0)  AS total_debits,
       coalesce(sum(l.credit), 0) AS total_credits,
       CASE WHEN a.normal_balance = 'debit'
            THEN coalesce(sum(l.debit), 0) - coalesce(sum(l.credit), 0)
            ELSE coalesce(sum(l.credit), 0) - coalesce(sum(l.debit), 0) END AS balance
  FROM acct.gl_account a
  LEFT JOIN acct.journal_line l ON l.gl_account_id = a.id
 GROUP BY a.id;

-- Schedule for any control account: open balance by control number (stock #, deal #…).
CREATE VIEW acct.v_control_schedule AS
SELECT a.rooftop_id, a.account_number, a.name AS account_name, l.control_number,
       CASE WHEN a.normal_balance = 'debit' THEN sum(l.debit) - sum(l.credit)
            ELSE sum(l.credit) - sum(l.debit) END AS balance,
       min(e.posting_date) AS first_posted, max(e.posting_date) AS last_posted
  FROM acct.journal_line l
  JOIN acct.gl_account a ON a.id = l.gl_account_id
  JOIN acct.journal_entry e ON e.id = l.journal_entry_id
 WHERE a.is_control
 GROUP BY a.rooftop_id, a.account_number, a.name, a.normal_balance, l.control_number
HAVING sum(l.debit) - sum(l.credit) <> 0;

-- -----------------------------------------------------------------------------
-- CRM
-- -----------------------------------------------------------------------------
CREATE VIEW crm.v_lead_response AS
SELECT l.rooftop_id, ls.name AS source, l.id AS lead_id, l.status,
       l.received_at, l.first_response_at,
       round(extract(epoch FROM (l.first_response_at - l.received_at)) / 60) AS minutes_to_first_response
  FROM crm.lead l LEFT JOIN crm.lead_source ls ON ls.id = l.lead_source_id;
