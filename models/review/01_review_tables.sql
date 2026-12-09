-- Product master data is kept in BigQuery (decision: Kabeer, 2026-12-08). The review app writes here.
--   ref.product_catalog        one row per SKU: item type, parent product, category tree, flags
--   ref.product_fitment        one row per product x vehicle (make / model / generation / years)
--   ref.product_review_log     every Verify / Edit / Ignore / Reopen decision (append-only)
--   ref.product_change_log     every field changed through the app (append-only audit trail)
-- The spreadsheet loader (ops/catalog) is now only for one-off imports: it must not replace these
-- tables any more, or edits made in the app would be lost.

ALTER TABLE ref.product_catalog ADD COLUMN IF NOT EXISTS record_source STRING OPTIONS (description = 'sheet_import or review_app');
ALTER TABLE ref.product_catalog ADD COLUMN IF NOT EXISTS updated_by STRING;
ALTER TABLE ref.product_catalog ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP;
ALTER TABLE ref.product_fitment ADD COLUMN IF NOT EXISTS record_source STRING OPTIONS (description = 'sheet_import or review_app');
ALTER TABLE ref.product_fitment ADD COLUMN IF NOT EXISTS updated_by STRING;
ALTER TABLE ref.product_fitment ADD COLUMN IF NOT EXISTS updated_at TIMESTAMP;
UPDATE ref.product_catalog SET record_source = 'sheet_import', updated_at = loaded_at WHERE record_source IS NULL;
UPDATE ref.product_fitment SET record_source = 'sheet_import', updated_at = loaded_at WHERE record_source IS NULL;

CREATE TABLE IF NOT EXISTS ref.product_review_log (
  review_id STRING DEFAULT GENERATE_UUID(),
  sku STRING NOT NULL OPTIONS (description = 'UPPER(TRIM(SKU)), as in ref.product_catalog'),
  decision STRING NOT NULL OPTIONS (description = 'verified | edited | ignored | reopened'),
  product_class STRING OPTIONS (description = 'Class shown in the app when decided: Web product, Internal part, Odoo only'),
  reasons STRING OPTIONS (description = 'Queue reasons shown when decided'),
  note STRING,
  decided_by STRING,
  decided_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP()
)
OPTIONS (description = 'Product review decisions from the review app; the latest row per SKU is its status');

CREATE TABLE IF NOT EXISTS ref.product_change_log (
  change_id STRING DEFAULT GENERATE_UUID(),
  sku STRING NOT NULL,
  table_name STRING NOT NULL OPTIONS (description = 'product_catalog or product_fitment'),
  action STRING NOT NULL OPTIONS (description = 'insert | update | delete'),
  field STRING,
  old_value STRING,
  new_value STRING,
  changed_by STRING,
  changed_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP()
)
OPTIONS (description = 'Audit trail of product master-data edits made in the review app');
