# DM Samurai DMS — entity-relationship diagrams

One diagram per module (Mermaid; renders on GitHub, GitLab, VS Code and most docs tools). Tables from other modules appear when they are referenced. Shared lookups such as `core.rooftop` and `core.app_user` are left out of the module diagrams to keep them readable; every operational table has a `rooftop_id`.

## Core — organisation, users, security, counterparties

```mermaid
erDiagram
  core_tax_jurisdiction ||--o{ core_rooftop : "tax_jurisdiction_id"
  core_role ||--o{ core_role_permission : "role_id"
  core_permission ||--o{ core_role_permission : "permission_id"
  core_role ||--o{ core_user_rooftop_role : "role_id"
  core_app_user {
    bigint id PK
    bigint dealer_group_id FK
    bigint default_rooftop_id FK
    text email
    text first_name
    text last_name
    text display_name
  }
  core_dealer_group {
    bigint id PK
    text name
    text legal_name
    timestamp_with_time_zone created_at
    timestamp_with_time_zone updated_at
  }
  core_department {
    bigint id PK
    bigint rooftop_id FK
    text code
    text name
  }
  core_document_counter {
    bigint rooftop_id PK
    text doc_type PK
    text prefix
    bigint next_value
    integer pad_width
  }
  core_lender {
    bigint id PK
    bigint dealer_group_id FK
    text name
    text short_name
    boolean is_retail
    boolean is_lease
  }
  core_permission {
    bigint id PK
    text code
    text description
  }
  core_role {
    bigint id PK
    text code
    text name
  }
  core_role_permission {
    bigint role_id PK
    bigint permission_id PK
  }
  core_rooftop {
    bigint id PK
    bigint dealer_group_id FK
    bigint tax_jurisdiction_id FK
    text code
    text name
    text legal_name
    text_array franchise_makes
  }
  core_tax_jurisdiction {
    bigint id PK
    text name
    character state
    text county
    text city
  }
  core_user_rooftop_role {
    bigint user_id PK
    bigint rooftop_id PK
    bigint role_id PK
  }
  core_vendor {
    bigint id PK
    bigint dealer_group_id FK
    text name
    text vendor_type
    text account_number
    text phone
  }
```

## Inventory

```mermaid
erDiagram
  inv_vehicle ||--o{ inv_inventory_unit : "vehicle_id"
  core_lender ||--o{ inv_inventory_unit : "floorplan_lender_id"
  inv_inventory_unit ||--o{ inv_unit_option : "inventory_unit_id"
  inv_inventory_unit ||--o{ inv_unit_photo : "inventory_unit_id"
  inv_inventory_unit ||--o{ inv_price_change : "inventory_unit_id"
  inv_inventory_unit ||--o{ inv_recon_item : "inventory_unit_id"
  core_vendor ||--o{ inv_recon_item : "vendor_id"
  inv_inventory_unit ||--o{ inv_unit_transfer : "inventory_unit_id"
  svc_repair_order ||--o{ inv_recon_item : "repair_order_id"
  inv_inventory_unit {
    bigint id PK
    bigint rooftop_id FK
    bigint vehicle_id FK
    bigint floorplan_lender_id FK
    text stock_number
    text condition
    text status
    text acquisition_source
  }
  inv_price_change {
    bigint id PK
    bigint inventory_unit_id FK
    bigint changed_by FK
    text price_field
    numeric old_price
    numeric new_price
    text reason
  }
  inv_recon_item {
    bigint id PK
    bigint inventory_unit_id FK
    bigint vendor_id FK
    bigint repair_order_id FK
    text description
    text status
    numeric estimated_cost
    numeric actual_cost
  }
  inv_unit_option {
    bigint id PK
    bigint inventory_unit_id FK
    text option_code
    text description
    numeric msrp
    numeric invoice
  }
  inv_unit_photo {
    bigint id PK
    bigint inventory_unit_id FK
    text url
    integer sort_order
    boolean is_primary
    timestamp_with_time_zone taken_at
  }
  inv_unit_transfer {
    bigint id PK
    bigint inventory_unit_id FK
    bigint from_rooftop_id FK
    bigint to_rooftop_id FK
    bigint created_by FK
    text transfer_type
    text other_dealer_name
    numeric amount
    date transferred_on
  }
  inv_vehicle {
    bigint id PK
    character vin
    smallint model_year
    text make
    text model
  }
```

## CRM — customers, leads, BDC, appointments

```mermaid
erDiagram
  crm_customer ||--o{ crm_customer_address : "customer_id"
  crm_customer ||--o{ crm_customer_vehicle : "customer_id"
  inv_vehicle ||--o{ crm_customer_vehicle : "vehicle_id"
  crm_customer ||--o{ crm_lead : "customer_id"
  crm_lead_source ||--o{ crm_lead : "lead_source_id"
  inv_inventory_unit ||--o{ crm_lead : "interest_unit_id"
  crm_customer ||--o{ crm_activity : "customer_id"
  crm_lead ||--o{ crm_activity : "lead_id"
  crm_customer ||--o{ crm_appointment : "customer_id"
  crm_lead ||--o{ crm_appointment : "lead_id"
  inv_vehicle ||--o{ crm_appointment : "vehicle_id"
  crm_activity {
    bigint id PK
    bigint rooftop_id FK
    bigint customer_id FK
    bigint lead_id FK
    bigint user_id FK
    text activity_type
    text direction
    text outcome
    text body
  }
  crm_appointment {
    bigint id PK
    bigint rooftop_id FK
    bigint customer_id FK
    bigint lead_id FK
    bigint vehicle_id FK
    bigint assigned_user_id FK
    bigint created_by FK
    text appointment_type
    timestamp_with_time_zone starts_at
    timestamp_with_time_zone ends_at
    text status
  }
  crm_customer {
    bigint id PK
    bigint dealer_group_id FK
    bigint primary_rooftop_id FK
    text customer_number
    text customer_type
    text first_name
    text middle_name
  }
  crm_customer_address {
    bigint id PK
    bigint customer_id FK
    text address_type
    text line1
    text line2
    text city
  }
  crm_customer_vehicle {
    bigint id PK
    bigint customer_id FK
    bigint vehicle_id FK
    date owned_from
    date owned_to
    boolean purchased_here
    integer last_odometer
  }
  crm_lead {
    bigint id PK
    bigint rooftop_id FK
    bigint customer_id FK
    bigint lead_source_id FK
    bigint interest_unit_id FK
    bigint salesperson_id FK
    bigint bdc_rep_id FK
    text source_detail
    text interest_condition
    text interest_description
    boolean has_trade
  }
  crm_lead_source {
    bigint id PK
    bigint dealer_group_id FK
    text name
    text channel
    numeric monthly_cost
  }
```

## Parts

```mermaid
erDiagram
  parts_part ||--o{ parts_stock_movement : "part_id"
  core_vendor ||--o{ parts_purchase_order : "vendor_id"
  parts_purchase_order ||--o{ parts_purchase_order_line : "purchase_order_id"
  parts_part ||--o{ parts_purchase_order_line : "part_id"
  crm_customer ||--o{ parts_purchase_order_line : "special_order_customer_id"
  crm_customer ||--o{ parts_counter_ticket : "customer_id"
  parts_counter_ticket ||--o{ parts_counter_ticket_line : "counter_ticket_id"
  parts_part ||--o{ parts_counter_ticket_line : "part_id"
  parts_counter_ticket {
    bigint id PK
    bigint rooftop_id FK
    bigint customer_id FK
    bigint counter_person_id FK
    text ticket_number
    text sale_type
    text status
    numeric tax_amount
  }
  parts_counter_ticket_line {
    bigint id PK
    bigint counter_ticket_id FK
    bigint part_id FK
    numeric quantity
    numeric unit_cost
    numeric unit_price
  }
  parts_part {
    bigint id PK
    bigint rooftop_id FK
    text manufacturer
    text part_number
    text description
    text source_code
  }
  parts_purchase_order {
    bigint id PK
    bigint rooftop_id FK
    bigint vendor_id FK
    bigint created_by FK
    text po_number
    text order_type
    text status
    timestamp_with_time_zone ordered_at
  }
  parts_purchase_order_line {
    bigint id PK
    bigint purchase_order_id FK
    bigint part_id FK
    bigint special_order_customer_id FK
    numeric qty_ordered
    numeric qty_received
    numeric unit_cost
  }
  parts_stock_movement {
    bigint id PK
    bigint part_id FK
    bigint user_id FK
    text movement_type
    numeric quantity
    numeric unit_cost
    text reference_type
  }
```

## Service

```mermaid
erDiagram
  crm_customer ||--o{ svc_repair_order : "customer_id"
  inv_vehicle ||--o{ svc_repair_order : "vehicle_id"
  inv_inventory_unit ||--o{ svc_repair_order : "inventory_unit_id"
  crm_appointment ||--o{ svc_repair_order : "appointment_id"
  svc_repair_order ||--o{ svc_ro_job : "repair_order_id"
  svc_op_code ||--o{ svc_ro_job : "op_code_id"
  svc_ro_job ||--o{ svc_tech_time : "ro_job_id"
  svc_ro_job ||--o{ svc_ro_part : "ro_job_id"
  parts_part ||--o{ svc_ro_part : "part_id"
  svc_ro_job ||--o{ svc_ro_sublet : "ro_job_id"
  core_vendor ||--o{ svc_ro_sublet : "vendor_id"
  svc_repair_order ||--o{ svc_inspection_item : "repair_order_id"
  svc_ro_job ||--o{ svc_warranty_claim : "ro_job_id"
  hr_employee ||--o{ svc_ro_job : "technician_id"
  hr_employee ||--o{ svc_tech_time : "technician_id"
  svc_inspection_item {
    bigint id PK
    bigint repair_order_id FK
    text category
    text item
    text result
    text measurement
  }
  svc_op_code {
    bigint id PK
    bigint rooftop_id FK
    text code
    text description
    numeric default_hours
    text default_pay_type
  }
  svc_repair_order {
    bigint id PK
    bigint rooftop_id FK
    bigint customer_id FK
    bigint vehicle_id FK
    bigint inventory_unit_id FK
    bigint appointment_id FK
    bigint advisor_id FK
    text ro_number
    text ro_type
    text status
    text tag_number
  }
  svc_ro_job {
    bigint id PK
    bigint repair_order_id FK
    bigint op_code_id FK
    bigint technician_id FK
    character line_code
    text pay_type
    text complaint
    text cause
  }
  svc_ro_part {
    bigint id PK
    bigint ro_job_id FK
    bigint part_id FK
    numeric quantity
    numeric unit_cost
    numeric unit_price
    timestamp_with_time_zone issued_at
  }
  svc_ro_sublet {
    bigint id PK
    bigint ro_job_id FK
    bigint vendor_id FK
    text description
    text vendor_invoice_number
    numeric cost
    numeric price
  }
  svc_tech_time {
    bigint id PK
    bigint ro_job_id FK
    bigint technician_id FK
    timestamp_with_time_zone clock_in
    timestamp_with_time_zone clock_out
  }
  svc_warranty_claim {
    bigint id PK
    bigint ro_job_id FK
    text claim_number
    text claim_type
    text status
    numeric amount_claimed
  }
```

## Sales & F&I

```mermaid
erDiagram
  sales_deal ||--o{ sales_deal_lease : "deal_id"
  sales_deal ||--o{ sales_deal_fee : "deal_id"
  inv_inventory_unit ||--o{ sales_deal : "inventory_unit_id"
  crm_customer ||--o{ sales_deal : "buyer_id"
  crm_customer ||--o{ sales_deal : "co_buyer_id"
  crm_lead ||--o{ sales_deal : "lead_id"
  core_lender ||--o{ sales_deal : "lender_id"
  sales_deal ||--o{ sales_deal_quote : "deal_id"
  sales_deal ||--o{ sales_deal_trade : "deal_id"
  inv_vehicle ||--o{ sales_deal_trade : "vehicle_id"
  inv_inventory_unit ||--o{ sales_deal_trade : "inventory_unit_id"
  sales_deal ||--o{ sales_deal_rebate : "deal_id"
  sales_deal ||--o{ sales_deal_addon : "deal_id"
  sales_deal ||--o{ sales_credit_application : "deal_id"
  crm_customer ||--o{ sales_credit_application : "customer_id"
  sales_deal ||--o{ sales_lender_submission : "deal_id"
  core_lender ||--o{ sales_lender_submission : "lender_id"
  core_vendor ||--o{ sales_fi_product : "provider_id"
  sales_deal ||--o{ sales_deal_fi_product : "deal_id"
  sales_fi_product ||--o{ sales_deal_fi_product : "fi_product_id"
  sales_deal ||--o{ sales_deal_document : "deal_id"
  core_lender ||--o{ sales_deal_document : "required_by_lender_id"
  sales_deal ||--o{ sales_we_owe : "deal_id"
  svc_repair_order ||--o{ sales_we_owe : "repair_order_id"
  sales_credit_application {
    bigint id PK
    bigint deal_id FK
    bigint customer_id FK
    text applicant_role
    bytea ssn_encrypted
    character ssn_last4
    text housing_status
  }
  sales_deal {
    bigint id PK
    bigint rooftop_id FK
    bigint inventory_unit_id FK
    bigint buyer_id FK
    bigint co_buyer_id FK
    bigint lead_id FK
    bigint salesperson_id FK
    bigint salesperson2_id FK
    text deal_number
    text deal_type
    text sale_type
    text stage
  }
  sales_deal_addon {
    bigint id PK
    bigint deal_id FK
    text description
    numeric cost
    numeric price
    boolean is_taxable
  }
  sales_deal_document {
    bigint id PK
    bigint deal_id FK
    bigint required_by_lender_id FK
    text doc_type
    text status
    text file_url
    timestamp_with_time_zone signed_at
  }
  sales_deal_fee {
    bigint id PK
    bigint deal_id FK
    text fee_type
    text description
    numeric amount
    boolean is_taxable
  }
  sales_deal_fi_product {
    bigint id PK
    bigint deal_id FK
    bigint fi_product_id FK
    smallint term_months
    integer term_miles
    numeric deductible
    numeric cost
  }
  sales_deal_lease {
    bigint deal_id PK
    numeric residual_percent
    numeric residual_value
    numeric money_factor
    numeric buy_money_factor
  }
  sales_deal_quote {
    bigint id PK
    bigint deal_id FK
    bigint created_by FK
    smallint term_months
    numeric apr
    numeric cash_down
    numeric amount_financed
  }
  sales_deal_rebate {
    bigint id PK
    bigint deal_id FK
    text program_code
    text description
    numeric amount
    text rebate_type
  }
  sales_deal_trade {
    bigint id PK
    bigint deal_id FK
    bigint vehicle_id FK
    bigint appraised_by FK
    bigint inventory_unit_id FK
    integer odometer
    numeric allowance
    numeric acv
    numeric payoff_amount
  }
  sales_fi_product {
    bigint id PK
    bigint rooftop_id FK
    bigint provider_id FK
    text product_type
    text name
    numeric default_cost
    numeric default_price
  }
  sales_lender_submission {
    bigint id PK
    bigint deal_id FK
    bigint lender_id FK
    bigint submitted_by FK
    timestamp_with_time_zone submitted_at
    text decision
    timestamp_with_time_zone decision_at
    numeric approved_amount
  }
  sales_we_owe {
    bigint id PK
    bigint deal_id FK
    bigint repair_order_id FK
    text description
    numeric cost
    date due_on
    timestamp_with_time_zone completed_at
  }
```

## Accounting

```mermaid
erDiagram
  acct_journal_entry ||--o{ acct_vendor_payment : "journal_entry_id"
  acct_gl_account ||--o{ acct_gl_account : "parent_id"
  acct_journal ||--o{ acct_journal_entry : "journal_id"
  acct_journal_entry ||--o{ acct_journal_entry : "reverses_entry_id"
  core_vendor ||--o{ acct_vendor_payment : "vendor_id"
  acct_journal_entry ||--o{ acct_journal_line : "journal_entry_id"
  acct_gl_account ||--o{ acct_journal_line : "gl_account_id"
  crm_customer ||--o{ acct_receipt : "customer_id"
  core_lender ||--o{ acct_receipt : "lender_id"
  acct_journal_entry ||--o{ acct_receipt : "journal_entry_id"
  core_vendor ||--o{ acct_vendor_invoice : "vendor_id"
  parts_purchase_order ||--o{ acct_vendor_invoice : "purchase_order_id"
  acct_journal_entry ||--o{ acct_vendor_invoice : "journal_entry_id"
  acct_vendor_payment ||--o{ acct_vendor_payment_application : "vendor_payment_id"
  acct_vendor_invoice ||--o{ acct_vendor_payment_application : "vendor_invoice_id"
  acct_accounting_period {
    bigint rooftop_id PK
    date period_start PK
    bigint closed_by FK
    date period_end
    timestamp_with_time_zone closed_at
  }
  acct_gl_account {
    bigint id PK
    bigint rooftop_id FK
    bigint department_id FK
    bigint parent_id FK
    text account_number
    text name
    text account_type
    text normal_balance
  }
  acct_journal {
    bigint id PK
    bigint rooftop_id FK
    text code
    text name
  }
  acct_journal_entry {
    bigint id PK
    bigint rooftop_id FK
    bigint journal_id FK
    bigint reverses_entry_id FK
    bigint posted_by FK
    text entry_number
    date posting_date
    text description
    text source_type
  }
  acct_journal_line {
    bigint id PK
    bigint journal_entry_id FK
    bigint gl_account_id FK
    text control_number
    numeric debit
    numeric credit
    text memo
  }
  acct_receipt {
    bigint id PK
    bigint rooftop_id FK
    bigint customer_id FK
    bigint lender_id FK
    bigint received_by FK
    bigint journal_entry_id FK
    text receipt_number
    text payer_type
    text applies_to_type
    bigint applies_to_id
  }
  acct_vendor_invoice {
    bigint id PK
    bigint rooftop_id FK
    bigint vendor_id FK
    bigint purchase_order_id FK
    bigint journal_entry_id FK
    text invoice_number
    date invoice_date
    date due_date
    numeric amount
  }
  acct_vendor_payment {
    bigint id PK
    bigint rooftop_id FK
    bigint vendor_id FK
    bigint journal_entry_id FK
    text method
    text check_number
    numeric amount
    date paid_on
  }
  acct_vendor_payment_application {
    bigint vendor_payment_id PK
    bigint vendor_invoice_id PK
    numeric amount
  }
```

## HR, commissions & payroll

```mermaid
erDiagram
  hr_employee ||--o{ hr_time_punch : "employee_id"
  hr_employee ||--o{ hr_employee_pay_plan : "employee_id"
  hr_pay_plan ||--o{ hr_employee_pay_plan : "pay_plan_id"
  acct_journal_entry ||--o{ hr_payroll_run : "journal_entry_id"
  sales_deal ||--o{ hr_deal_commission : "deal_id"
  hr_employee ||--o{ hr_deal_commission : "employee_id"
  hr_payroll_run ||--o{ hr_deal_commission : "payroll_run_id"
  hr_payroll_run ||--o{ hr_payroll_item : "payroll_run_id"
  hr_employee ||--o{ hr_payroll_item : "employee_id"
  hr_deal_commission {
    bigint id PK
    bigint deal_id FK
    bigint employee_id FK
    bigint payroll_run_id FK
    text commission_role
    numeric split_percent
    numeric gross_basis
    numeric amount
  }
  hr_employee {
    bigint id PK
    bigint rooftop_id FK
    bigint user_id FK
    bigint department_id FK
    text employee_number
    text first_name
    text last_name
    text job_title
  }
  hr_employee_pay_plan {
    bigint employee_id PK
    bigint pay_plan_id PK
    date effective_from PK
    date effective_to
  }
  hr_pay_plan {
    bigint id PK
    bigint rooftop_id FK
    text name
    text plan_role
    jsonb rules
    date effective_from
  }
  hr_payroll_item {
    bigint id PK
    bigint payroll_run_id FK
    bigint employee_id FK
    text item_type
    numeric hours
    numeric rate
    numeric amount
  }
  hr_payroll_run {
    bigint id PK
    bigint rooftop_id FK
    bigint approved_by FK
    bigint journal_entry_id FK
    date period_start
    date period_end
    date pay_date
    text status
  }
  hr_time_punch {
    bigint id PK
    bigint employee_id FK
    bigint edited_by FK
    timestamp_with_time_zone clock_in
    timestamp_with_time_zone clock_out
    text punch_type
    text edit_reason
  }
```
