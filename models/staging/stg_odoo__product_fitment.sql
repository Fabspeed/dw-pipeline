-- Bridge: Odoo product x every vehicle it fits, for slicing sales by make / model / generation when a
-- product fits several vehicles. Multiply line revenue by allocation_weight so each line is counted
-- once in total (split evenly across the vehicles it fits); or use without the weight to answer
-- "sales of products that fit X" (then totals across vehicles double count).
-- Products without product-level fitment get one row with their rolled-up make/model/generation
-- (SKU family, 'Uncategorized' or 'Not applicable') and weight 1.
CREATE OR REPLACE VIEW staging.stg_odoo__product_fitment
OPTIONS (description = 'Odoo product x fitment bridge with allocation weights (sums to 1 per product)') AS
SELECT
  p.product_id,
  p.sku,
  f.fitment_key,
  f.make,
  f.model,
  f.generation,
  f.years_label,
  f.year_start,
  f.year_end,
  f.sub_models,
  p.fitment_source,
  1 / COUNT(*) OVER (PARTITION BY p.product_id) AS allocation_weight
FROM staging.stg_odoo__products p
JOIN staging.stg_catalog__fitment f ON f.product_sku = p.fitment_product_sku
WHERE p.is_product_line
UNION ALL
SELECT
  p.product_id, p.sku, NULL, p.make, p.model, p.generation, NULL, NULL, NULL, NULL, p.fitment_source, 1
FROM staging.stg_odoo__products p
WHERE NOT p.is_product_line OR p.fitment_product_sku IS NULL;
