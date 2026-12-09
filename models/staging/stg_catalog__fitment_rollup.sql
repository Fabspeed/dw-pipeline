-- One row per product: its one-to-many fitment rolled up to single values for simple slicing.
-- One make/model/generation -> that value; several -> 'Multiple makes' / 'Multiple models' / 'Multiple generations'.
CREATE OR REPLACE VIEW staging.stg_catalog__fitment_rollup
OPTIONS (description = 'Product-level fitment rolled up to single make/model/generation values') AS
WITH r AS (
  SELECT
    product_sku,
    MAX(bc_product_ids) AS bc_product_ids,
    MAX(brand) AS brand,
    COUNT(*) AS fitment_count,
    COUNT(DISTINCT make) AS n_makes,
    COUNT(DISTINCT CONCAT(make, '|', model)) AS n_models,
    COUNT(DISTINCT CONCAT(make, '|', model, '|', generation)) AS n_generations,
    MAX(make) AS any_make, MAX(model) AS any_model, MAX(generation) AS any_generation,
    STRING_AGG(DISTINCT make, ', ' ORDER BY make) AS makes,
    STRING_AGG(DISTINCT CONCAT(make, ' ', model, ' ', generation), ', ' ORDER BY CONCAT(make, ' ', model, ' ', generation)) AS fitments,
    MIN(year_start) AS min_year,
    IF(LOGICAL_OR(is_current_generation), NULL, MAX(year_end)) AS max_year,
    LOGICAL_AND(is_universal) AS is_universal
  FROM staging.stg_catalog__fitment
  GROUP BY 1
)
SELECT
  product_sku,
  bc_product_ids,
  brand,
  fitment_count,
  IF(n_makes = 1, any_make, 'Multiple makes') AS make,
  CASE WHEN n_makes > 1 THEN 'Multiple makes' WHEN n_models = 1 THEN any_model ELSE 'Multiple models' END AS model,
  CASE WHEN n_makes > 1 THEN 'Multiple makes' WHEN n_models > 1 THEN 'Multiple models'
       WHEN n_generations = 1 THEN any_generation ELSE 'Multiple generations' END AS generation,
  makes,
  fitments,
  min_year,
  max_year,
  is_universal
FROM r;
