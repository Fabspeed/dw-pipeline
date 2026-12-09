-- Products that are almost always given away: on >= 3 confirmed order lines and free (price 0,
-- 100% discount, or a $0 order) on >= 80% of them. Dealer POS / merch kits are built from these.
CREATE OR REPLACE VIEW staging.int_odoo__promo_skus
OPTIONS (description = 'Products given away on >= 80% of their (>= 3) order lines: POS / merch items') AS
SELECT
  l.product_id,
  ANY_VALUE(l.sku) AS sku,
  COUNT(*) AS order_lines,
  COUNTIF(l.price_unit = 0 OR l.discount_percent >= 99.99 OR o.amount_untaxed <= 0.01) AS free_lines,
  ROUND(COUNTIF(l.price_unit = 0 OR l.discount_percent >= 99.99 OR o.amount_untaxed <= 0.01) / COUNT(*), 2) AS free_rate
FROM staging.stg_odoo__sale_order_lines l
JOIN staging.stg_odoo__sale_orders o USING (order_id)
WHERE o.order_status = 'Confirmed' AND l.line_type = 'Product' AND l.price_unit >= 0
GROUP BY 1
HAVING COUNT(*) >= 3 AND COUNTIF(l.price_unit = 0 OR l.discount_percent >= 99.99 OR o.amount_untaxed <= 0.01) / COUNT(*) >= 0.8;
