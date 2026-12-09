-- Logic behind marts.fct_revenue_lines (materialized by marts/build_marts.sql).
-- Invoiced revenue, one row per posted invoice / credit-note line (discount lines folded into the
-- product lines they discount). Revenue basis: invoices (date = invoice date); credit notes = returns.
--
-- Discounts: Odoo books discounts as separate DISCOUNT PRODUCT lines. Each is allocated to the product
-- lines that point at it (sale order line discount_line_id), in proportion to their amount; if none
-- point at it, it is spread over all product lines of the invoice (discount_allocation = 'spread');
-- with no product lines it stays as its own row (line_type 'Discount').
-- Discount types split into discounts and offsets (marketing, R&D, customer service, warranty shipping,
-- customer satisfaction), so offsets do not inflate discount metrics. discounts is the total of all
-- discount types and splits into wholesale_discounts (dealer pricing: "Wholesale Dealer Discount") and
-- promo_discounts (Retail Discretionary, Sales Promotion, Performance Package, Wholesale Discretionary).
--
-- Web dealer orders (BigCommerce order on a Dealer / Promotion price list) arrive already at dealer price,
-- with no discount line. To match direct dealer orders, their gross sales are stated at the Odoo retail
-- price (product list_price x quantity) and the difference is a wholesale discount
-- (implied_dealer_discount, included in wholesale_discounts). Net sales are unchanged. Note: list_price is
-- today's retail price, not the price on the order date. (Decision: Kabeer, 2026-12-08.)
--
-- Non-revenue orders (int_odoo__order_purpose): their goods count at what was charged (~$0) in
-- gross_sales, with no discounts or offsets; their list value is in non_revenue_list_value instead.
--
-- Measures (revenue sign; returns negative):
--   gross_sales + discounts + offsets + returns = net_sales           (product lines)
--   discounts = wholesale_discounts + promo_discounts
--   net_sales + shipping_revenue + services_revenue + fee_revenue + other_revenue = total_revenue
--   total_revenue + store_credit_applied = invoice untaxed total
-- Gift card / store credit SALES (positive STORE CREDIT lines, gift card SKUs) are sales lines in their
-- order's channel, category 'Gift cards' (Kabeer, 2026-12-08). Credit applied as payment stays outside revenue.
CREATE OR REPLACE VIEW staging.int_revenue_lines
OPTIONS (description = 'Invoiced revenue by invoice line: gross sales, discounts, offsets, returns, net sales, charges; with order segment, purpose, product, customer and ship-to geography') AS
WITH il AS (SELECT * FROM staging.stg_odoo__invoice_lines),
disc AS (
  SELECT i.invoice_line_id AS disc_line_id, i.invoice_id, i.order_line_id AS disc_order_line_id, i.amount AS disc_amount,
    IFNULL(sol.discount_class, 'Discount') AS disc_class, sol.discount_type
  FROM il i LEFT JOIN staging.stg_odoo__sale_order_lines sol ON sol.order_line_id = i.order_line_id
  WHERE i.line_type = 'Discount'
),
prod AS (SELECT invoice_line_id, invoice_id, order_discount_line_id, amount FROM il WHERE is_product_line),
direct AS (
  SELECT d.disc_line_id, p.invoice_line_id, p.amount, 'direct' AS method
  FROM disc d JOIN prod p ON p.invoice_id = d.invoice_id AND p.order_discount_line_id = d.disc_order_line_id
),
spread AS (
  SELECT d.disc_line_id, p.invoice_line_id, p.amount, 'spread' AS method
  FROM disc d JOIN prod p ON p.invoice_id = d.invoice_id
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
  SELECT w.invoice_line_id,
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
    i.*,
    IF(i.line_type = 'Discount', 0, i.amount) + IF(wdo.order_id IS NOT NULL AND i.is_product_line AND i.move_type = 'out_invoice' AND rp.list_price > 0 AND i.amount >= 0, GREATEST(ROUND(rp.list_price * i.quantity, 2) - i.amount, 0), 0) AS line_amount,
    -IF(wdo.order_id IS NOT NULL AND i.is_product_line AND i.move_type = 'out_invoice' AND rp.list_price > 0 AND i.amount >= 0, GREATEST(ROUND(rp.list_price * i.quantity, 2) - i.amount, 0), 0) AS implied_dealer_discount,
    IFNULL(a.discount_alloc, 0) + IF(i.line_type = 'Discount' AND d.disc_class = 'Discount', i.amount, 0) - IF(wdo.order_id IS NOT NULL AND i.is_product_line AND i.move_type = 'out_invoice' AND rp.list_price > 0 AND i.amount >= 0, GREATEST(ROUND(rp.list_price * i.quantity, 2) - i.amount, 0), 0) AS discount_amount,
    IFNULL(a.offset_alloc, 0) + IF(i.line_type = 'Discount' AND d.disc_class = 'Offset', i.amount, 0) AS offset_amount,
    IFNULL(a.wholesale_alloc, 0) + IF(i.line_type = 'Discount' AND d.disc_class = 'Discount' AND d.discount_type = 'Wholesale Dealer Discount', i.amount, 0) - IF(wdo.order_id IS NOT NULL AND i.is_product_line AND i.move_type = 'out_invoice' AND rp.list_price > 0 AND i.amount >= 0, GREATEST(ROUND(rp.list_price * i.quantity, 2) - i.amount, 0), 0) AS wholesale_amount,
    COALESCE(a.discount_types, d.discount_type) AS discount_types,
    COALESCE(a.discount_allocation, IF(i.line_type = 'Discount', 'unallocated', NULL)) AS discount_allocation,
    i.is_product_line OR i.line_type IN ('Discount', 'Gift card') AS is_sales_line,
    i.move_type = 'out_refund' AS is_return,
    NOT IFNULL(op.is_revenue_order, TRUE) AS is_non_revenue,
    op.order_purpose
  FROM il i
  LEFT JOIN alloc a USING (invoice_line_id)
  LEFT JOIN disc d ON d.disc_line_id = i.invoice_line_id
  LEFT JOIN allocated x ON x.disc_line_id = i.invoice_line_id
  LEFT JOIN web_dealer_orders wdo ON wdo.order_id = i.order_id
  LEFT JOIN retail_price rp ON rp.product_id = i.product_id
  LEFT JOIN staging.int_odoo__order_purpose op ON op.order_id = i.order_id
  WHERE x.disc_line_id IS NULL
),
m AS (
  SELECT
    b.*,
    b.line_amount + b.discount_amount + b.offset_amount AS line_net,
    IF(b.is_sales_line AND NOT b.is_return, IF(b.is_non_revenue, b.line_amount + b.discount_amount + b.offset_amount, b.line_amount), 0) AS gross_sales,
    IF(b.is_sales_line AND NOT b.is_return AND NOT b.is_non_revenue, b.discount_amount, 0) AS discounts,
    IF(b.is_sales_line AND NOT b.is_return AND NOT b.is_non_revenue, b.wholesale_amount, 0) AS wholesale_discounts,
    IF(b.is_sales_line AND NOT b.is_return AND NOT b.is_non_revenue, b.offset_amount, 0) AS offsets,
    IF(b.is_sales_line AND b.is_return, b.line_amount + b.discount_amount + b.offset_amount, 0) AS returns,
    IF(b.is_sales_line AND NOT b.is_return AND b.is_non_revenue, b.line_amount, 0) AS non_revenue_list_value,
    IF(b.line_type = 'Shipping', b.line_amount, 0) AS shipping_revenue,
    IF(b.line_type = 'Labor and services', b.line_amount, 0) AS services_revenue,
    IF(b.line_type = 'Processing fee', b.line_amount, 0) AS fee_revenue,
    IF(b.line_type IN ('Misc charge', 'Warranty', 'Internal supplies', 'Memo', 'Sales tax', 'No product'), b.line_amount, 0) AS other_revenue,
    IF(b.line_type = 'Store credit', b.line_amount, 0) AS store_credit_applied
  FROM base b
)
SELECT
  -- keys and dates
  m.invoice_line_id,
  m.invoice_id,
  m.invoice_name,
  m.document_type,
  m.invoice_date,
  DATE_TRUNC(m.invoice_date, MONTH) AS invoice_month,
  m.payment_state,
  m.order_id,
  o.order_name,
  o.order_date,
  m.order_link,
  -- segment and purpose
  IFNULL(o.channel, 'No order') AS channel,
  IFNULL(o.order_source, 'No order') AS order_source,
  IFNULL(o.price_segment, 'Unknown') AS price_segment,
  IFNULL(o.channel_segment, 'No order') AS channel_segment,
  o.dealer_tier,
  o.pricelist,
  IFNULL(m.order_purpose, 'Revenue') AS order_purpose,
  IF(m.is_non_revenue, 'Non-revenue', 'Revenue') AS purpose_group,
  COALESCE(o.salesperson, m.invoice_salesperson) AS salesperson,
  o.sales_team,
  o.received_via,
  -- customer and geography (ship-to of the order, else of the invoice)
  COALESCE(o.customer_id, ip.commercial_partner_id) AS customer_id,
  COALESCE(o.customer_name, ip.customer_name) AS customer_name,
  COALESCE(o.customer_type, ip.customer_type) AS customer_type,
  COALESCE(o.ship_market, isp.market, ip.market, 'Unknown') AS ship_market,
  COALESCE(o.ship_country, isp.country, ip.country) AS ship_country,
  COALESCE(o.ship_state, isp.state, ip.state) AS ship_state,
  COALESCE(o.ship_city, isp.city, ip.city) AS ship_city,
  COALESCE(o.ship_zip, isp.zip, ip.zip) AS ship_zip,
  -- product
  m.product_id,
  m.sku,
  m.line_type,
  m.is_sales_line,
  CASE m.line_type WHEN 'Discount' THEN 'Discount (unallocated)' WHEN 'Gift card' THEN 'Gift cards' ELSE p.main_category END AS main_category,
  CASE m.line_type WHEN 'Discount' THEN 'Discount (unallocated)' WHEN 'Gift card' THEN 'Gift cards' ELSE p.product_category END AS product_category,
  CASE m.line_type WHEN 'Discount' THEN 'Discount (unallocated)' WHEN 'Gift card' THEN 'Gift cards' ELSE p.product_sub_category END AS product_sub_category,
  p.brand,
  IF(m.line_type IN ('Discount', 'Gift card'), 'Not applicable', p.make) AS make,
  IF(m.line_type IN ('Discount', 'Gift card'), 'Not applicable', p.model) AS model,
  IF(m.line_type IN ('Discount', 'Gift card'), 'Not applicable', p.generation) AS generation,
  p.fitment_source,
  p.category_source,
  m.description,
  m.discount_types,
  m.discount_allocation,
  -- measures
  IF(m.is_product_line, m.quantity, 0) AS units,
  m.line_amount AS list_amount,
  ROUND(m.gross_sales, 2) AS gross_sales,
  ROUND(m.discounts, 2) AS discounts,
  ROUND(m.wholesale_discounts, 2) AS wholesale_discounts,
  ROUND(IF(m.is_sales_line AND NOT m.is_return AND NOT m.is_non_revenue, m.implied_dealer_discount, 0), 2) AS implied_dealer_discount,
  ROUND(m.discounts - m.wholesale_discounts, 2) AS promo_discounts,
  ROUND(m.offsets, 2) AS offsets,
  ROUND(m.returns, 2) AS returns,
  ROUND(m.gross_sales + m.discounts + m.offsets + m.returns, 2) AS net_sales,
  ROUND(m.non_revenue_list_value, 2) AS non_revenue_list_value,
  m.shipping_revenue,
  m.services_revenue,
  m.fee_revenue,
  m.other_revenue,
  ROUND(m.gross_sales + m.discounts + m.offsets + m.returns + m.shipping_revenue + m.services_revenue + m.fee_revenue + m.other_revenue, 2) AS total_revenue,
  m.store_credit_applied,
  m.amount AS invoice_line_amount
FROM m
LEFT JOIN staging.stg_odoo__sale_orders o ON o.order_id = m.order_id
LEFT JOIN staging.stg_odoo__products p ON p.product_id = m.product_id
LEFT JOIN staging.stg_odoo__partners ip ON ip.partner_id = m.invoice_partner_id
LEFT JOIN staging.stg_odoo__partners isp ON isp.partner_id = m.invoice_ship_to_partner_id;
