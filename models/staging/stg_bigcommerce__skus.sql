-- One row per BigCommerce SKU (variant SKUs; a product with no options has one base variant).
-- Products with no SKU on any variant get a placeholder SKU 'BC#<product id>' so they still surface.
CREATE OR REPLACE VIEW staging.stg_bigcommerce__skus
OPTIONS (description = 'BigCommerce catalog, one row per SKU, with completeness fields for the product review queue') AS
WITH cat AS (
  SELECT p.product_id, ARRAY_AGG(c.name IGNORE NULLS ORDER BY c.name) AS category_names
  FROM raw_bigcommerce.products p, UNNEST(p.category_ids) AS cid
  LEFT JOIN raw_bigcommerce.categories c ON c.category_id = cid
  GROUP BY 1
),
v AS (
  SELECT product_id, variant_id, UPPER(TRIM(sku)) AS sku, options, calculated_price, price,
         COALESCE(calculated_weight, weight) AS weight, width, height, depth
  FROM raw_bigcommerce.product_variants
),
vs AS (
  SELECT product_id, COUNT(*) AS variant_count, COUNTIF(sku IS NULL OR sku = '') AS variants_without_sku
  FROM v GROUP BY 1
)
SELECT
  COALESCE(NULLIF(v.sku, ''), CONCAT('BC#', p.product_id)) AS sku,
  p.product_id AS bc_product_id,
  v.variant_id AS bc_variant_id,
  p.name AS bc_name,
  v.options AS bc_options,
  p.is_visible AS bc_is_visible,
  p.availability AS bc_availability,
  p.url AS bc_url,
  b.name AS bc_brand,
  IFNULL(cat.category_names, []) AS bc_categories,
  COALESCE(v.calculated_price, v.price, p.price) AS bc_price,
  COALESCE(v.weight, p.weight) AS bc_weight,
  COALESCE(NULLIF(v.width, 0), p.width) AS bc_width,
  COALESCE(NULLIF(v.height, 0), p.height) AS bc_height,
  COALESCE(NULLIF(v.depth, 0), p.depth) AS bc_depth,
  p.description_text_length AS bc_description_length,
  p.image_count AS bc_image_count,
  p.page_title AS bc_page_title,
  p.meta_description AS bc_meta_description,
  IFNULL(vs.variants_without_sku, 0) AS bc_variants_without_sku,
  p.date_created AS bc_created_at,
  p.date_modified AS bc_modified_at
FROM raw_bigcommerce.products p
LEFT JOIN v USING (product_id)
LEFT JOIN vs USING (product_id)
LEFT JOIN cat USING (product_id)
LEFT JOIN raw_bigcommerce.brands b ON b.brand_id = p.brand_id
-- a product whose variants all lack a SKU appears once, under its placeholder
QUALIFY v.sku IS NOT NULL AND v.sku != ''
     OR ROW_NUMBER() OVER (PARTITION BY p.product_id ORDER BY v.variant_id) = 1 AND IFNULL(vs.variants_without_sku, 0) = IFNULL(vs.variant_count, 0);
