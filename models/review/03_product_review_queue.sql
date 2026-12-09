-- Products that need a person: new or incomplete products, with what is missing and a suggested
-- classification. Covers every SKU in Odoo (product lines) or BigCommerce.
--
-- product_class
--   Internal part  internal part number (000-XXXX-...), an Odoo MFG / semi-finished / hardware category, or
--                  the catalog's "Semi-Finished Assembly and Labor": auto-classified from the SKU, to be verified
--   Web product    in BigCommerce, a Product / SKU row in the catalog, or an FS / EV / EVE SKU not yet in either
--   Odoo only      neither: needs no extra data and is not queued
-- Required data
--   Web product    in the catalog, all three category levels, brand, and fitment when the main category is a
--                  core category (Exhaust, Air Intake, Tuning, Packages). Other categories (apparel, universal
--                  parts) may have no fitment. If it is in BigCommerce (visible, or created in the last 90 days):
--                  a BigCommerce category and brand, weight, all three dimensions, a description of at least
--                  50 characters, an image, a price and a SKU on every variant.
--   Warnings (shown, but never put a product in the queue on their own): no SEO page title in BigCommerce.
--   Internal part  in the catalog with a category (the suggestion is pre-filled), verified once
-- A product leaves the queue when its latest decision is verified or ignored. Edited products stay
-- until nothing is missing. Scope: active products created or sold in the last 365 days.
CREATE OR REPLACE VIEW quality.product_review_queue
OPTIONS (description = 'Product review queue for the review app: one row per SKU that is new or missing required data') AS
WITH odoo AS (
  SELECT sku,
    ANY_VALUE(odoo_product_name) AS odoo_product_name,
    ARRAY_AGG(product_id ORDER BY product_id) AS product_ids,
    ANY_VALUE(odoo_category) AS odoo_category,
    MIN(created_at) AS created_at,
    LOGICAL_OR(is_active) AS is_active,
    ANY_VALUE(line_type) AS line_type
  FROM staging.stg_odoo__products
  WHERE is_product_line
  GROUP BY sku
),
bc AS (
  SELECT * FROM staging.stg_bigcommerce__skus
  WHERE bc_is_visible OR bc_created_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 90 DAY)
  QUALIFY ROW_NUMBER() OVER (PARTITION BY sku ORDER BY bc_is_visible DESC, bc_product_id) = 1
),
p AS (
  SELECT
    sku,
    COALESCE(odoo.odoo_product_name, bc.bc_name) AS odoo_product_name,
    odoo.product_ids, odoo.odoo_category,
    LEAST(IFNULL(odoo.created_at, bc.bc_created_at), IFNULL(bc.bc_created_at, odoo.created_at)) AS created_at,
    IFNULL(odoo.is_active, TRUE) AS is_active,
    odoo.sku IS NOT NULL AS in_odoo,
    bc.sku IS NOT NULL AS in_bigcommerce,
    bc.* EXCEPT (sku)
  FROM odoo FULL JOIN bc USING (sku)
),
rev AS (
  SELECT sku, ROUND(SUM(net_sales), 2) AS net_sales_365d, MAX(invoice_date) AS last_invoiced
  FROM marts.fct_revenue_lines
  WHERE invoice_date >= DATE_SUB(CURRENT_DATE('America/New_York'), INTERVAL 365 DAY) AND is_sales_line
  GROUP BY 1
),
last_decision AS (
  SELECT sku, decision, decided_by, decided_at, note
  FROM ref.product_review_log
  QUALIFY ROW_NUMBER() OVER (PARTITION BY sku ORDER BY decided_at DESC) = 1
),
x AS (
  SELECT
    p.*,
    c.sku IS NOT NULL AS in_catalog,
    c.item_type AS catalog_item_type,
    c.product_sku AS catalog_product_sku,
    c.main_category, c.product_category, c.product_sub_category,
    c.brand, c.fitment_count, c.fitments,
    CASE
      WHEN REGEXP_CONTAINS(p.sku, r'^[0-9]{3}-')
        OR STARTS_WITH(IFNULL(p.odoo_category, ''), 'MFG')
        OR REGEXP_CONTAINS(IFNULL(p.odoo_category, ''), r'^(Semi-Finished Assembly|Hardware|Brackets|Tubing|Flanges)')
        OR c.product_category = 'Semi-Finished Assembly and Labor' THEN 'Internal part'
      WHEN p.in_bigcommerce OR c.item_type IN ('Product', 'SKU') THEN 'Web product'
      WHEN c.sku IS NULL AND REGEXP_CONTAINS(p.sku, r'^(FS|EV|EVE)[.\-]') THEN 'Web product'
      ELSE 'Odoo only'
    END AS product_class,
    rev.net_sales_365d, rev.last_invoiced,
    d.decision AS last_decision, d.decided_by, d.decided_at, d.note AS decision_note
  FROM p
  LEFT JOIN staging.stg_catalog__products c USING (sku)
  LEFT JOIN rev USING (sku)
  LEFT JOIN last_decision d USING (sku)
),
r AS (
  SELECT x.*,
    ARRAY(SELECT reason FROM UNNEST([
      IF(NOT in_catalog, 'Not in product catalog', NULL),
      IF(in_catalog AND (main_category IS NULL OR product_category IS NULL OR product_sub_category IS NULL), 'Missing category', NULL),
      IF(product_class = 'Web product' AND in_catalog AND brand IS NULL, 'Missing brand', NULL),
      IF(product_class = 'Web product' AND in_catalog AND main_category IN ('Exhaust', 'Air Intake', 'Tuning', 'Packages')
         AND IFNULL(fitment_count, 0) = 0, 'Missing make / model / generation', NULL),
      IF(product_class = 'Internal part' AND in_catalog AND last_decision IS NULL
         AND created_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 90 DAY), 'New internal part: verify classification', NULL),
      IF(in_bigcommerce AND NOT in_odoo AND NOT STARTS_WITH(sku, 'BC#'), 'BigCommerce SKU not in Odoo', NULL),
      IF(in_bigcommerce AND ARRAY_LENGTH(bc_categories) = 0, 'BigCommerce: no category', NULL),
      IF(in_bigcommerce AND bc_brand IS NULL, 'BigCommerce: no brand', NULL),
      IF(in_bigcommerce AND IFNULL(bc_weight, 0) <= 0, 'BigCommerce: no weight', NULL),
      IF(in_bigcommerce AND (IFNULL(bc_width, 0) <= 0 OR IFNULL(bc_height, 0) <= 0 OR IFNULL(bc_depth, 0) <= 0), 'BigCommerce: missing dimensions', NULL),
      IF(in_bigcommerce AND IFNULL(bc_description_length, 0) < 50, 'BigCommerce: no description', NULL),
      IF(in_bigcommerce AND IFNULL(bc_image_count, 0) = 0, 'BigCommerce: no image', NULL),
      IF(in_bigcommerce AND IFNULL(bc_price, 0) <= 0, 'BigCommerce: no price', NULL),
      IF(in_bigcommerce AND bc_variants_without_sku > 0, 'BigCommerce: variant without SKU', NULL)
    ]) AS reason WHERE reason IS NOT NULL) AS reasons,
    ARRAY(SELECT w FROM UNNEST([
      IF(in_bigcommerce AND bc_page_title IS NULL, 'BigCommerce: no SEO title', NULL)
    ]) AS w WHERE w IS NOT NULL) AS warnings
  FROM x
)
SELECT
  r.sku,
  r.product_class,
  r.reasons,
  ARRAY_LENGTH(r.reasons) AS reason_count,
  r.warnings,
  r.created_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 30 DAY) AS is_new,
  r.odoo_product_name AS product_name,
  r.odoo_category,
  r.in_odoo, r.in_bigcommerce, r.bc_product_id, r.bc_is_visible, r.bc_url, r.bc_brand, r.bc_categories,
  r.bc_price, r.bc_weight, r.bc_width, r.bc_height, r.bc_depth, r.bc_description_length, r.bc_image_count,
  r.bc_page_title,
  r.product_ids,
  r.created_at,
  r.net_sales_365d,
  r.last_invoiced,
  -- current values
  r.in_catalog, r.catalog_item_type, r.catalog_product_sku,
  r.main_category, r.product_category, r.product_sub_category, r.brand, r.fitment_count, r.fitments,
  -- suggestions
  s.suggested_main_category, s.suggested_product_category, s.suggested_product_sub_category, s.category_basis,
  s.suggested_make, s.suggested_model, s.suggested_generation, s.fitment_basis, s.suggested_brand,
  -- review status
  IFNULL(r.last_decision, 'open') AS review_status, r.decided_by, r.decided_at, r.decision_note
FROM r
LEFT JOIN (
  SELECT * FROM staging.int_product_suggestions
  QUALIFY ROW_NUMBER() OVER (PARTITION BY sku ORDER BY product_id) = 1
) s USING (sku)
WHERE r.is_active
  AND r.product_class != 'Odoo only'
  AND ARRAY_LENGTH(r.reasons) > 0
  AND IFNULL(r.last_decision, 'open') NOT IN ('verified', 'ignored')
  AND (r.created_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 365 DAY) OR r.net_sales_365d IS NOT NULL);
