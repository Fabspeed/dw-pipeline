-- One row per Odoo product variant, classified by SKU.
--
-- SKU         Odoo internal reference (variant, then template); when blank, the product name (where
--             Fabspeed keeps the SKU today). Upper-cased and trimmed: the join key to the sheet.
-- line_type   Product / Manufactured part are product lines; everything else is a non-product charge
--             (shipping, fees, labor, discount, store credit ...) recognised from the Odoo category
--             or well-known SKUs.
-- Category    sheet row for the SKU -> sheet row for its parent SKU (suffix stripped) -> 'Uncategorized'.
--             Non-product charges get 'Non-product charges' > line type > Odoo category. (category_source)
-- Fitment     product-level and one-to-many. The product is found by SKU only: the SKU's product in the
--             sheet -> the parent SKU's product. (The BigCommerce-Odoo connector is off, so Odoo's
--             BigCommerce ids are not used for matching.) make / model / generation
--             here are rolled up ('Multiple models' etc.); every vehicle is in
--             staging.stg_odoo__product_fitment. Without a product, the SKU family gives a single
--             make/model/generation. 'Uncategorized' when unknown, 'Not applicable' for charges.
--                                                                             (fitment_source)
CREATE OR REPLACE VIEW staging.stg_odoo__products
OPTIONS (description = 'Odoo product variants classified by SKU: line type, category, product fitment (rolled up)') AS
WITH p AS (
  SELECT
    pp.id AS product_id,
    pt.id AS product_tmpl_id,
    UPPER(TRIM(COALESCE(NULLIF(TRIM(pp.default_code), ''), NULLIF(TRIM(pt.default_code), ''), pt.name))) AS sku,
    pt.name AS odoo_product_name,
    NULLIF(TRIM(pt.bigcommerce_product_name), '') AS bigcommerce_product_name,
    pt.categ_id__display AS odoo_category,
    pt.detailed_type AS odoo_product_type,
    NULLIF(TRIM(pt.bigcommerce_product_id), '') AS bigcommerce_product_id,
    pp.bigcommerce_product_variant_id,
    pt.list_price,
    pp.active AND pt.active AS is_active,
    pp.create_date AS created_at
  FROM raw_odoo.product_product pp
  JOIN raw_odoo.product_template pt ON pt.id = pp.product_tmpl_id
),
k AS (
  SELECT
    p.*,
    REGEXP_REPLACE(sku, r'\.[A-Z0-9]+$', '') AS parent1,
    REGEXP_REPLACE(REGEXP_REPLACE(sku, r'\.[A-Z0-9]+$', ''), r'\.[A-Z0-9]+$', '') AS parent2,
    REGEXP_EXTRACT(sku, r'^(?:FS|EV)\.([A-Z0-9]+\.[A-Z0-9]+)') AS sku_family_key
  FROM p
),
j AS (
  SELECT
    k.*,
    c.sku IS NOT NULL AS is_in_catalog,
    c.item_type AS catalog_item_type,
    c.product_sku AS catalog_product_sku,
    c.is_flagged_inactive AS catalog_flagged_inactive,
    c.track_only, c.fs_mto, c.eo_req,
    -- Category: SKU row, else parent-SKU row.
    COALESCE(c.main_category, c1.main_category, c2.main_category) AS cat_main,
    COALESCE(c.product_category, c1.product_category, c2.product_category) AS cat_category,
    COALESCE(c.product_sub_category, c1.product_sub_category, c2.product_sub_category) AS cat_sub,
    CASE WHEN c.sku IS NOT NULL THEN 'sheet' WHEN c1.sku IS NOT NULL OR c2.sku IS NOT NULL THEN 'parent_sku' END AS category_source,
    -- Fitment product: the SKU's product, else the parent SKU's product.
    CASE
      WHEN c.fitment_product_sku IS NOT NULL THEN STRUCT(c.fitment_product_sku AS product_sku, 'sheet' AS src)
      WHEN c1.fitment_product_sku IS NOT NULL THEN STRUCT(c1.fitment_product_sku, 'parent_sku')
      WHEN c2.fitment_product_sku IS NOT NULL THEN STRUCT(c2.fitment_product_sku, 'parent_sku')
    END AS fit
  FROM k
  LEFT JOIN staging.stg_catalog__products c ON c.sku = k.sku
  LEFT JOIN staging.stg_catalog__products c1 ON c1.sku = k.parent1 AND k.parent1 != k.sku
  LEFT JOIN staging.stg_catalog__products c2 ON c2.sku = k.parent2 AND k.parent2 != k.parent1
),
t AS (
  SELECT
    j.*,
    CASE
      WHEN sku = 'STORE CREDIT' THEN 'Store credit'
      WHEN STARTS_WITH(sku, 'FS.GIFT') OR sku LIKE '%GIFT CARD%' OR sku LIKE '%GIFT CERTIFICATE%' THEN 'Gift card'
      WHEN cat_category = 'Discounts' OR odoo_category = 'Discount - General' THEN 'Discount'
      WHEN cat_category = 'Shipping Charges' OR odoo_category IN ('Shipping Charges', 'All / Deliveries')
        OR REGEXP_CONTAINS(sku, r'^(UPS[ .]|USPS|FEDEX|DHL|HANDLING|SHIP \||FREE SHIPPING|FREE DELIVERY|INBOUND SHIPPING|RETURN SHIPPING|\[DELIVERY)') THEN 'Shipping'
      WHEN odoo_category = 'Finances' OR REGEXP_CONTAINS(sku, r'(PROCESSING FEE|CREDIT CARD FEE|BANK FEE|PAYPAL & WIRE|EBAY FEES|BNK\+PRC\.FEE)') THEN 'Processing fee'
      WHEN odoo_category = 'Sales Tax' THEN 'Sales tax'
      WHEN odoo_category = 'Services' OR STARTS_WITH(sku, 'LABOR - ') THEN 'Labor and services'
      WHEN odoo_category = 'Warranty' OR sku = 'WARRANTY AND REPLACEMENT' THEN 'Warranty'
      WHEN odoo_category = 'Misc. Charges' OR sku IN ('MISC', 'RUSH FEE', 'EXPEDITED FEE', 'ADDITIONAL CHARGES') THEN 'Misc charge'
      WHEN odoo_category = 'Information Only / Reminders' OR STARTS_WITH(sku, 'REMINDER') OR sku = 'NOTE' THEN 'Memo'
      WHEN odoo_category IN ('R&D Materials', 'Shop Consumables', 'Shipping Supplies', 'Office Consumables', 'All / Expenses') THEN 'Internal supplies'
      WHEN cat_category = 'Semi-Finished Assembly and Labor' OR (cat_category IS NULL AND REGEXP_CONTAINS(sku, r'^[0-9]{3}-')) THEN 'Manufactured part'
      ELSE 'Product'
    END AS line_type
  FROM j
)
SELECT
  t.product_id,
  t.product_tmpl_id,
  t.sku,
  t.odoo_product_name,
  t.bigcommerce_product_name,
  t.line_type,
  t.line_type IN ('Product', 'Manufactured part') AS is_product_line,
  -- Category hierarchy
  IF(t.line_type IN ('Product', 'Manufactured part'), COALESCE(t.cat_main, 'Uncategorized'), 'Non-product charges') AS main_category,
  IF(t.line_type IN ('Product', 'Manufactured part'), COALESCE(t.cat_category, 'Uncategorized'), t.line_type) AS product_category,
  IF(t.line_type IN ('Product', 'Manufactured part'), COALESCE(t.cat_sub, 'Uncategorized'), COALESCE(t.odoo_category, 'Uncategorized')) AS product_sub_category,
  IF(t.line_type IN ('Product', 'Manufactured part'), COALESCE(t.category_source, 'none'), 'odoo_category') AS category_source,
  -- Fitment (rolled up)
  t.fit.product_sku AS fitment_product_sku,
  IF(t.line_type IN ('Product', 'Manufactured part'), COALESCE(r.brand, 'Uncategorized'), 'Not applicable') AS brand,
  CASE WHEN t.line_type NOT IN ('Product', 'Manufactured part') THEN 'Not applicable' ELSE COALESCE(r.make, ff.make, 'Uncategorized') END AS make,
  CASE WHEN t.line_type NOT IN ('Product', 'Manufactured part') THEN 'Not applicable' ELSE COALESCE(r.model, ff.model, 'Uncategorized') END AS model,
  CASE WHEN t.line_type NOT IN ('Product', 'Manufactured part') THEN 'Not applicable' ELSE COALESCE(r.generation, ff.generation, 'Uncategorized') END AS generation,
  IFNULL(r.fitment_count, 0) AS fitment_count,
  r.fitments,
  r.min_year,
  r.max_year,
  CASE
    WHEN t.line_type NOT IN ('Product', 'Manufactured part') THEN 'not_applicable'
    WHEN r.product_sku IS NOT NULL THEN t.fit.src
    WHEN ff.generation IS NOT NULL THEN 'sku_family'
    WHEN ff.make IS NOT NULL THEN 'sku_family_partial'
    ELSE 'none'
  END AS fitment_source,
  t.sku_family_key,
  t.is_in_catalog,
  t.catalog_item_type,
  t.catalog_product_sku,
  t.catalog_flagged_inactive,
  t.track_only,
  t.fs_mto,
  t.eo_req,
  t.odoo_category,
  t.odoo_product_type,
  t.bigcommerce_product_id,
  t.bigcommerce_product_variant_id,
  t.list_price,
  t.is_active,
  t.created_at
FROM t
LEFT JOIN staging.stg_catalog__fitment_rollup r ON r.product_sku = t.fit.product_sku
LEFT JOIN staging.int_sku_family_fitment ff ON ff.sku_family_key = t.sku_family_key AND t.fit.product_sku IS NULL;
