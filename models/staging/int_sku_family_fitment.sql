-- Fitment learned per SKU family (e.g. CHEVY.C8Z06 -> Chevrolet / Corvette / C8) from SKUs whose
-- product has fitment. Used only for Odoo SKUs that cannot be linked to a product in the sheet.
-- A level is assigned only when the sheet agrees: make >= 90%, model >= 80%, generation >= 80%
-- (shares weighted so each SKU counts once, however many vehicles it fits).
CREATE OR REPLACE VIEW staging.int_sku_family_fitment
OPTIONS (description = 'Make/model/generation per SKU family, learned from the product fitment sheet') AS
WITH rows_ AS (
  SELECT p.sku_family_key, f.make, f.model, f.generation, f.allocation_weight AS w
  FROM staging.stg_catalog__sku_fitment f
  JOIN staging.stg_catalog__products p USING (sku)
  WHERE p.sku_family_key IS NOT NULL AND NOT f.is_universal
),
tot AS (SELECT sku_family_key, SUM(w) AS n FROM rows_ GROUP BY 1),
mk AS (SELECT sku_family_key, make, SUM(w) AS n FROM rows_ GROUP BY 1, 2
       QUALIFY ROW_NUMBER() OVER (PARTITION BY sku_family_key ORDER BY SUM(w) DESC, make) = 1),
mm AS (SELECT sku_family_key, model, SUM(w) AS n FROM rows_ GROUP BY 1, 2
       QUALIFY ROW_NUMBER() OVER (PARTITION BY sku_family_key ORDER BY SUM(w) DESC, model) = 1),
mg AS (SELECT sku_family_key, generation, SUM(w) AS n FROM rows_ GROUP BY 1, 2
       QUALIFY ROW_NUMBER() OVER (PARTITION BY sku_family_key ORDER BY SUM(w) DESC, generation) = 1)
SELECT
  t.sku_family_key,
  ROUND(t.n, 1) AS skus_with_fitment,
  IF(mk.n / t.n >= 0.9, mk.make, NULL) AS make,
  IF(mk.n / t.n >= 0.9 AND mm.n / t.n >= 0.8, mm.model, NULL) AS model,
  IF(mk.n / t.n >= 0.9 AND mm.n / t.n >= 0.8 AND mg.n / t.n >= 0.8, mg.generation, NULL) AS generation,
  ROUND(mg.n / t.n, 2) AS generation_share
FROM tot t JOIN mk USING (sku_family_key) JOIN mm USING (sku_family_key) JOIN mg USING (sku_family_key);
