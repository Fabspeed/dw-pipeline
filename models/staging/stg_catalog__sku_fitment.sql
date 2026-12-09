-- Bridge: every SKU x every vehicle its product fits (fitment pushed down from product to SKU).
-- allocation_weight = 1 / fitment rows for the SKU, so revenue x weight sums back to the SKU's revenue.
CREATE OR REPLACE VIEW staging.stg_catalog__sku_fitment
OPTIONS (description = 'SKU x fitment bridge (product fitment pushed down to each SKU), with allocation weights') AS
SELECT
  p.sku,
  p.product_sku,
  f.fitment_key,
  f.make,
  f.model,
  f.generation,
  f.years_label,
  f.year_start,
  f.year_end,
  f.is_current_generation,
  f.sub_models,
  f.is_universal,
  1 / COUNT(*) OVER (PARTITION BY p.sku) AS allocation_weight
FROM staging.stg_catalog__products p
JOIN staging.stg_catalog__fitment f ON f.product_sku = p.fitment_product_sku;
