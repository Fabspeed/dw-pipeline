-- Logic behind marts.dim_product_fitment (materialized by marts/build_marts.sql).
-- Product x vehicle bridge for slicing by make / model / generation when a product fits several
-- vehicles: join to a fact on product_id and multiply measures by allocation_weight.
CREATE OR REPLACE VIEW staging.int_dim_product_fitment
OPTIONS (description = 'Product x vehicle bridge with allocation weights (sum to 1 per product)') AS
SELECT * FROM staging.stg_odoo__product_fitment;
