-- Logic behind marts.fct_order_lines (materialized by marts/build_marts.sql).
-- Orders as booked (date = order date): confirmed orders, cancellations and open quotes, one row per
-- order line, discount lines folded into the product lines they discount (same rules as
-- marts.fct_revenue_lines). Use for bookings and cancels; use fct_revenue_lines for revenue.
--   order_status  Confirmed / Cancelled / Quote
--   cancel_type   Web order cancelled / Confirmed order cancelled / Quote cancelled (see stg_odoo__sale_orders)
-- Web dealer orders: gross at Odoo retail price, the difference a wholesale discount (as in the revenue fact).
-- Measures follow the revenue fact: gross_sales + discounts + offsets = net_sales (non-revenue orders
-- at what was charged, list value in non_revenue_list_value), plus charges.
CREATE OR REPLACE VIEW staging.int_order_lines
OPTIONS (description = 'Order lines as booked (confirmed, cancelled, quotes) with discounts folded into product lines; for bookings and cancels') AS
WITH ol AS (SELECT * FROM staging.stg_odoo__sale_order_lines),
disc AS (
  SELECT order_line_id AS disc_line_id, order_id, subtotal AS disc_amount, IFNULL(discount_class, 'Discount') AS disc_class, discount_type
  FROM ol WHERE line_type = 'Discount'
),
prod AS (SELECT order_line_id, order_id, discount_line_id, list_amount, subtotal FROM ol WHERE is_product_line),
direct AS (
  SELECT d.disc_line_id, p.order_line_id, p.subtotal AS amount, 'direct' AS method
  FROM disc d JOIN prod p ON p.order_id = d.order_id AND p.discount_line_id = d.disc_line_id
),
spread AS (
  SELECT d.disc_line_id, p.order_line_id, p.subtotal, 'spread'
  FROM disc d JOIN prod p ON p.order_id = d.order_id
  LEFT JOIN (SELECT DISTINCT disc_line_id FROM direct) x ON x.disc_line_id = d.disc_line_id
  WHERE x.disc_line_id IS NULL
),
w AS (
  SELECT t.*,
    COALESCE(SAFE_DIVIDE(ABS(t.amount), SUM(ABS(t.amount)) OVER (PARTITION BY t.disc_line_id)),
             1 / COUNT(*) OVER (PARTITION BY t.disc_line_id)) AS weight
  FROM (SELECT * FROM direct UNION ALL SELECT * FROM spread) t
),
alloc AS (
  SELECT w.order_line_id,
    SUM(IF(d.disc_class = 'Discount', d.disc_amount * w.weight, 0)) AS discount_alloc,
    SUM(IF(d.disc_class = 'Offset', d.disc_amount * w.weight, 0)) AS offset_alloc,
    SUM(IF(d.disc_class = 'Discount' AND d.discount_type = 'Wholesale Dealer Discount', d.disc_amount * w.weight, 0)) AS wholesale_alloc,
    STRING_AGG(DISTINCT d.discount_type, ', ') AS discount_types,
    IF(LOGICAL_OR(w.method = 'spread'), 'spread', 'direct') AS discount_allocation
  FROM w JOIN disc d USING (disc_line_id)
  GROUP BY 1
),
allocated AS (SELECT DISTINCT disc_line_id FROM w),
web_dealer_orders AS (  -- BigCommerce orders on a dealer price list: arrive already at dealer price
  SELECT id AS order_id FROM raw_odoo.sale_order
  WHERE NULLIF(TRIM(big_commerce_order_id), '') IS NOT NULL
    AND (STARTS_WITH(pricelist_id__display, 'Dealer') OR STARTS_WITH(pricelist_id__display, 'Promotion'))
),
retail_price AS (SELECT pp.id AS product_id, pt.list_price FROM raw_odoo.product_product pp JOIN raw_odoo.product_template pt ON pt.id = pp.product_tmpl_id),
base AS (
  SELECT
    l.*,
    IF(l.line_type = 'Discount', 0, l.subtotal) + IF(wdo.order_id IS NOT NULL AND l.is_product_line  AND rp.list_price > 0 AND l.subtotal >= 0, GREATEST(ROUND(rp.list_price * l.quantity, 2) - l.subtotal, 0), 0) AS line_amount,
    -IF(wdo.order_id IS NOT NULL AND l.is_product_line  AND rp.list_price > 0 AND l.subtotal >= 0, GREATEST(ROUND(rp.list_price * l.quantity, 2) - l.subtotal, 0), 0) AS implied_dealer_discount,
    IFNULL(a.discount_alloc, 0) + IF(l.line_type = 'Discount' AND d.disc_class = 'Discount', l.subtotal, 0) - IF(wdo.order_id IS NOT NULL AND l.is_product_line  AND rp.list_price > 0 AND l.subtotal >= 0, GREATEST(ROUND(rp.list_price * l.quantity, 2) - l.subtotal, 0), 0) AS discount_amount,
    IFNULL(a.offset_alloc, 0) + IF(l.line_type = 'Discount' AND d.disc_class = 'Offset', l.subtotal, 0) AS offset_amount,
    IFNULL(a.wholesale_alloc, 0) + IF(l.line_type = 'Discount' AND d.disc_class = 'Discount' AND d.discount_type = 'Wholesale Dealer Discount', l.subtotal, 0) - IF(wdo.order_id IS NOT NULL AND l.is_product_line  AND rp.list_price > 0 AND l.subtotal >= 0, GREATEST(ROUND(rp.list_price * l.quantity, 2) - l.subtotal, 0), 0) AS wholesale_amount,
    COALESCE(a.discount_types, d.discount_type) AS discount_types,
    COALESCE(a.discount_allocation, IF(l.line_type = 'Discount', 'unallocated', NULL)) AS discount_allocation,
    l.is_product_line OR l.line_type IN ('Discount', 'Gift card') AS is_sales_line,
    NOT IFNULL(op.is_revenue_order, TRUE) AS is_non_revenue,
    op.order_purpose
  FROM ol l
  LEFT JOIN alloc a USING (order_line_id)
  LEFT JOIN disc d ON d.disc_line_id = l.order_line_id
  LEFT JOIN allocated x ON x.disc_line_id = l.order_line_id
  LEFT JOIN web_dealer_orders wdo ON wdo.order_id = l.order_id
  LEFT JOIN retail_price rp ON rp.product_id = l.product_id
  LEFT JOIN staging.int_odoo__order_purpose op ON op.order_id = l.order_id
  WHERE x.disc_line_id IS NULL
)
SELECT
  b.order_line_id,
  b.order_id,
  o.order_name,
  o.order_date,
  DATE_TRUNC(o.order_date, MONTH) AS order_month,
  o.order_status,
  o.cancel_type,
  o.cancel_reason,
  o.channel,
  o.order_source,
  o.price_segment,
  o.channel_segment,
  o.dealer_tier,
  o.pricelist,
  b.order_purpose,
  IF(b.is_non_revenue, 'Non-revenue', 'Revenue') AS purpose_group,
  o.salesperson,
  o.sales_team,
  o.received_via,
  o.customer_id,
  o.customer_name,
  o.customer_type,
  o.ship_market,
  o.ship_country,
  o.ship_state,
  o.ship_city,
  o.ship_zip,
  b.product_id,
  b.sku,
  b.line_type,
  b.is_sales_line,
  CASE b.line_type WHEN 'Discount' THEN 'Discount (unallocated)' WHEN 'Gift card' THEN 'Gift cards' ELSE p.main_category END AS main_category,
  CASE b.line_type WHEN 'Discount' THEN 'Discount (unallocated)' WHEN 'Gift card' THEN 'Gift cards' ELSE p.product_category END AS product_category,
  CASE b.line_type WHEN 'Discount' THEN 'Discount (unallocated)' WHEN 'Gift card' THEN 'Gift cards' ELSE p.product_sub_category END AS product_sub_category,
  p.brand,
  IF(b.line_type IN ('Discount', 'Gift card'), 'Not applicable', p.make) AS make,
  IF(b.line_type IN ('Discount', 'Gift card'), 'Not applicable', p.model) AS model,
  IF(b.line_type IN ('Discount', 'Gift card'), 'Not applicable', p.generation) AS generation,
  p.fitment_source,
  b.description,
  b.discount_types,
  b.discount_allocation,
  IF(b.is_product_line, b.quantity, 0) AS units,
  b.line_amount AS list_amount,
  ROUND(IF(b.is_sales_line, IF(b.is_non_revenue, b.line_amount + b.discount_amount + b.offset_amount, b.line_amount), 0), 2) AS gross_sales,
  ROUND(IF(b.is_sales_line AND NOT b.is_non_revenue, b.discount_amount, 0), 2) AS discounts,
  ROUND(IF(b.is_sales_line AND NOT b.is_non_revenue, b.wholesale_amount, 0), 2) AS wholesale_discounts,
  ROUND(IF(b.is_sales_line AND NOT b.is_non_revenue, b.implied_dealer_discount, 0), 2) AS implied_dealer_discount,
  ROUND(IF(b.is_sales_line AND NOT b.is_non_revenue, b.discount_amount - b.wholesale_amount, 0), 2) AS promo_discounts,
  ROUND(IF(b.is_sales_line AND NOT b.is_non_revenue, b.offset_amount, 0), 2) AS offsets,
  ROUND(IF(b.is_sales_line, b.line_amount + b.discount_amount + b.offset_amount, 0), 2) AS net_sales,
  ROUND(IF(b.is_sales_line AND b.is_non_revenue, b.line_amount, 0), 2) AS non_revenue_list_value,
  IF(b.line_type = 'Shipping', b.line_amount, 0) AS shipping_amount,
  IF(b.line_type IN ('Labor and services', 'Processing fee', 'Misc charge', 'Warranty', 'Internal supplies', 'Memo', 'Sales tax', 'No product'), b.line_amount, 0) AS other_charges,
  IF(b.line_type = 'Store credit', b.line_amount, 0) AS store_credit_applied,
  b.subtotal AS order_line_amount,
  b.qty_invoiced,
  b.qty_delivered
FROM base b
JOIN staging.stg_odoo__sale_orders o ON o.order_id = b.order_id
LEFT JOIN staging.stg_odoo__products p ON p.product_id = b.product_id;
