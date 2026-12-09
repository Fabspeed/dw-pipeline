-- Product fitment (make / model / generation / years), one row per product x fitment.
-- One-to-many: a product can fit many vehicles. Source: ref.product_fitment ("MMG - Concat" tab).
-- A Product Code/SKU reused on several BigCommerce products is collapsed to one set of fitment rows.
CREATE OR REPLACE VIEW staging.stg_catalog__fitment
OPTIONS (description = 'Product-level fitment, one row per product_sku x make/model/generation/years (one-to-many)') AS
SELECT
  product_sku,
  STRING_AGG(DISTINCT bc_product_id, ', ' ORDER BY bc_product_id) AS bc_product_ids,
  MAX(brand) AS brand,
  make,
  model,
  generation,
  years_label,
  MIN(year_start) AS year_start,
  MAX(year_end) AS year_end,
  LOGICAL_OR(is_current_generation) AS is_current_generation,
  sub_models,
  MAX(sub_model_count) AS sub_model_count,
  LOGICAL_OR(is_universal) AS is_universal,
  MIN(source_row) AS sheet_row,
  TO_HEX(MD5(CONCAT(product_sku, '|', make, '|', model, '|', generation, '|', IFNULL(years_label, ''), '|', IFNULL(sub_models, '')))) AS fitment_key
FROM ref.product_fitment
GROUP BY product_sku, make, model, generation, years_label, sub_models;
