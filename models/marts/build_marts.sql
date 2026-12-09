-- Rebuild the mart tables from their staging views. Run after each Odoo load (scheduled query,
-- hourly) or by hand. Each table is replaced in one statement, so readers never see a half-built table.
CREATE SCHEMA IF NOT EXISTS marts OPTIONS (location = 'US', description = 'Reporting tables: facts and dimensions');

CREATE OR REPLACE TABLE marts.fct_revenue_lines
PARTITION BY DATE_TRUNC(invoice_date, MONTH)
CLUSTER BY channel_segment, main_category, make
OPTIONS (description = 'Invoiced revenue by invoice line (see staging.int_revenue_lines for definitions). Rebuilt by marts/build_marts.sql.')
AS SELECT *, CURRENT_TIMESTAMP() AS built_at FROM staging.int_revenue_lines;

CREATE OR REPLACE TABLE marts.fct_order_lines
PARTITION BY DATE_TRUNC(order_date, MONTH)
CLUSTER BY order_status, channel_segment, main_category
OPTIONS (description = 'Order lines as booked: confirmed, cancelled, quotes (see staging.int_order_lines). Rebuilt by marts/build_marts.sql.')
AS SELECT *, CURRENT_TIMESTAMP() AS built_at FROM staging.int_order_lines;

CREATE OR REPLACE TABLE marts.dim_product
CLUSTER BY sku
OPTIONS (description = 'Products: SKU, line type, category hierarchy, brand, rolled-up fitment (see staging.int_dim_product). Rebuilt by marts/build_marts.sql.')
AS SELECT * FROM staging.int_dim_product;

CREATE OR REPLACE TABLE marts.dim_product_fitment
CLUSTER BY product_id
OPTIONS (description = 'Product x vehicle bridge with allocation weights (sum to 1 per product). Rebuilt by marts/build_marts.sql.')
AS SELECT * FROM staging.int_dim_product_fitment;

CREATE OR REPLACE TABLE marts.dim_customer
CLUSTER BY customer_id
OPTIONS (description = 'Customers (commercial partners): type, flags, address, first and last confirmed order. Rebuilt by marts/build_marts.sql.')
AS SELECT * FROM staging.int_dim_customer;
