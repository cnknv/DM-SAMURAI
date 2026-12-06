# DM Samurai DMS — data dictionary

Generated from the live schema. Tables first, then views, per module. 🔑 primary key · → foreign key.

## `core` — Core — organisation, users, security, counterparties

### Table `core.app_user`

A person who signs in. Authentication lives in the identity provider (auth_subject); this table holds profile and access.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `dealer_group_id` | bigint |  | → `core.dealer_group` |
| `email` | text |  |  |
| `first_name` | text |  |  |
| `last_name` | text |  |  |
| `display_name` | text | yes | generated |
| `phone` | text | yes |  |
| `auth_subject` | text | yes |  |
| `status` | text |  |  |
| `default_rooftop_id` | bigint | yes | → `core.rooftop` |
| `preferred_theme` | text |  |  |
| `last_login_at` | timestamp with time zone | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `core.dealer_group`

The tenant: an auto group that owns one or more rooftops (stores).

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `name` | text |  |  |
| `legal_name` | text | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `core.department`

Departments within a rooftop; used for GL reporting and staff assignment.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `code` | text |  |  |
| `name` | text |  |  |

### Table `core.document_counter`

Gap-free running numbers per rooftop and document type (D-24121, RO-58821…).

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `rooftop_id` | bigint |  | 🔑 → `core.rooftop` |
| `doc_type` | text |  | 🔑 |
| `prefix` | text |  |  |
| `next_value` | bigint |  |  |
| `pad_width` | integer |  |  |

### Table `core.lender`

Finance sources: retail/lease lenders for deals and floorplan lenders for inventory.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `dealer_group_id` | bigint |  | → `core.dealer_group` |
| `name` | text |  |  |
| `short_name` | text | yes |  |
| `is_retail` | boolean |  |  |
| `is_lease` | boolean |  |  |
| `is_floorplan` | boolean |  |  |
| `is_captive` | boolean |  |  |
| `routing_id` | text | yes |  |
| `max_reserve_points` | numeric(5,3) | yes |  |
| `phone` | text | yes |  |
| `funding_address` | text | yes |  |
| `is_active` | boolean |  |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `core.permission`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `code` | text |  |  |
| `description` | text |  |  |

### Table `core.role`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `code` | text |  |  |
| `name` | text |  |  |

### Table `core.role_permission`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `role_id` | bigint |  | 🔑 → `core.role` |
| `permission_id` | bigint |  | 🔑 → `core.permission` |

### Table `core.rooftop`

A single dealership store. Almost every operational row belongs to a rooftop.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `dealer_group_id` | bigint |  | → `core.dealer_group` |
| `code` | text |  |  |
| `name` | text |  |  |
| `legal_name` | text | yes |  |
| `franchise_makes` | text[] |  |  |
| `address_line1` | text | yes |  |
| `address_line2` | text | yes |  |
| `city` | text | yes |  |
| `state` | character(2) | yes |  |
| `postal_code` | text | yes |  |
| `phone` | text | yes |  |
| `timezone` | text |  |  |
| `dealer_license_no` | text | yes |  |
| `tax_jurisdiction_id` | bigint | yes | → `core.tax_jurisdiction` |
| `default_doc_fee` | numeric(10,2) |  |  |
| `default_labor_rate` | numeric(10,2) |  |  |
| `is_active` | boolean |  |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `core.tax_jurisdiction`

Tax rates by place. Vehicle tax and general sales tax (parts/labor) are separate; trade_in_credit says whether trade allowance reduces the vehicle tax base.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `name` | text |  |  |
| `state` | character(2) |  |  |
| `county` | text | yes |  |
| `city` | text | yes |  |
| `motor_vehicle_tax_rate` | numeric(6,5) |  |  |
| `general_sales_tax_rate` | numeric(6,5) |  |  |
| `trade_in_credit` | boolean |  |  |
| `doc_fee_taxable` | boolean |  |  |
| `effective_from` | date |  |  |
| `effective_to` | date | yes |  |

### Table `core.user_rooftop_role`

What a user can do at each store. A desk manager at one store can be a salesperson at another.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `user_id` | bigint |  | 🔑 → `core.app_user` |
| `rooftop_id` | bigint |  | 🔑 → `core.rooftop` |
| `role_id` | bigint |  | 🔑 → `core.role` |

### Table `core.vendor`

Suppliers: parts manufacturers, sublet shops, recon vendors, auctions, F&I product providers.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `dealer_group_id` | bigint |  | → `core.dealer_group` |
| `name` | text |  |  |
| `vendor_type` | text |  |  |
| `account_number` | text | yes |  |
| `phone` | text | yes |  |
| `email` | text | yes |  |
| `address` | text | yes |  |
| `payment_terms_days` | integer |  |  |
| `is_1099` | boolean |  |  |
| `is_active` | boolean |  |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

## `inv` — Inventory

### Table `inv.inventory_unit`

One stock record per acquisition. Cost here is the purchase; recon is added from inv.recon_item. Aging counts from in_stock_on.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `vehicle_id` | bigint |  | → `inv.vehicle` |
| `stock_number` | text |  |  |
| `condition` | text |  |  |
| `status` | text |  |  |
| `acquisition_source` | text |  |  |
| `acquired_on` | date | yes |  |
| `in_stock_on` | date | yes |  |
| `odometer` | integer | yes |  |
| `msrp` | numeric(12,2) | yes |  |
| `invoice_amount` | numeric(12,2) | yes |  |
| `holdback` | numeric(12,2) |  |  |
| `acquisition_cost` | numeric(12,2) |  |  |
| `list_price` | numeric(12,2) | yes |  |
| `internet_price` | numeric(12,2) | yes |  |
| `floorplan_lender_id` | bigint | yes | → `core.lender` |
| `floorplan_amount` | numeric(12,2) | yes |  |
| `floorplan_paid_on` | date | yes |  |
| `lot_location` | text | yes |  |
| `key_tag` | text | yes |  |
| `is_demo` | boolean |  |  |
| `sold_on` | date | yes |  |
| `notes` | text | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `inv.price_change`

Price history, written automatically by trigger when list or internet price changes.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `inventory_unit_id` | bigint |  | → `inv.inventory_unit` |
| `price_field` | text |  |  |
| `old_price` | numeric(12,2) | yes |  |
| `new_price` | numeric(12,2) | yes |  |
| `reason` | text | yes |  |
| `changed_by` | bigint | yes | → `core.app_user` |
| `changed_at` | timestamp with time zone |  |  |

### Table `inv.recon_item`

Reconditioning costs. Done items add actual_cost to the unit's total cost (see inv.v_unit_cost).

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `inventory_unit_id` | bigint |  | → `inv.inventory_unit` |
| `description` | text |  |  |
| `vendor_id` | bigint | yes | → `core.vendor` |
| `repair_order_id` | bigint | yes | → `svc.repair_order` |
| `status` | text |  |  |
| `estimated_cost` | numeric(10,2) | yes |  |
| `actual_cost` | numeric(10,2) | yes |  |
| `completed_on` | date | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `inv.unit_option`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `inventory_unit_id` | bigint |  | → `inv.inventory_unit` |
| `option_code` | text | yes |  |
| `description` | text |  |  |
| `msrp` | numeric(10,2) | yes |  |
| `invoice` | numeric(10,2) | yes |  |

### Table `inv.unit_photo`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `inventory_unit_id` | bigint |  | → `inv.inventory_unit` |
| `url` | text |  |  |
| `sort_order` | integer |  |  |
| `is_primary` | boolean |  |  |
| `taken_at` | timestamp with time zone | yes |  |

### Table `inv.unit_transfer`

Moves between your stores, dealer trades with other dealers, and wholesale disposals.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `inventory_unit_id` | bigint |  | → `inv.inventory_unit` |
| `transfer_type` | text |  |  |
| `from_rooftop_id` | bigint | yes | → `core.rooftop` |
| `to_rooftop_id` | bigint | yes | → `core.rooftop` |
| `other_dealer_name` | text | yes |  |
| `amount` | numeric(12,2) | yes |  |
| `transferred_on` | date |  |  |
| `created_by` | bigint | yes | → `core.app_user` |
| `notes` | text | yes |  |

### Table `inv.vehicle`

Vehicle master by VIN. Inventory units, trade-ins and customer-owned vehicles all point here.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `vin` | character(17) |  | 17 characters, uppercase, no I/O/Q. Check-digit validation is left to the application (it differs outside North America). |
| `model_year` | smallint |  |  |
| `make` | text |  |  |
| `model` | text |  |  |
| `trim` | text | yes |  |
| `body_style` | text | yes |  |
| `cab_style` | text | yes |  |
| `drivetrain` | text | yes |  |
| `engine` | text | yes |  |
| `transmission` | text | yes |  |
| `fuel_type` | text | yes |  |
| `exterior_color` | text | yes |  |
| `interior_color` | text | yes |  |
| `doors` | smallint | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### View `inv.v_inventory_kpis`

Days supply = units in stock ÷ average retail units sold per day over the last 30 days.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `rooftop_id` | bigint | yes |  |
| `units_in_stock` | bigint | yes |  |
| `units_over_60_days` | bigint | yes |  |
| `units_in_transit` | bigint | yes |  |
| `retail_units_30d` | bigint | yes |  |
| `days_supply` | numeric | yes |  |

### View `inv.v_inventory_list`

Rows for the Inventory screen and vehicle cards. age_tone maps to badge theme: neutral ≤30 days, warning 31–60, danger 61+.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint | yes |  |
| `rooftop_id` | bigint | yes |  |
| `stock_number` | text | yes |  |
| `condition` | text | yes |  |
| `status` | text | yes |  |
| `vin` | character(17) | yes |  |
| `vin_last8` | text | yes |  |
| `model_year` | smallint | yes |  |
| `make` | text | yes |  |
| `model` | text | yes |  |
| `trim` | text | yes |  |
| `vehicle_description` | text | yes |  |
| `exterior_color` | text | yes |  |
| `odometer` | integer | yes |  |
| `in_stock_on` | date | yes |  |
| `days_in_stock` | integer | yes |  |
| `age_label` | text | yes |  |
| `age_tone` | text | yes |  |
| `price` | numeric(12,2) | yes |  |
| `msrp` | numeric(12,2) | yes |  |
| `total_cost` | numeric | yes |  |
| `photo_url` | text | yes |  |

### View `inv.v_unit_cost`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `inventory_unit_id` | bigint | yes |  |
| `acquisition_cost` | numeric(12,2) | yes |  |
| `recon_cost` | numeric | yes |  |
| `total_cost` | numeric | yes |  |

## `crm` — CRM — customers, leads, BDC, appointments

### Table `crm.activity`

Every touch with a customer: calls, texts, emails, notes, visits, and follow-up tasks.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `customer_id` | bigint |  | → `crm.customer` |
| `lead_id` | bigint | yes | → `crm.lead` |
| `user_id` | bigint | yes | → `core.app_user` |
| `activity_type` | text |  |  |
| `direction` | text | yes |  |
| `outcome` | text | yes |  |
| `body` | text | yes |  |
| `due_at` | timestamp with time zone | yes |  |
| `completed_at` | timestamp with time zone | yes |  |
| `occurred_at` | timestamp with time zone |  |  |

### Table `crm.appointment`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `customer_id` | bigint |  | → `crm.customer` |
| `appointment_type` | text |  |  |
| `lead_id` | bigint | yes | → `crm.lead` |
| `vehicle_id` | bigint | yes | → `inv.vehicle` |
| `assigned_user_id` | bigint | yes | → `core.app_user` |
| `starts_at` | timestamp with time zone |  |  |
| `ends_at` | timestamp with time zone | yes |  |
| `status` | text |  |  |
| `transport` | text | yes |  |
| `notes` | text | yes |  |
| `created_by` | bigint | yes | → `core.app_user` |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `crm.customer`

People and businesses who buy or service vehicles. Shared across the group's rooftops. Sensitive credit data lives in sales.credit_application, not here.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `dealer_group_id` | bigint |  | → `core.dealer_group` |
| `customer_number` | text | yes |  |
| `customer_type` | text |  |  |
| `first_name` | text | yes |  |
| `middle_name` | text | yes |  |
| `last_name` | text | yes |  |
| `suffix` | text | yes |  |
| `business_name` | text | yes |  |
| `email` | text | yes |  |
| `phone_mobile` | text | yes |  |
| `phone_home` | text | yes |  |
| `phone_work` | text | yes |  |
| `date_of_birth` | date | yes |  |
| `drivers_license_no` | text | yes |  |
| `drivers_license_state` | character(2) | yes |  |
| `preferred_contact` | text | yes |  |
| `preferred_language` | text |  |  |
| `consent_call_at` | timestamp with time zone | yes |  |
| `consent_text_at` | timestamp with time zone | yes |  |
| `consent_email_at` | timestamp with time zone | yes |  |
| `do_not_contact` | boolean |  |  |
| `primary_rooftop_id` | bigint | yes | → `core.rooftop` |
| `notes` | text | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `crm.customer_address`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `customer_id` | bigint |  | → `crm.customer` |
| `address_type` | text |  |  |
| `line1` | text |  |  |
| `line2` | text | yes |  |
| `city` | text |  |  |
| `state` | character(2) |  |  |
| `postal_code` | text |  |  |
| `county` | text | yes |  |
| `months_at_address` | integer | yes |  |
| `is_current` | boolean |  |  |

### Table `crm.customer_vehicle`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `customer_id` | bigint |  | → `crm.customer` |
| `vehicle_id` | bigint |  | → `inv.vehicle` |
| `owned_from` | date | yes |  |
| `owned_to` | date | yes |  |
| `purchased_here` | boolean |  |  |
| `last_odometer` | integer | yes |  |
| `lienholder` | text | yes |  |
| `payoff_estimate` | numeric(12,2) | yes |  |

### Table `crm.lead`

Sales opportunities, from first contact to sold or lost. first_response_at drives BDC response-time reporting.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `customer_id` | bigint |  | → `crm.customer` |
| `lead_source_id` | bigint | yes | → `crm.lead_source` |
| `source_detail` | text | yes |  |
| `interest_condition` | text | yes |  |
| `interest_unit_id` | bigint | yes | → `inv.inventory_unit` |
| `interest_description` | text | yes |  |
| `has_trade` | boolean | yes |  |
| `status` | text |  |  |
| `lost_reason` | text | yes |  |
| `salesperson_id` | bigint | yes | → `core.app_user` |
| `bdc_rep_id` | bigint | yes | → `core.app_user` |
| `first_response_at` | timestamp with time zone | yes |  |
| `received_at` | timestamp with time zone |  |  |
| `closed_at` | timestamp with time zone | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `crm.lead_source`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `dealer_group_id` | bigint |  | → `core.dealer_group` |
| `name` | text |  |  |
| `channel` | text |  |  |
| `monthly_cost` | numeric(10,2) |  |  |

### View `crm.v_lead_response`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `rooftop_id` | bigint | yes |  |
| `source` | text | yes |  |
| `lead_id` | bigint | yes |  |
| `status` | text | yes |  |
| `received_at` | timestamp with time zone | yes |  |
| `first_response_at` | timestamp with time zone | yes |  |
| `minutes_to_first_response` | numeric | yes |  |

## `parts` — Parts

### Table `parts.counter_ticket`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `ticket_number` | text |  |  |
| `customer_id` | bigint | yes | → `crm.customer` |
| `sale_type` | text |  |  |
| `counter_person_id` | bigint | yes | → `core.app_user` |
| `status` | text |  |  |
| `tax_amount` | numeric(10,2) |  |  |
| `closed_at` | timestamp with time zone | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `parts.counter_ticket_line`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `counter_ticket_id` | bigint |  | → `parts.counter_ticket` |
| `part_id` | bigint |  | → `parts.part` |
| `quantity` | numeric(10,2) |  |  |
| `unit_cost` | numeric(10,2) |  |  |
| `unit_price` | numeric(10,2) |  |  |

### Table `parts.part`

Parts catalog and stock per rooftop. Never update qty_on_hand directly; insert a parts.stock_movement.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `manufacturer` | text |  |  |
| `part_number` | text |  |  |
| `description` | text |  |  |
| `source_code` | text | yes |  |
| `bin_location` | text | yes |  |
| `qty_on_hand` | numeric(10,2) |  |  |
| `qty_on_order` | numeric(10,2) |  |  |
| `min_qty` | numeric(10,2) |  |  |
| `max_qty` | numeric(10,2) | yes |  |
| `unit_cost` | numeric(10,2) |  |  |
| `list_price` | numeric(10,2) |  |  |
| `core_charge` | numeric(10,2) |  |  |
| `is_taxable` | boolean |  |  |
| `last_sold_on` | date | yes |  |
| `last_received_on` | date | yes |  |
| `is_active` | boolean |  |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `parts.purchase_order`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `po_number` | text |  |  |
| `vendor_id` | bigint |  | → `core.vendor` |
| `order_type` | text |  |  |
| `status` | text |  |  |
| `ordered_at` | timestamp with time zone | yes |  |
| `expected_on` | date | yes |  |
| `created_by` | bigint | yes | → `core.app_user` |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `parts.purchase_order_line`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `purchase_order_id` | bigint |  | → `parts.purchase_order` |
| `part_id` | bigint |  | → `parts.part` |
| `qty_ordered` | numeric(10,2) |  |  |
| `qty_received` | numeric(10,2) |  |  |
| `unit_cost` | numeric(10,2) |  |  |
| `special_order_customer_id` | bigint | yes | → `crm.customer` |

### Table `parts.stock_movement`

Perpetual inventory ledger for parts. A trigger applies each row to parts.part.qty_on_hand.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `part_id` | bigint |  | → `parts.part` |
| `movement_type` | text |  |  |
| `quantity` | numeric(10,2) |  |  |
| `unit_cost` | numeric(10,2) |  |  |
| `reference_type` | text | yes |  |
| `reference_id` | bigint | yes |  |
| `reason` | text | yes |  |
| `user_id` | bigint | yes | → `core.app_user` |
| `occurred_at` | timestamp with time zone |  |  |

## `svc` — Service

### Table `svc.inspection_item`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `repair_order_id` | bigint |  | → `svc.repair_order` |
| `category` | text |  |  |
| `item` | text |  |  |
| `result` | text |  |  |
| `measurement` | text | yes |  |
| `notes` | text | yes |  |
| `photo_url` | text | yes |  |

### Table `svc.op_code`

Labor operations with default flag hours; menu items have a fixed price.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `code` | text |  |  |
| `description` | text |  |  |
| `default_hours` | numeric(6,2) |  |  |
| `default_pay_type` | text |  |  |
| `is_menu_item` | boolean |  |  |
| `menu_price` | numeric(10,2) | yes |  |
| `is_active` | boolean |  |  |

### Table `svc.repair_order`

Repair orders. Customer-pay, warranty and internal (recon) work. Totals are computed in svc.v_ro_totals.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `ro_number` | text |  |  |
| `ro_type` | text |  |  |
| `customer_id` | bigint | yes | → `crm.customer` |
| `vehicle_id` | bigint |  | → `inv.vehicle` |
| `inventory_unit_id` | bigint | yes | → `inv.inventory_unit` |
| `appointment_id` | bigint | yes | → `crm.appointment` |
| `advisor_id` | bigint | yes | → `core.app_user` |
| `status` | text |  |  |
| `tag_number` | text | yes |  |
| `odometer_in` | integer | yes |  |
| `odometer_out` | integer | yes |  |
| `promised_at` | timestamp with time zone | yes |  |
| `opened_at` | timestamp with time zone |  |  |
| `closed_at` | timestamp with time zone | yes |  |
| `labor_rate` | numeric(10,2) |  |  |
| `shop_supplies` | numeric(10,2) |  |  |
| `hazmat_fee` | numeric(10,2) |  |  |
| `discount_amount` | numeric(10,2) |  |  |
| `tax_amount` | numeric(10,2) |  |  |
| `customer_notes` | text | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `svc.ro_job`

RO lines. Declined jobs are kept for follow-up marketing (declined-service campaigns).

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `repair_order_id` | bigint |  | → `svc.repair_order` |
| `line_code` | character(1) |  |  |
| `op_code_id` | bigint | yes | → `svc.op_code` |
| `pay_type` | text |  |  |
| `complaint` | text |  |  |
| `cause` | text | yes |  |
| `correction` | text | yes |  |
| `technician_id` | bigint | yes | → `hr.employee` |
| `status` | text |  |  |
| `hours_sold` | numeric(6,2) |  |  |
| `labor_amount` | numeric(10,2) |  |  |
| `declined_reason` | text | yes |  |

### Table `svc.ro_part`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `ro_job_id` | bigint |  | → `svc.ro_job` |
| `part_id` | bigint |  | → `parts.part` |
| `quantity` | numeric(10,2) |  |  |
| `unit_cost` | numeric(10,2) |  |  |
| `unit_price` | numeric(10,2) |  |  |
| `issued_at` | timestamp with time zone |  |  |

### Table `svc.ro_sublet`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `ro_job_id` | bigint |  | → `svc.ro_job` |
| `vendor_id` | bigint |  | → `core.vendor` |
| `description` | text |  |  |
| `vendor_invoice_number` | text | yes |  |
| `cost` | numeric(10,2) |  |  |
| `price` | numeric(10,2) |  |  |

### Table `svc.tech_time`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `ro_job_id` | bigint |  | → `svc.ro_job` |
| `technician_id` | bigint |  | → `hr.employee` |
| `clock_in` | timestamp with time zone |  |  |
| `clock_out` | timestamp with time zone | yes |  |

### Table `svc.warranty_claim`

Claims to the manufacturer or service-contract provider for warranty-pay jobs.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `ro_job_id` | bigint |  | → `svc.ro_job` |
| `claim_number` | text | yes |  |
| `claim_type` | text |  |  |
| `status` | text |  |  |
| `amount_claimed` | numeric(10,2) | yes |  |
| `amount_paid` | numeric(10,2) | yes |  |
| `submitted_at` | timestamp with time zone | yes |  |
| `paid_at` | timestamp with time zone | yes |  |
| `rejection_reason` | text | yes |  |

### View `svc.v_ro_totals`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `repair_order_id` | bigint | yes |  |
| `rooftop_id` | bigint | yes |  |
| `ro_number` | text | yes |  |
| `status` | text | yes |  |
| `customer_labor` | numeric | yes |  |
| `warranty_labor` | numeric | yes |  |
| `internal_labor` | numeric | yes |  |
| `hours_sold` | numeric | yes |  |
| `parts_sale` | numeric | yes |  |
| `parts_cost` | numeric | yes |  |
| `sublet_sale` | numeric | yes |  |
| `fees` | numeric | yes |  |
| `discount_amount` | numeric(10,2) | yes |  |
| `tax_amount` | numeric(10,2) | yes |  |
| `ro_total` | numeric | yes |  |

### View `svc.v_tech_efficiency`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `technician_id` | bigint | yes |  |
| `rooftop_id` | bigint | yes |  |
| `technician` | text | yes |  |
| `week_of` | date | yes |  |
| `clock_hours` | numeric | yes |  |
| `flag_hours` | numeric | yes |  |

## `sales` — Sales & F&I

### Table `sales.credit_application`

Sensitive (GLBA). Restrict with column privileges/RLS; ssn_encrypted is ciphertext from the application's KMS key.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `customer_id` | bigint |  | → `crm.customer` |
| `applicant_role` | text |  |  |
| `ssn_encrypted` | bytea | yes | Ciphertext from the application's KMS key; never plaintext. |
| `ssn_last4` | character(4) | yes |  |
| `housing_status` | text | yes |  |
| `monthly_housing_payment` | numeric(10,2) | yes |  |
| `employer_name` | text | yes |  |
| `job_title` | text | yes |  |
| `employment_months` | integer | yes |  |
| `gross_monthly_income` | numeric(12,2) | yes |  |
| `other_monthly_income` | numeric(12,2) | yes |  |
| `consent_at` | timestamp with time zone |  |  |
| `credit_score` | smallint | yes |  |
| `credit_pulled_at` | timestamp with time zone | yes |  |
| `created_at` | timestamp with time zone |  |  |

### Table `sales.deal`

A vehicle sale from desking to funded and delivered. Money inputs live here and in child tables; computed totals and gross are in sales.v_deal_summary.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `deal_number` | text |  |  |
| `deal_type` | text |  |  |
| `sale_type` | text |  |  |
| `stage` | text |  |  |
| `inventory_unit_id` | bigint |  | → `inv.inventory_unit` |
| `buyer_id` | bigint |  | → `crm.customer` |
| `co_buyer_id` | bigint | yes | → `crm.customer` |
| `lead_id` | bigint | yes | → `crm.lead` |
| `salesperson_id` | bigint | yes | → `core.app_user` |
| `salesperson2_id` | bigint | yes | → `core.app_user` |
| `sales_manager_id` | bigint | yes | → `core.app_user` |
| `fi_manager_id` | bigint | yes | → `core.app_user` |
| `selling_price` | numeric(12,2) |  |  |
| `dealer_discount` | numeric(12,2) |  |  |
| `cash_down` | numeric(12,2) |  |  |
| `tax_rate` | numeric(6,5) |  |  |
| `tax_amount` | numeric(12,2) |  |  |
| `lender_id` | bigint | yes | → `core.lender` |
| `term_months` | smallint | yes |  |
| `apr` | numeric(6,3) | yes |  |
| `buy_rate` | numeric(6,3) | yes |  |
| `payment_amount` | numeric(10,2) | yes |  |
| `payment_frequency` | text |  |  |
| `first_payment_on` | date | yes |  |
| `finance_reserve` | numeric(10,2) |  | Dealer reserve paid by the lender for the APR markup over buy rate. Counts toward back gross. |
| `contract_date` | date | yes |  |
| `delivered_at` | timestamp with time zone | yes |  |
| `funded_at` | timestamp with time zone | yes |  |
| `funded_amount` | numeric(12,2) | yes |  |
| `booked_at` | timestamp with time zone | yes |  |
| `voided_at` | timestamp with time zone | yes |  |
| `void_reason` | text | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `sales.deal_addon`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `description` | text |  |  |
| `cost` | numeric(10,2) |  |  |
| `price` | numeric(10,2) |  |  |
| `is_taxable` | boolean |  |  |

### Table `sales.deal_document`

Paperwork and lender stipulations. Open required/rejected items block funding.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `doc_type` | text |  |  |
| `status` | text |  |  |
| `required_by_lender_id` | bigint | yes | → `core.lender` |
| `file_url` | text | yes |  |
| `signed_at` | timestamp with time zone | yes |  |
| `notes` | text | yes |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `sales.deal_fee`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `fee_type` | text |  |  |
| `description` | text | yes |  |
| `amount` | numeric(10,2) |  |  |
| `is_taxable` | boolean |  |  |
| `is_government` | boolean | yes | generated |

### Table `sales.deal_fi_product`

Products offered in the F&I menu. status = declined keeps menu-penetration reporting honest.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `fi_product_id` | bigint |  | → `sales.fi_product` |
| `term_months` | smallint | yes |  |
| `term_miles` | integer | yes |  |
| `deductible` | numeric(10,2) | yes |  |
| `cost` | numeric(10,2) |  |  |
| `price` | numeric(10,2) |  |  |
| `contract_number` | text | yes |  |
| `status` | text |  |  |
| `cancelled_on` | date | yes |  |
| `refund_amount` | numeric(10,2) | yes |  |
| `chargeback_amount` | numeric(10,2) | yes |  |

### Table `sales.deal_lease`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `deal_id` | bigint |  | 🔑 → `sales.deal` |
| `residual_percent` | numeric(6,3) |  |  |
| `residual_value` | numeric(12,2) |  |  |
| `money_factor` | numeric(8,6) |  |  |
| `buy_money_factor` | numeric(8,6) | yes |  |
| `miles_per_year` | integer |  |  |
| `excess_mile_charge` | numeric(6,3) | yes |  |
| `acquisition_fee` | numeric(10,2) |  |  |
| `security_deposit` | numeric(10,2) |  |  |

### Table `sales.deal_quote`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `term_months` | smallint |  |  |
| `apr` | numeric(6,3) |  |  |
| `cash_down` | numeric(12,2) |  |  |
| `amount_financed` | numeric(12,2) |  |  |
| `payment_amount` | numeric(10,2) |  |  |
| `is_selected` | boolean |  |  |
| `created_by` | bigint | yes | → `core.app_user` |
| `created_at` | timestamp with time zone |  |  |

### Table `sales.deal_rebate`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `program_code` | text | yes |  |
| `description` | text |  |  |
| `amount` | numeric(10,2) |  |  |
| `rebate_type` | text |  |  |
| `is_taxable` | boolean |  |  |

### Table `sales.deal_trade`

Trade-ins. allowance − acv is over-allowance, which reduces front gross.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `vehicle_id` | bigint |  | → `inv.vehicle` |
| `odometer` | integer | yes |  |
| `allowance` | numeric(12,2) |  |  |
| `acv` | numeric(12,2) |  |  |
| `payoff_amount` | numeric(12,2) |  |  |
| `payoff_lender` | text | yes |  |
| `payoff_good_through` | date | yes |  |
| `appraised_by` | bigint | yes | → `core.app_user` |
| `appraised_at` | timestamp with time zone | yes |  |
| `inventory_unit_id` | bigint | yes | → `inv.inventory_unit` |

### Table `sales.fi_product`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `provider_id` | bigint | yes | → `core.vendor` |
| `product_type` | text |  |  |
| `name` | text |  |  |
| `default_cost` | numeric(10,2) |  |  |
| `default_price` | numeric(10,2) |  |  |
| `max_price` | numeric(10,2) | yes |  |
| `is_taxable` | boolean |  |  |
| `is_active` | boolean |  |  |

### Table `sales.lender_submission`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `lender_id` | bigint |  | → `core.lender` |
| `submitted_at` | timestamp with time zone |  |  |
| `submitted_by` | bigint | yes | → `core.app_user` |
| `decision` | text |  |  |
| `decision_at` | timestamp with time zone | yes |  |
| `approved_amount` | numeric(12,2) | yes |  |
| `buy_rate` | numeric(6,3) | yes |  |
| `max_term_months` | smallint | yes |  |
| `stipulations` | text[] |  |  |
| `external_reference` | text | yes |  |
| `contract_status` | text | yes |  |
| `contract_rejection_reason` | text | yes |  |

### Table `sales.we_owe`

Promises made at sale (second key, touch-up, accessory install). Cost is charged to the deal.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `description` | text |  |  |
| `cost` | numeric(10,2) |  |  |
| `due_on` | date | yes |  |
| `repair_order_id` | bigint | yes | → `svc.repair_order` |
| `completed_at` | timestamp with time zone | yes |  |

### View `sales.v_contracts_in_transit`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `rooftop_id` | bigint | yes |  |
| `deal_number` | text | yes |  |
| `lender` | text | yes |  |
| `contract_date` | date | yes |  |
| `days_out` | integer | yes |  |
| `amount_financed` | numeric | yes |  |

### View `sales.v_deal_pipeline`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `deal_id` | bigint | yes |  |
| `rooftop_id` | bigint | yes |  |
| `deal_number` | text | yes |  |
| `customer_name` | text | yes |  |
| `vehicle` | text | yes |  |
| `stock_number` | text | yes |  |
| `stage` | text | yes |  |
| `stage_label` | text | yes |  |
| `stage_tone` | text | yes |  |
| `salesperson` | text | yes |  |
| `front_gross` | numeric | yes |  |
| `back_gross` | numeric | yes |  |
| `created_at` | timestamp with time zone | yes |  |

### View `sales.v_deal_summary`

Front gross = price − discount − unit cost + add-on profit − trade over-allowance − we-owe cost (doc fee excluded). Back gross = F&I product profit + finance reserve.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `deal_id` | bigint | yes |  |
| `rooftop_id` | bigint | yes |  |
| `deal_number` | text | yes |  |
| `stage` | text | yes |  |
| `deal_type` | text | yes |  |
| `selling_price` | numeric(12,2) | yes |  |
| `dealer_discount` | numeric(12,2) | yes |  |
| `addons_total` | numeric | yes |  |
| `trade_allowance` | numeric | yes |  |
| `trade_payoff` | numeric | yes |  |
| `doc_fee` | numeric | yes |  |
| `government_fees` | numeric | yes |  |
| `tax_amount` | numeric(12,2) | yes |  |
| `tax_and_title` | numeric | yes |  |
| `rebates` | numeric | yes |  |
| `cash_down` | numeric(12,2) | yes |  |
| `fi_products_total` | numeric | yes |  |
| `amount_financed` | numeric | yes |  |
| `apr` | numeric(6,3) | yes |  |
| `buy_rate` | numeric(6,3) | yes |  |
| `term_months` | smallint | yes |  |
| `payment_amount` | numeric(10,2) | yes |  |
| `vehicle_cost` | numeric | yes |  |
| `trade_overallowance` | numeric | yes |  |
| `front_gross` | numeric | yes |  |
| `back_gross` | numeric | yes |  |

### View `sales.v_sales_kpis_mtd`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `rooftop_id` | bigint | yes |  |
| `units_sold_mtd` | bigint | yes |  |
| `front_gross_per_unit` | numeric | yes |  |
| `back_gross_per_unit` | numeric | yes |  |
| `total_gross_mtd` | numeric | yes |  |

## `acct` — Accounting

### Table `acct.accounting_period`

Month-end periods. Once closed_at is set, postings dated inside the period are rejected.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `rooftop_id` | bigint |  | 🔑 → `core.rooftop` |
| `period_start` | date |  | 🔑 |
| `period_end` | date |  |  |
| `closed_at` | timestamp with time zone | yes |  |
| `closed_by` | bigint | yes | → `core.app_user` |

### Table `acct.gl_account`

Chart of accounts per rooftop. Control accounts (inventory, contracts in transit, receivables) carry a control number per line so schedules reconcile.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `account_number` | text |  |  |
| `name` | text |  |  |
| `account_type` | text |  |  |
| `normal_balance` | text |  |  |
| `department_id` | bigint | yes | → `core.department` |
| `is_control` | boolean |  |  |
| `is_active` | boolean |  |  |
| `parent_id` | bigint | yes | → `acct.gl_account` |

### Table `acct.journal`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `code` | text |  |  |
| `name` | text |  |  |

### Table `acct.journal_entry`

A balanced posting. Entries are never edited after posting; correct them with a reversing entry.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `journal_id` | bigint |  | → `acct.journal` |
| `entry_number` | text |  |  |
| `posting_date` | date |  |  |
| `description` | text |  |  |
| `source_type` | text |  |  |
| `source_id` | bigint | yes |  |
| `reverses_entry_id` | bigint | yes | → `acct.journal_entry` |
| `posted_by` | bigint | yes | → `core.app_user` |
| `posted_at` | timestamp with time zone |  |  |

### Table `acct.journal_line`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `journal_entry_id` | bigint |  | → `acct.journal_entry` |
| `gl_account_id` | bigint |  | → `acct.gl_account` |
| `control_number` | text | yes |  |
| `debit` | numeric(14,2) |  |  |
| `credit` | numeric(14,2) |  |  |
| `memo` | text | yes |  |

### Table `acct.receipt`

Cash receipts. Card numbers are never stored; reference holds only a last-4 or processor id.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `receipt_number` | text |  |  |
| `payer_type` | text |  |  |
| `customer_id` | bigint | yes | → `crm.customer` |
| `lender_id` | bigint | yes | → `core.lender` |
| `applies_to_type` | text | yes |  |
| `applies_to_id` | bigint | yes |  |
| `method` | text |  |  |
| `amount` | numeric(12,2) |  |  |
| `reference` | text | yes |  |
| `received_at` | timestamp with time zone |  |  |
| `received_by` | bigint | yes | → `core.app_user` |
| `journal_entry_id` | bigint | yes | → `acct.journal_entry` |

### Table `acct.vendor_invoice`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `vendor_id` | bigint |  | → `core.vendor` |
| `invoice_number` | text |  |  |
| `invoice_date` | date |  |  |
| `due_date` | date |  |  |
| `amount` | numeric(12,2) |  |  |
| `status` | text |  |  |
| `purchase_order_id` | bigint | yes | → `parts.purchase_order` |
| `journal_entry_id` | bigint | yes | → `acct.journal_entry` |
| `created_at` | timestamp with time zone |  |  |

### Table `acct.vendor_payment`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `vendor_id` | bigint |  | → `core.vendor` |
| `method` | text |  |  |
| `check_number` | text | yes |  |
| `amount` | numeric(12,2) |  |  |
| `paid_on` | date |  |  |
| `journal_entry_id` | bigint | yes | → `acct.journal_entry` |

### Table `acct.vendor_payment_application`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `vendor_payment_id` | bigint |  | 🔑 → `acct.vendor_payment` |
| `vendor_invoice_id` | bigint |  | 🔑 → `acct.vendor_invoice` |
| `amount` | numeric(12,2) |  |  |

### View `acct.v_control_schedule`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `rooftop_id` | bigint | yes |  |
| `account_number` | text | yes |  |
| `account_name` | text | yes |  |
| `control_number` | text | yes |  |
| `balance` | numeric | yes |  |
| `first_posted` | date | yes |  |
| `last_posted` | date | yes |  |

### View `acct.v_trial_balance`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `rooftop_id` | bigint | yes |  |
| `account_number` | text | yes |  |
| `name` | text | yes |  |
| `account_type` | text | yes |  |
| `total_debits` | numeric | yes |  |
| `total_credits` | numeric | yes |  |
| `balance` | numeric | yes |  |

## `hr` — HR, commissions & payroll

### Table `hr.deal_commission`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `deal_id` | bigint |  | → `sales.deal` |
| `employee_id` | bigint |  | → `hr.employee` |
| `commission_role` | text |  |  |
| `split_percent` | numeric(5,2) |  |  |
| `gross_basis` | numeric(12,2) | yes |  |
| `amount` | numeric(10,2) |  |  |
| `is_chargeback` | boolean |  |  |
| `payroll_run_id` | bigint | yes | → `hr.payroll_run` |
| `calculated_at` | timestamp with time zone |  |  |

### Table `hr.employee`

Staff on payroll. Tax withholding and direct-deposit details stay with the payroll-tax provider (tax_profile_ref).

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `user_id` | bigint | yes | → `core.app_user` |
| `employee_number` | text |  |  |
| `first_name` | text |  |  |
| `last_name` | text |  |  |
| `department_id` | bigint | yes | → `core.department` |
| `job_title` | text |  |  |
| `pay_type` | text |  |  |
| `hourly_rate` | numeric(8,2) | yes |  |
| `annual_salary` | numeric(12,2) | yes |  |
| `flat_rate` | numeric(8,2) | yes |  |
| `draw_amount` | numeric(10,2) | yes |  |
| `pay_frequency` | text |  |  |
| `hire_date` | date |  |  |
| `termination_date` | date | yes |  |
| `tax_profile_ref` | text | yes |  |
| `created_at` | timestamp with time zone |  |  |
| `updated_at` | timestamp with time zone |  |  |

### Table `hr.employee_pay_plan`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `employee_id` | bigint |  | 🔑 → `hr.employee` |
| `pay_plan_id` | bigint |  | 🔑 → `hr.pay_plan` |
| `effective_from` | date |  | 🔑 |
| `effective_to` | date | yes |  |

### Table `hr.pay_plan`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `name` | text |  |  |
| `plan_role` | text |  |  |
| `rules` | jsonb |  |  |
| `effective_from` | date |  |  |
| `effective_to` | date | yes |  |

### Table `hr.payroll_item`

Gross pay lines for a run. Withholding and net pay are calculated by the payroll-tax provider.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `payroll_run_id` | bigint |  | → `hr.payroll_run` |
| `employee_id` | bigint |  | → `hr.employee` |
| `item_type` | text |  |  |
| `hours` | numeric(8,2) | yes |  |
| `rate` | numeric(10,4) | yes |  |
| `amount` | numeric(12,2) |  |  |
| `source_type` | text | yes |  |
| `source_id` | bigint | yes |  |
| `memo` | text | yes |  |

### Table `hr.payroll_run`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `rooftop_id` | bigint |  | → `core.rooftop` |
| `period_start` | date |  |  |
| `period_end` | date |  |  |
| `pay_date` | date |  |  |
| `status` | text |  |  |
| `approved_by` | bigint | yes | → `core.app_user` |
| `approved_at` | timestamp with time zone | yes |  |
| `journal_entry_id` | bigint | yes | → `acct.journal_entry` |

### Table `hr.time_punch`

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `employee_id` | bigint |  | → `hr.employee` |
| `clock_in` | timestamp with time zone |  |  |
| `clock_out` | timestamp with time zone | yes |  |
| `punch_type` | text |  |  |
| `edited_by` | bigint | yes | → `core.app_user` |
| `edit_reason` | text | yes |  |

## `audit` — Audit

### Table `audit.change_log`

Who changed what and when on sensitive tables (deals, prices, customers, GL, payroll). Insert-only.

| Column | Type | Null | Notes |
| --- | --- | --- | --- |
| `id` | bigint |  | 🔑 |
| `table_name` | text |  |  |
| `row_id` | bigint | yes |  |
| `action` | text |  |  |
| `changed_by` | bigint | yes |  |
| `changed_at` | timestamp with time zone |  |  |
| `old_row` | jsonb | yes |  |
| `new_row` | jsonb | yes |  |
| `changed_fields` | text[] | yes |  |
