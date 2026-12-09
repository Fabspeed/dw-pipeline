-- Data-quality checks on the product classification workbook and its fit with Odoo.
--   SKU tab      -> ref.product_catalog  (one row per SKU)
--   Fitment tab  -> ref.product_fitment  (one row per product x vehicle)
-- One row per SKU/product per failed check. revenue_90d (net invoiced on product lines; for fitment
-- checks, across all SKUs of the product) ranks what to fix first.
--   severity 'error'   : wrong or unusable data; sales would be misclassified
--   severity 'warning' : likely wrong, or new and needs classifying
-- Checks needing the raw sheet (formula errors, duplicate / missing SKUs, orphan variants, reused
-- product codes, unparseable years) run in ops/catalog/normalize_product_catalog.py before loading.
CREATE SCHEMA IF NOT EXISTS quality OPTIONS (location = 'US', description = 'Data-quality checks');

CREATE OR REPLACE VIEW quality.product_catalog_issues
OPTIONS (description = 'Product workbook issues: one row per SKU/product per failed check, ranked by 90-day revenue') AS
WITH c AS (SELECT * FROM staging.stg_catalog__products),
f AS (SELECT * FROM staging.stg_catalog__fitment),
op AS (SELECT * FROM staging.stg_odoo__products),
rev_sku AS (
  SELECT p.sku, SUM(-l.balance) AS revenue_90d
  FROM raw_odoo.account_move_line l
  JOIN raw_odoo.account_move mv ON mv.id = l.move_id
  JOIN op p ON p.product_id = l.product_id
  WHERE mv.state = 'posted' AND mv.move_type IN ('out_invoice', 'out_refund') AND l.display_type = 'product'
    AND mv.invoice_date >= DATE_SUB(CURRENT_DATE('America/New_York'), INTERVAL 90 DAY)
    AND p.is_product_line
  GROUP BY 1
),
rev_product AS (  -- by product: all SKUs whose fitment comes from that product
  SELECT p.fitment_product_sku AS product_sku, SUM(r.revenue_90d) AS revenue_90d
  FROM rev_sku r JOIN (SELECT DISTINCT sku, fitment_product_sku FROM op) p USING (sku)
  WHERE p.fitment_product_sku IS NOT NULL GROUP BY 1
),
fitment_categories AS (SELECT x AS main_category FROM UNNEST(['Exhaust', 'Air Intake', 'Tuning', 'Packages']) x),
no_fitment_needed AS (SELECT x AS product_category FROM UNNEST(['Semi-Finished Assembly and Labor', 'FS INTERNAL ONLY', 'Shipping Charges', 'Discounts', 'Accessories and Apparel']) x),
code_make AS (  -- SKU make code (POR, CHEVY ...) -> make, where the sheet agrees >= 90%
  SELECT sku_make_code, make FROM (
    SELECT c.sku_make_code, sf.make, SUM(sf.allocation_weight) AS n,
      SUM(SUM(sf.allocation_weight)) OVER (PARTITION BY c.sku_make_code) AS tot
    FROM c JOIN staging.stg_catalog__sku_fitment sf USING (sku)
    WHERE c.sku_make_code IS NOT NULL AND NOT sf.is_universal GROUP BY 1, 2)
  WHERE n / tot >= 0.9 AND tot >= 5
),
product_rows AS (  -- category of the Product row, for variants
  SELECT sku AS product_sku, main_category, product_category, product_sub_category FROM c WHERE item_type = 'Product'
),
checks AS (
  -- ---------- SKU tab ----------
  SELECT 'sku' AS tab, sku, source_row AS sheet_row, 'missing_category' AS check_name, 'error' AS severity,
    CONCAT('Blank: ', ARRAY_TO_STRING(ARRAY(SELECT x FROM UNNEST([
      IF(main_category IS NULL, 'Main Category', NULL), IF(product_category IS NULL, 'Product Category', NULL),
      IF(product_sub_category IS NULL, 'Product Sub-Category', NULL)]) x WHERE x IS NOT NULL), ', ')) AS detail
  FROM c WHERE main_category IS NULL OR product_category IS NULL OR product_sub_category IS NULL

  UNION ALL SELECT 'sku', c.sku, c.source_row, 'variant_category_differs', 'warning',
    CONCAT('Variant category "', c.main_category, ' > ', c.product_category, ' > ', c.product_sub_category,
           '" differs from its product ', c.product_sku, ' "', pr.main_category, ' > ', pr.product_category, ' > ', pr.product_sub_category, '"')
  FROM c JOIN product_rows pr USING (product_sku)
  WHERE c.item_type = 'SKU' AND (c.main_category != pr.main_category OR c.product_category != pr.product_category
                                 OR c.product_sub_category != pr.product_sub_category)

  UNION ALL SELECT 'sku', sku, source_row, 'product_without_fitment', IF(item_type = 'Non SKU Product', 'warning', 'error'),
    CONCAT(main_category, ' product with no rows on the fitment tab')
  FROM c WHERE item_type IN ('Product', 'Non SKU Product') AND fitment_product_sku IS NULL
    AND main_category IN (SELECT main_category FROM fitment_categories)
    AND IFNULL(product_category, '') NOT IN (SELECT product_category FROM no_fitment_needed)

  UNION ALL SELECT 'sku', c.sku, c.source_row, 'sku_make_mismatch', 'error',
    CONCAT('SKU code ', c.sku_make_code, ' usually means ', cm.make, ' but the product fits ', c.makes)
  FROM c JOIN code_make cm USING (sku_make_code)
  WHERE c.makes IS NOT NULL AND NOT c.is_universal
    AND cm.make NOT IN UNNEST(SPLIT(c.makes, ', '))

  UNION ALL SELECT 'sku', c.sku, c.source_row, 'inactive_but_selling', 'warning',
    'SKU is marked DO NOT USE / OLD / HOLD but sold in the last 90 days'
  FROM c JOIN rev_sku USING (sku) WHERE c.is_flagged_inactive

  -- ---------- Fitment tab (one row per product) ----------
  UNION ALL SELECT 'fitment', product_sku, MIN(sheet_row), 'fitment_product_not_on_sku_tab', 'warning',
    CONCAT('Product Code/SKU (BigCommerce ', MAX(bc_product_ids), ') has fitment but is not on the SKU tab')
  FROM f WHERE product_sku NOT IN (SELECT sku FROM c) GROUP BY product_sku

  UNION ALL SELECT 'fitment', product_sku, MIN(sheet_row), 'missing_brand', 'warning', 'Brand is blank'
  FROM f GROUP BY product_sku HAVING MAX(brand) IS NULL

  UNION ALL SELECT 'fitment', product_sku, sheet_row, 'partial_fitment', 'warning',
    CONCAT(make, ' with ', IF(model = 'All / Unspecified', 'no Model', 'no Generation'), ' - fits every ',
           IF(model = 'All / Unspecified', make, CONCAT(make, ' ', model)), '?')
  FROM f WHERE NOT is_universal AND (model = 'All / Unspecified' OR generation = 'All / Unspecified')

  UNION ALL SELECT 'fitment', product_sku, sheet_row, 'missing_years', 'warning',
    CONCAT('No Taxonomy Model Years for ', make, ' ', model, ' ', generation)
  FROM f WHERE NOT is_universal AND years_label IS NULL

  UNION ALL SELECT 'fitment', product_sku, sheet_row, 'bad_year_range', 'error',
    CONCAT('Taxonomy Model Years ', years_label, ' ends before it starts')
  FROM f WHERE year_end < year_start

  UNION ALL SELECT 'fitment', product_sku, MIN(sheet_row), 'repeated_vehicle', 'warning',
    CONCAT(make, ' ', model, ' ', generation, ' appears ', CAST(COUNT(*) AS STRING), ' times for this product (years/sub-models differ)')
  FROM f GROUP BY product_sku, make, model, generation HAVING COUNT(*) > 1


  -- ---------- Odoo vs the workbook ----------
  UNION ALL SELECT 'odoo', r.sku, NULL, 'sold_not_in_sheet', 'error', 'Invoiced in the last 90 days but not on the SKU tab'
  FROM rev_sku r WHERE r.sku NOT IN (SELECT sku FROM c)

  UNION ALL SELECT 'odoo', sku, NULL, 'sold_without_fitment', 'error',
    CONCAT('Invoiced in the last 90 days; ', main_category, ' product with no product fitment (', fitment_source, ')')
  FROM op WHERE is_product_line AND fitment_product_sku IS NULL
    AND main_category IN (SELECT main_category FROM fitment_categories)
    AND sku IN (SELECT sku FROM rev_sku) AND sku IN (SELECT sku FROM c)

  UNION ALL SELECT 'odoo', p.sku, NULL, 'new_product_not_in_sheet', 'warning',
    CONCAT('New Odoo product created ', CAST(DATE(p.created_at, 'America/New_York') AS STRING),
      ' - add it to the sheet')
  FROM op p
  WHERE p.sku NOT IN (SELECT sku FROM c) AND p.is_product_line AND p.is_active
    AND p.created_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 45 DAY)
    AND p.sku NOT IN (SELECT sku FROM rev_sku)

)
SELECT
  ch.severity,
  ch.check_name,
  ch.tab,
  ch.sku,
  ch.sheet_row,
  ch.detail,
  ROUND(IFNULL(IF(ch.tab = 'fitment', rp.revenue_90d, rs.revenue_90d), 0), 2) AS revenue_90d,
  CURRENT_TIMESTAMP() AS checked_at
FROM checks ch
LEFT JOIN rev_sku rs ON rs.sku = ch.sku
LEFT JOIN rev_product rp ON rp.product_sku = ch.sku
QUALIFY ROW_NUMBER() OVER (PARTITION BY ch.tab, ch.sku, ch.check_name ORDER BY ch.sheet_row, ch.detail) = 1;

CREATE OR REPLACE VIEW quality.product_catalog_issue_summary
OPTIONS (description = 'Count of product-workbook issues per check, with 90-day revenue affected') AS
SELECT severity, check_name, tab, COUNT(*) AS items, COUNTIF(revenue_90d != 0) AS items_sold_90d, ROUND(SUM(revenue_90d)) AS revenue_90d
FROM quality.product_catalog_issues
GROUP BY 1, 2, 3;
