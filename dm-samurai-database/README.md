# DM Samurai DMS — PostgreSQL database

The full database for DM Samurai dealership management software: inventory, CRM and BDC, desking, F&I, service, parts, accounting, payroll and commissions, for one or many stores. It also includes demo data that matches the design-system screens.

- **PostgreSQL 16 or newer**: uses generated columns, `security_invoker` views and row-level security.
- **70 tables and 12 views** across 9 schemas.
- Tested on PostgreSQL 16.15: the schema and demo data load cleanly, the books balance, and every safeguard listed below was checked.

## Install

```bash
createdb dm_samurai
psql -d dm_samurai -v ON_ERROR_STOP=1 -f install.sql            # schema
psql -d dm_samurai -v ON_ERROR_STOP=1 -f seed/demo_data.sql     # optional demo data (run once, on a fresh database)
```

`install.sql` runs the files in `schema/` in order, all in one transaction. If your tool can't follow `\i` includes (some GUI clients can't), run `dm_samurai_schema.sql` instead. It's the same schema in a single file.

## Modules

| Schema | What it holds | Key tables |
| --- | --- | --- |
| `core` | Dealer groups, stores (rooftops), departments, users, roles, permissions, lenders, vendors, tax rates, running numbers | `rooftop`, `app_user`, `user_rooftop_role`, `lender`, `vendor`, `document_counter` |
| `inv` | Vehicles by VIN, stock units, options, photos, price history, recon, transfers | `vehicle`, `inventory_unit`, `recon_item`, `price_change` |
| `crm` | Customers, addresses, consent, owned vehicles, leads, activities and tasks, appointments | `customer`, `lead`, `activity`, `appointment` |
| `sales` | Deals from desking to delivery, trades, fees, rebates, add-ons, quotes, credit apps, lender submissions, F&I products, documents and stips, we-owes | `deal`, `deal_trade`, `credit_application`, `lender_submission`, `deal_fi_product`, `deal_document` |
| `svc` | Op codes, repair orders, jobs (complaint, cause, correction), tech time, parts and sublet on ROs, inspections, warranty claims | `repair_order`, `ro_job`, `tech_time`, `ro_part`, `warranty_claim` |
| `parts` | Parts catalog, stock ledger, purchase orders, counter tickets | `part`, `stock_movement`, `purchase_order`, `counter_ticket` |
| `acct` | Chart of accounts, journals, periods, double-entry postings, receipts, AP | `gl_account`, `journal_entry`, `journal_line`, `receipt`, `vendor_invoice` |
| `hr` | Employees, time clock, pay plans, deal commissions, payroll runs | `employee`, `pay_plan`, `deal_commission`, `payroll_run`, `payroll_item` |
| `audit` | Insert-only change history for sensitive tables | `change_log` |

See `docs/data-dictionary.md` for every column, and `docs/erd.md` for a relationship diagram of each module.

## Views behind the app screens

| Screen or report | View |
| --- | --- |
| Inventory table and vehicle cards (age badge and tone included) | `inv.v_inventory_list` |
| Inventory KPI tiles (in stock, over 60 days, in transit, days supply) | `inv.v_inventory_kpis` |
| Deal pipeline table (stage label and badge tone, front and back gross) | `sales.v_deal_pipeline` |
| Deal summary card (price, trade, payoff, fees, tax, amount financed, gross) | `sales.v_deal_summary` |
| Sales KPI tiles, month to date | `sales.v_sales_kpis_mtd` |
| Contracts in transit | `sales.v_contracts_in_transit` |
| RO totals by pay type | `svc.v_ro_totals` |
| Technician efficiency | `svc.v_tech_efficiency` |
| Trial balance and control-account schedules | `acct.v_trial_balance`, `acct.v_control_schedule` |
| BDC lead response time | `crm.v_lead_response` |

The `*_tone` columns return `neutral`, `success`, `warning`, `danger` or `info`, which map to the design system's badge colors.

## How the app should connect

Connect as a login that belongs to the `dms_app` role. At the start of each request, set who is acting and which stores they can access:

```sql
BEGIN;
SET LOCAL app.user_id = '3';          -- recorded in the audit log
SET LOCAL app.dealer_group_id = '1';  -- customers, lenders, vendors, users are shared group-wide
SET LOCAL app.rooftop_ids = '1';      -- stores this user can see, e.g. '1,2' for a GM
-- … queries …
COMMIT;
```

Row-level security then hides other stores' rows. That covers child rows too (a deal's trades, an entry's GL lines), and writes to another store are rejected. With no store set, the app sees nothing. `dms_readonly` is for reporting tools and can't read the encrypted SSN column. `dms_admin` bypasses RLS for migrations and back-office jobs.

## Safeguards (all tested)

- **Books always balance.** A journal entry whose debits ≠ credits is rejected at commit.
- **Closed months stay closed.** Posting into a closed `acct.accounting_period` is rejected.
- **Control accounts need a control number** (stock #, deal #, customer #), so schedules reconcile.
- **A car can't be sold twice.** Only one live deal per unit and one active stock record per VIN.
- **Deal stage drives vehicle status.** Contracting puts the unit on hold, funded marks it sold, delivered marks it delivered, and voided or unwound makes it available again.
- **Voids need a reason, and lost leads need a lost reason.**
- **Ledgers are append-only.** Parts stock movements and the audit log can't be edited or deleted; fix them with a correcting entry.
- **Parts on-hand and average cost** update automatically from stock movements.
- **Price changes are logged** to `inv.price_change` automatically.
- **Audit trail** on deals, inventory, customers, GL, payroll, users and roles. It records the user, time, old and new values, and which fields changed. SSN ciphertext is never copied into the log.
- **VIN format check:** 17 characters, no I, O or Q.
- **Gap-free document numbers** per store (`core.next_document_number(rooftop, 'DEAL')` → `D-24128`).

## Calculations included

- `sales.calc_payment(amount, apr, months)`: standard amortized monthly payment.
- `sales.calc_vehicle_tax(deal_id)`: vehicle tax from the store's tax jurisdiction, including trade-in credit where the state allows it. This is a sensible default; most dealers plug in a tax engine and store its result in `sales.deal.tax_amount`.
- Front gross is price − discount − vehicle cost (purchase + completed recon) + add-on profit − trade over-allowance − we-owe cost. Back gross is F&I product profit + finance reserve.

## Demo data

The demo data is Lone Star Auto Group: Lone Star Toyota — Austin and Lone Star Honda — Round Rock. All names, VINs, phone numbers and emails are made up. Dates are relative to the day you load it, so vehicle aging matches the screens whenever you load it.

- **Inventory:** the six units on the Inventory screen (same stock numbers, VINs, miles and prices), plus a sold Tacoma, the Camry on Linh Tran's deal, and a Highlander in recon.
- **Deals:**
  - D-24118 Maria Delgado: funded, front gross $3,120
  - D-24121 Kevin Osei with co-buyer Ama: in F&I, trade-in 2017 Civic, lender stip for the co-buyer signature, front gross $1,845
  - D-24124 Linh Tran: desking, three payment quotes, front gross $950
  - D-24127 Sam Whitaker: contract rejected for an unsigned odometer statement, front gross $2,410
  - D-24110 Grace Holloway: delivered cash deal
- **CRM:** leads from five sources (including an unanswered internet lead), activities, tasks and appointments.
- **Service:**
  - a closed customer-pay RO with an inspection and a declined job
  - an internal recon RO
  - an RO waiting on a special-order part, with a warranty claim
- **Parts:** received stock order, an open emergency order, and a counter sale.
- **Accounting:** chart of accounts and every transaction posted. Inventory, floorplan and parts balances in the GL match the unit and parts records exactly, and last-but-one month is closed.
- **Payroll:** pay plans, deal commissions, technician flat-rate pay and salesperson draws in a draft payroll run.

**Kevin Osei's deal uses real Texas math,** so it differs slightly from the static design mockup. Tax is 6.25% after trade-in credit, plus actual title and registration fees: $1,157.88 tax and title, $24,567.88 financed, $412.87 a month at 6.49% for 72 months. The mockup showed placeholder figures ($2,014 / $25,424 / $468).

## Not included (handled by your application or integrations)

- Encrypting SSNs. Store ciphertext from your KMS in `ssn_encrypted`; the column is ready for it.
- Lender and credit-bureau integrations (RouteOne, Dealertrack), OEM parts and warranty feeds, and payroll tax filing. The tables hold their reference ids.
- Card data. Never store card numbers; `acct.receipt.reference` holds a last-4 or processor id only.
- Migration tooling. These files are a clean baseline you can start a migration history (Flyway, Sqitch, Prisma, etc.) from.
