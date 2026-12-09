-- Logic behind marts.dim_customer (materialized by marts/build_marts.sql).
-- One row per customer (Odoo commercial partner): type, flags, address, first / last confirmed order.
CREATE OR REPLACE VIEW staging.int_dim_customer
OPTIONS (description = 'Customers (commercial partners): type, flags, billing address, first and last confirmed order') AS
WITH o AS (
  SELECT customer_id, MIN(order_date) AS first_order_date, MAX(order_date) AS last_order_date, COUNT(*) AS confirmed_orders,
    ARRAY_AGG(price_segment ORDER BY ordered_at DESC LIMIT 1)[OFFSET(0)] AS latest_price_segment
  FROM staging.stg_odoo__sale_orders WHERE order_status = 'Confirmed' GROUP BY 1
)
SELECT
  p.partner_id AS customer_id,
  p.partner_name AS customer_name,
  p.customer_is_company,
  p.customer_type,
  p.is_brand_ambassador, p.is_employee, p.is_npd, p.is_sema, p.is_vendor, p.is_precision,
  p.market, p.country, p.state, p.city, p.zip,
  o.first_order_date, o.last_order_date, IFNULL(o.confirmed_orders, 0) AS confirmed_orders, o.latest_price_segment,
  p.active, p.created_at
FROM staging.stg_odoo__partners p
LEFT JOIN o ON o.customer_id = p.partner_id
WHERE p.partner_id = p.commercial_partner_id;
