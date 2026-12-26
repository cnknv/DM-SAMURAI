-- SPDX-License-Identifier: AGPL-3.0-or-later
-- migrate:up
-- Suppliers screen (Service → Suppliers): a supplier can be a person, not only a business.
ALTER TABLE master.vendor DROP CONSTRAINT vendor_vendor_type_check;
ALTER TABLE master.vendor ADD CONSTRAINT vendor_vendor_type_check CHECK (vendor_type IN ('auction','wholesaler','transport','mechanic','body_shop',
  'detail','parts','title_service','gps','insurance','repo_agent','marketing','individual','other'));
ALTER TABLE master.vendor ADD COLUMN notes TEXT;

-- migrate:down
ALTER TABLE master.vendor DROP COLUMN notes;
UPDATE master.vendor SET vendor_type = 'other' WHERE vendor_type = 'individual';
ALTER TABLE master.vendor DROP CONSTRAINT vendor_vendor_type_check;
ALTER TABLE master.vendor ADD CONSTRAINT vendor_vendor_type_check CHECK (vendor_type IN ('auction','wholesaler','transport','mechanic','body_shop',
  'detail','parts','title_service','gps','insurance','repo_agent','marketing','other'));
