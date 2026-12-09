-- Logic behind marts.dim_product (materialized by marts/build_marts.sql).
-- One row per Odoo product variant: SKU, line type, category hierarchy, brand and rolled-up fitment.
-- For every vehicle a product fits, see staging.stg_odoo__product_fitment.
CREATE OR REPLACE VIEW staging.int_dim_product
OPTIONS (description = 'Products: SKU, line type, category hierarchy, brand, rolled-up make/model/generation and their sources') AS
SELECT
  product_id, product_tmpl_id, sku, odoo_product_name, line_type, is_product_line,
  main_category, product_category, product_sub_category, category_source,
  brand, make, model, generation, fitment_count, fitments, min_year, max_year, fitment_source,
  is_in_catalog, catalog_item_type, catalog_product_sku, track_only, fs_mto, eo_req,
  odoo_category, odoo_product_type, list_price, is_active, created_at
FROM staging.stg_odoo__products;
