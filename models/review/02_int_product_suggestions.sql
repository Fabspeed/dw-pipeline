-- Suggested classification for any Odoo product, learned from the products already classified.
--   category  1. product code: the 4th part of FS.<MAKE>.<PLATFORM>.<CODE>.. (e.g. SC, VLV, LP, SHDR)
--             2. internal part number family: first 3 digits of 000-XXXX-... (e.g. 023 -> Semi-Finished)
--             3. the Odoo category
--             each used only when >= 60% of classified products with that key share one category
--   fitment   SKU family (FS.CHEVY.C8Z06.*), or the platform part of an internal part number (023-0997-...)
--   brand     the SKU's first token (FS, EVE, NMBND ...), when >= 80% agree
CREATE OR REPLACE VIEW staging.int_product_suggestions
OPTIONS (description = 'Suggested category, fitment and brand per Odoo product, learned from classified products') AS
WITH c AS (
  SELECT c.sku, c.main_category, c.product_category, c.product_sub_category, c.brand, c.make, c.model, c.generation,
    REGEXP_EXTRACT(c.sku, r'^(?:FS|EV)\.[A-Z0-9]+\.[A-Z0-9]+\.([A-Z0-9]+)') AS code_key,
    REGEXP_EXTRACT(c.sku, r'^([0-9]{3})-') AS part_prefix,
    REGEXP_EXTRACT(c.sku, r'^[0-9]{3}-([A-Z0-9]{4})-') AS part_platform,
    REGEXP_EXTRACT(c.sku, r'^([A-Z0-9]+)[.\-]') AS brand_key,
    o.odoo_category
  FROM staging.stg_catalog__products c
  LEFT JOIN (SELECT sku, ANY_VALUE(odoo_category) AS odoo_category FROM staging.stg_odoo__products GROUP BY 1) o USING (sku)
  WHERE c.main_category IS NOT NULL
),
cat_rows AS (
  SELECT 'code' AS key_type, code_key AS k, main_category, product_category, product_sub_category FROM c WHERE code_key IS NOT NULL
  UNION ALL SELECT 'part', part_prefix, main_category, product_category, product_sub_category FROM c WHERE part_prefix IS NOT NULL
  UNION ALL SELECT 'odoo', odoo_category, main_category, product_category, product_sub_category FROM c WHERE odoo_category IS NOT NULL
),
cat_map AS (
  SELECT key_type, k, main_category, product_category, product_sub_category, share FROM (
    SELECT key_type, k, main_category, product_category, product_sub_category,
      COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY key_type, k) AS share,
      ROW_NUMBER() OVER (PARTITION BY key_type, k ORDER BY COUNT(*) DESC) AS rn
    FROM cat_rows GROUP BY 1, 2, 3, 4, 5)
  WHERE rn = 1 AND share >= 0.6
),
platform_map AS (  -- internal part platform code -> vehicle, from classified part numbers with fitment
  SELECT part_platform, make, model, generation FROM (
    SELECT part_platform, make, model, generation, COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY part_platform) AS share,
      ROW_NUMBER() OVER (PARTITION BY part_platform ORDER BY COUNT(*) DESC) AS rn
    FROM c WHERE part_platform IS NOT NULL AND make IS NOT NULL AND make NOT IN ('Multiple makes', 'Universal')
    GROUP BY 1, 2, 3, 4)
  WHERE rn = 1 AND share >= 0.6
),
brand_map AS (
  SELECT brand_key, brand FROM (
    SELECT brand_key, brand, COUNT(*) / SUM(COUNT(*)) OVER (PARTITION BY brand_key) AS share,
      ROW_NUMBER() OVER (PARTITION BY brand_key ORDER BY COUNT(*) DESC) AS rn
    FROM c WHERE brand_key IS NOT NULL AND brand IS NOT NULL GROUP BY 1, 2)
  WHERE rn = 1 AND share >= 0.8
),
p AS (
  SELECT p.product_id, p.sku, p.odoo_category, p.sku_family_key,
    REGEXP_EXTRACT(p.sku, r'^(?:FS|EV)\.[A-Z0-9]+\.[A-Z0-9]+\.([A-Z0-9]+)') AS code_key,
    REGEXP_EXTRACT(p.sku, r'^([0-9]{3})-') AS part_prefix,
    REGEXP_EXTRACT(p.sku, r'^[0-9]{3}-([A-Z0-9]{4})-') AS part_platform,
    REGEXP_EXTRACT(p.sku, r'^([A-Z0-9]+)[.\-]') AS brand_key
  FROM staging.stg_odoo__products p
)
SELECT
  p.product_id,
  p.sku,
  COALESCE(mc.main_category, mp.main_category, mo.main_category) AS suggested_main_category,
  COALESCE(mc.product_category, mp.product_category, mo.product_category) AS suggested_product_category,
  COALESCE(mc.product_sub_category, mp.product_sub_category, mo.product_sub_category) AS suggested_product_sub_category,
  CASE WHEN mc.k IS NOT NULL THEN CONCAT('product code ', p.code_key)
       WHEN mp.k IS NOT NULL THEN CONCAT('part number family ', p.part_prefix, '-')
       WHEN mo.k IS NOT NULL THEN CONCAT('Odoo category ', p.odoo_category) END AS category_basis,
  COALESCE(ff.make, pm.make) AS suggested_make,
  COALESCE(ff.model, pm.model) AS suggested_model,
  COALESCE(ff.generation, pm.generation) AS suggested_generation,
  CASE WHEN ff.make IS NOT NULL THEN CONCAT('SKU family ', p.sku_family_key)
       WHEN pm.make IS NOT NULL THEN CONCAT('part number platform ', p.part_platform) END AS fitment_basis,
  bm.brand AS suggested_brand
FROM p
LEFT JOIN cat_map mc ON mc.key_type = 'code' AND mc.k = p.code_key
LEFT JOIN cat_map mp ON mp.key_type = 'part' AND mp.k = p.part_prefix
LEFT JOIN cat_map mo ON mo.key_type = 'odoo' AND mo.k = p.odoo_category
LEFT JOIN staging.int_sku_family_fitment ff ON ff.sku_family_key = p.sku_family_key
LEFT JOIN platform_map pm ON pm.part_platform = p.part_platform
LEFT JOIN brand_map bm ON bm.brand_key = p.brand_key;
