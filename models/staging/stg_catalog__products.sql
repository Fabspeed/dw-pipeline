-- Product classification sheet, one row per SKU, with its product's fitment pushed down.
-- product_sku: the "Product" row a variant sits under (itself for Product and Non SKU Product rows).
-- Fitment comes from the product; if the product has no fitment rows, from rows keyed on the SKU itself.
-- make / model / generation are the product's rolled-up values (staging.stg_catalog__fitment_rollup);
-- for every vehicle a SKU fits, use staging.stg_catalog__sku_fitment.
CREATE OR REPLACE VIEW staging.stg_catalog__products
OPTIONS (description = 'Product classification by SKU, with product-level fitment pushed down and rolled up') AS
WITH c AS (SELECT * FROM ref.product_catalog),
fp AS (SELECT DISTINCT product_sku FROM staging.stg_catalog__fitment)
SELECT
  c.sku,
  c.item_type,
  c.product_sku,
  c.main_category,
  c.product_category,
  c.product_sub_category,
  c.track_only,
  c.fs_mto,
  c.eo_req,
  c.is_flagged_inactive,
  c.source_row,
  r.product_sku AS fitment_product_sku,
  r.brand,
  IFNULL(r.fitment_count, 0) AS fitment_count,
  r.make,
  r.model,
  r.generation,
  r.makes,
  r.fitments,
  r.min_year,
  r.max_year,
  r.is_universal,
  -- Fabspeed SKUs read FS.<MAKE>.<PLATFORM>.<PRODUCT>[.<VARIANT>]; the family is <MAKE>.<PLATFORM>.
  REGEXP_EXTRACT(c.sku, r'^(?:FS|EV)\.([A-Z0-9]+\.[A-Z0-9]+)') AS sku_family_key,
  REGEXP_EXTRACT(c.sku, r'^(?:FS|EV)\.([A-Z0-9]+)\.') AS sku_make_code
FROM c
LEFT JOIN fp fp_product ON fp_product.product_sku = c.product_sku
LEFT JOIN fp fp_self ON fp_self.product_sku = c.sku
LEFT JOIN staging.stg_catalog__fitment_rollup r ON r.product_sku = COALESCE(fp_product.product_sku, fp_self.product_sku);
