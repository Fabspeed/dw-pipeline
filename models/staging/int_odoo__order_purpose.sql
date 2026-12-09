-- Why an order was placed: revenue, or a non-revenue purpose (R&D, marketing seeding, dealer POS,
-- warranty / customer-service replacement). Rules from the Jun-Dec 2026 review, in priority order.
--
-- An order is NON-REVENUE only when it is (near) free: net goods <= max($0.01, 5% of list value),
-- where net goods = order untaxed total - shipping - store credit / gift card applied. Orders with a
-- real amount stay revenue even when tagged R&D or marketing (so revenue and net sales are complete),
-- but are labelled so they can be filtered out of discount analysis.
--
--   Non-revenue: R&D                     salesperson "R&D" or an "R&D Offset" discount
--   Non-revenue: Marketing seeding       salesperson "Marketing", a "Marketing Offset", or a Brand Ambassador customer
--   Non-revenue: Dealer POS / merch      only POS / merch items (staging.int_odoo__promo_skus)
--   Non-revenue: Warranty / CS           a warranty item (Labor - Internal/Warranty, Warranty and Replacement,
--                                        a free internal part 000-...) or a Customer Service / Warranty Shipping /
--                                        Customer Satisfaction offset
--   Non-revenue: Other $0                anything else that is free (review)
--   Revenue: R&D / Revenue: Partial marketing sponsorship / Revenue
CREATE OR REPLACE VIEW staging.int_odoo__order_purpose
OPTIONS (description = 'Order purpose (revenue vs non-revenue reasons) for every sales order') AS
WITH l AS (
  SELECT
    l.order_id,
    SUM(IF(l.is_product_line AND l.price_unit > 0, l.list_amount, 0)) AS product_list_value,
    SUM(IF(l.line_type = 'Shipping', l.subtotal, 0)) AS shipping,
    SUM(IF(l.line_type IN ('Store credit', 'Gift card') AND l.subtotal < 0, l.subtotal, 0)) AS credit_applied,
    COUNTIF(l.is_product_line AND l.price_unit > 0 AND ps.product_id IS NULL
            AND l.sku NOT IN ('LABOR - INTERNAL/WARRANTY', 'WARRANTY AND REPLACEMENT')
            AND NOT (REGEXP_CONTAINS(l.sku, r'^[0-9]{3}-') AND (l.price_unit = 0 OR l.discount_percent >= 99.99))) AS real_product_lines,
    COUNTIF(ps.product_id IS NOT NULL) AS promo_lines,
    LOGICAL_OR(l.sku IN ('LABOR - INTERNAL/WARRANTY', 'WARRANTY AND REPLACEMENT')
               OR (REGEXP_CONTAINS(l.sku, r'^[0-9]{3}-') AND (l.price_unit = 0 OR l.discount_percent >= 99.99))) AS has_warranty_item,
    LOGICAL_OR(l.discount_type = 'R&D Offset') AS has_rnd_offset,
    LOGICAL_OR(l.discount_type = 'Marketing Offset') AS has_marketing_offset,
    LOGICAL_OR(l.discount_type IN ('Customer Service Offset', 'Warranty Shipping Offset') OR STARTS_WITH(l.discount_type, 'Customer Satisfaction')) AS has_cs_offset
  FROM staging.stg_odoo__sale_order_lines l
  LEFT JOIN staging.int_odoo__promo_skus ps ON ps.product_id = l.product_id
  GROUP BY 1
),
x AS (
  SELECT
    o.order_id,
    o.amount_untaxed,
    IFNULL(l.product_list_value, 0) AS product_list_value,
    o.amount_untaxed - IFNULL(l.shipping, 0) - IFNULL(l.credit_applied, 0) AS net_goods,
    o.amount_untaxed - IFNULL(l.shipping, 0) - IFNULL(l.credit_applied, 0)
      <= GREATEST(0.01, 0.05 * IFNULL(l.product_list_value, 0)) AS is_near_zero,
    IFNULL(o.salesperson = 'R&D' OR l.has_rnd_offset, FALSE) AS is_rnd,
    IFNULL(o.salesperson = 'Marketing' OR l.has_marketing_offset, FALSE) AS is_marketing,
    IFNULL(o.is_brand_ambassador OR o.customer_type = 'Brand Ambassador', FALSE) AS is_ambassador,
    IFNULL(l.promo_lines, 0) > 0 AND IFNULL(l.real_product_lines, 0) = 0 AS is_promo_only,
    IFNULL(l.has_warranty_item OR l.has_cs_offset, FALSE) AS is_warranty_cs
  FROM staging.stg_odoo__sale_orders o
  LEFT JOIN l USING (order_id)
)
SELECT
  order_id,
  CASE
    WHEN is_near_zero AND is_rnd THEN 'Non-revenue: R&D'
    WHEN is_near_zero AND (is_marketing OR is_ambassador) THEN 'Non-revenue: Marketing seeding'
    WHEN is_near_zero AND is_promo_only THEN 'Non-revenue: Dealer POS / merch'
    WHEN is_near_zero AND is_warranty_cs THEN 'Non-revenue: Warranty / CS replacement'
    WHEN is_near_zero THEN 'Non-revenue: Other $0'
    WHEN is_rnd THEN 'Revenue: R&D'
    WHEN is_marketing THEN 'Revenue: Partial marketing sponsorship'
    ELSE 'Revenue'
  END AS order_purpose,
  NOT is_near_zero AS is_revenue_order,
  product_list_value,
  net_goods,
  is_rnd, is_marketing, is_ambassador, is_promo_only, is_warranty_cs
FROM x;
