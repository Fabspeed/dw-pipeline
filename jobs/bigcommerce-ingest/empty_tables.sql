CREATE SCHEMA IF NOT EXISTS raw_bigcommerce OPTIONS (location = 'US', description = 'BigCommerce catalog copy (read-only API job)');
CREATE TABLE IF NOT EXISTS raw_bigcommerce.products (
  product_id INT64 NOT NULL,
  name STRING,
  sku STRING,
  type STRING,
  is_visible BOOL,
  availability STRING,
  condition STRING,
  brand_id INT64,
  category_ids ARRAY<INT64>,
  price FLOAT64,
  sale_price FLOAT64,
  retail_price FLOAT64,
  cost_price FLOAT64,
  weight FLOAT64,
  width FLOAT64,
  height FLOAT64,
  depth FLOAT64,
  description STRING,
  description_text_length INT64,
  page_title STRING,
  meta_description STRING,
  search_keywords STRING,
  url STRING,
  upc STRING,
  mpn STRING,
  gtin STRING,
  inventory_tracking STRING,
  inventory_level INT64,
  total_sold INT64,
  variant_count INT64,
  image_count INT64,
  date_created TIMESTAMP,
  date_modified TIMESTAMP,
  loaded_at TIMESTAMP
);
CREATE TABLE IF NOT EXISTS raw_bigcommerce.product_variants (
  variant_id INT64 NOT NULL,
  product_id INT64,
  sku STRING,
  options STRING,
  price FLOAT64,
  calculated_price FLOAT64,
  sale_price FLOAT64,
  cost_price FLOAT64,
  weight FLOAT64,
  calculated_weight FLOAT64,
  width FLOAT64,
  height FLOAT64,
  depth FLOAT64,
  upc STRING,
  mpn STRING,
  gtin STRING,
  purchasing_disabled BOOL,
  inventory_level INT64,
  image_url STRING,
  loaded_at TIMESTAMP
);
CREATE TABLE IF NOT EXISTS raw_bigcommerce.product_images (
  image_id INT64 NOT NULL,
  product_id INT64,
  url STRING,
  is_thumbnail BOOL,
  sort_order INT64,
  description STRING,
  loaded_at TIMESTAMP
);
CREATE TABLE IF NOT EXISTS raw_bigcommerce.product_custom_fields (
  custom_field_id INT64 NOT NULL,
  product_id INT64,
  name STRING,
  value STRING,
  loaded_at TIMESTAMP
);
CREATE TABLE IF NOT EXISTS raw_bigcommerce.categories (
  category_id INT64 NOT NULL,
  parent_id INT64,
  name STRING,
  is_visible BOOL,
  url STRING,
  sort_order INT64,
  loaded_at TIMESTAMP
);
CREATE TABLE IF NOT EXISTS raw_bigcommerce.brands (
  brand_id INT64 NOT NULL,
  name STRING,
  url STRING,
  loaded_at TIMESTAMP
);
