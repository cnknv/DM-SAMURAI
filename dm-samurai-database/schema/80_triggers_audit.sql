-- =============================================================================
-- DM Samurai DMS — 80 Business triggers and audit trail
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Audit log
-- -----------------------------------------------------------------------------
CREATE TABLE audit.change_log (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  table_name  text NOT NULL,
  row_id      bigint,
  action      text NOT NULL CHECK (action IN ('INSERT','UPDATE','DELETE')),
  changed_by  bigint,                 -- from SET app.user_id
  changed_at  timestamptz NOT NULL DEFAULT now(),
  old_row     jsonb,
  new_row     jsonb,
  changed_fields text[]
);
CREATE INDEX change_log_row_idx ON audit.change_log (table_name, row_id, changed_at DESC);
COMMENT ON TABLE audit.change_log IS 'Who changed what and when on sensitive tables (deals, prices, customers, GL, payroll). Insert-only.';

CREATE OR REPLACE FUNCTION audit.log_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, audit AS $$
DECLARE
  v_old jsonb; v_new jsonb; v_fields text[];
BEGIN
  IF TG_OP IN ('UPDATE','DELETE') THEN v_old := to_jsonb(OLD); END IF;
  IF TG_OP IN ('INSERT','UPDATE') THEN v_new := to_jsonb(NEW); END IF;
  IF TG_OP = 'UPDATE' THEN
    SELECT array_agg(k ORDER BY k) INTO v_fields
      FROM jsonb_object_keys(v_new) k
     WHERE k <> 'updated_at' AND v_new -> k IS DISTINCT FROM v_old -> k;
    IF v_fields IS NULL THEN RETURN NEW; END IF;   -- nothing meaningful changed
  END IF;
  INSERT INTO audit.change_log (table_name, row_id, action, changed_by, old_row, new_row, changed_fields)
  VALUES (TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
          coalesce((v_new ->> 'id')::bigint, (v_old ->> 'id')::bigint),
          TG_OP,
          nullif(current_setting('app.user_id', true), '')::bigint,
          v_old, v_new, v_fields);
  RETURN coalesce(NEW, OLD);
END $$;

-- Credit applications are audited without the encrypted SSN in the log.
CREATE OR REPLACE FUNCTION audit.log_credit_app() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, audit AS $$
BEGIN
  INSERT INTO audit.change_log (table_name, row_id, action, changed_by, old_row, new_row)
  VALUES ('sales.credit_application', coalesce(NEW.id, OLD.id), TG_OP,
          nullif(current_setting('app.user_id', true), '')::bigint,
          CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) - 'ssn_encrypted' END,
          CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) - 'ssn_encrypted' END);
  RETURN coalesce(NEW, OLD);
END $$;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'sales.deal','sales.deal_trade','sales.deal_fee','sales.deal_rebate','sales.deal_addon',
    'sales.deal_fi_product','sales.lender_submission',
    'inv.inventory_unit','crm.customer',
    'acct.journal_entry','acct.journal_line','acct.receipt','acct.vendor_invoice','acct.vendor_payment',
    'hr.employee','hr.deal_commission','hr.payroll_item','hr.time_punch',
    'core.app_user','core.user_rooftop_role'
  ] LOOP
    EXECUTE format('CREATE TRIGGER audit_%s AFTER INSERT OR UPDATE OR DELETE ON %s FOR EACH ROW EXECUTE FUNCTION audit.log_change()',
                   replace(t, '.', '_'), t);
  END LOOP;
END $$;

CREATE TRIGGER audit_sales_credit_application
  AFTER INSERT OR UPDATE OR DELETE ON sales.credit_application
  FOR EACH ROW EXECUTE FUNCTION audit.log_credit_app();

-- -----------------------------------------------------------------------------
-- Inventory: price history
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION inv.record_price_change() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.list_price IS DISTINCT FROM OLD.list_price THEN
    INSERT INTO inv.price_change (inventory_unit_id, price_field, old_price, new_price, changed_by)
    VALUES (NEW.id, 'list_price', OLD.list_price, NEW.list_price, core.current_user_id());
  END IF;
  IF NEW.internet_price IS DISTINCT FROM OLD.internet_price THEN
    INSERT INTO inv.price_change (inventory_unit_id, price_field, old_price, new_price, changed_by)
    VALUES (NEW.id, 'internet_price', OLD.internet_price, NEW.internet_price, core.current_user_id());
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER inventory_unit_price_history
  AFTER UPDATE OF list_price, internet_price ON inv.inventory_unit
  FOR EACH ROW EXECUTE FUNCTION inv.record_price_change();

-- -----------------------------------------------------------------------------
-- Parts: apply stock movements to on-hand quantity and average cost
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION parts.apply_stock_movement() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  v_qty numeric; v_cost numeric;
BEGIN
  SELECT qty_on_hand, unit_cost INTO v_qty, v_cost FROM parts.part WHERE id = NEW.part_id FOR UPDATE;
  UPDATE parts.part SET
    qty_on_hand = v_qty + NEW.quantity,
    -- moving-average cost on receipts
    unit_cost = CASE WHEN NEW.movement_type IN ('receipt','transfer_in') AND v_qty + NEW.quantity > 0
                     THEN round(((greatest(v_qty,0) * v_cost) + (NEW.quantity * NEW.unit_cost)) / (greatest(v_qty,0) + NEW.quantity), 2)
                     ELSE unit_cost END,
    last_received_on = CASE WHEN NEW.movement_type = 'receipt' THEN NEW.occurred_at::date ELSE last_received_on END,
    last_sold_on     = CASE WHEN NEW.movement_type IN ('ro_issue','counter_sale') THEN NEW.occurred_at::date ELSE last_sold_on END
  WHERE id = NEW.part_id;
  RETURN NEW;
END $$;
CREATE TRIGGER stock_movement_apply
  AFTER INSERT ON parts.stock_movement
  FOR EACH ROW EXECUTE FUNCTION parts.apply_stock_movement();

-- Stock movements are a ledger: no edits or deletes, post a correcting movement instead.
CREATE OR REPLACE FUNCTION core.forbid_change() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION '% rows cannot be changed or deleted; post a correcting row instead', TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME
    USING ERRCODE = 'check_violation';
END $$;
CREATE TRIGGER stock_movement_immutable BEFORE UPDATE OR DELETE ON parts.stock_movement
  FOR EACH ROW EXECUTE FUNCTION core.forbid_change();
CREATE TRIGGER change_log_immutable BEFORE UPDATE OR DELETE ON audit.change_log
  FOR EACH ROW EXECUTE FUNCTION core.forbid_change();

-- -----------------------------------------------------------------------------
-- Deals: keep the inventory unit's status in step with the deal stage
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION sales.sync_unit_status() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.stage IS NOT DISTINCT FROM OLD.stage THEN
    RETURN NEW;
  END IF;
  IF NEW.stage = 'contracting' THEN
    UPDATE inv.inventory_unit SET status = 'hold'
     WHERE id = NEW.inventory_unit_id AND status IN ('available','in_recon');
  ELSIF NEW.stage = 'funded' THEN
    UPDATE inv.inventory_unit SET status = 'sold', sold_on = coalesce(NEW.contract_date, current_date)
     WHERE id = NEW.inventory_unit_id AND status NOT IN ('delivered');
  ELSIF NEW.stage = 'delivered' THEN
    UPDATE inv.inventory_unit SET status = 'delivered', sold_on = coalesce(sold_on, NEW.contract_date, current_date)
     WHERE id = NEW.inventory_unit_id;
  ELSIF NEW.stage IN ('voided','unwound') THEN
    UPDATE inv.inventory_unit SET status = 'available', sold_on = NULL
     WHERE id = NEW.inventory_unit_id AND status IN ('hold','sold','delivered');
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER deal_sync_unit_status
  AFTER INSERT OR UPDATE OF stage ON sales.deal
  FOR EACH ROW EXECUTE FUNCTION sales.sync_unit_status();

-- -----------------------------------------------------------------------------
-- updated_at on every table that has the column
-- -----------------------------------------------------------------------------
DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT table_schema, table_name FROM information_schema.columns
     WHERE column_name = 'updated_at'
       AND table_schema IN ('core','inv','crm','parts','svc','sales','acct','hr')
  LOOP
    EXECUTE format('CREATE TRIGGER touch_updated_at BEFORE UPDATE ON %I.%I FOR EACH ROW EXECUTE FUNCTION core.touch_updated_at()',
                   r.table_schema, r.table_name);
  END LOOP;
END $$;
