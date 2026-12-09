-- Sales order lines (no section/note rows), with the product's line type and discount class.
-- Discounts are separate "DISCOUNT PRODUCT" lines; product lines point at their discount line via
-- discount_line_id. discount_class splits discount types into true discounts and offsets
-- (marketing, R&D, customer service, warranty shipping, customer satisfaction: costs of doing
-- business, kept out of the discount metrics).
CREATE OR REPLACE VIEW staging.stg_odoo__sale_order_lines
OPTIONS (description = 'Odoo sales order lines with line type, list amount and discount class (discount vs offset)') AS
SELECT
  l.id AS order_line_id,
  l.order_id,
  l.sequence,
  l.product_id,
  p.sku,
  -- Store credit / gift card lines with a positive line value (price x quantity, before any credit-note sign)
  -- sell credit or a gift card: a sale (Kabeer, 2026-12-08). Negative ones (negative price or quantity)
  -- apply credit or a gift card as payment.
  CASE WHEN p.line_type IN ('Store credit', 'Gift card') AND l.price_unit * l.product_uom_qty > 0 THEN 'Gift card'
       WHEN p.line_type IN ('Store credit', 'Gift card') AND l.price_unit * l.product_uom_qty < 0 THEN 'Store credit'
       ELSE COALESCE(p.line_type, IF(l.product_id IS NULL, 'No product', 'Product')) END AS line_type,
  IFNULL(p.is_product_line, FALSE) AS is_product_line,
  l.name AS description,
  l.product_uom_qty AS quantity,
  l.price_unit,
  l.discount AS discount_percent,
  l.price_unit * l.product_uom_qty AS list_amount,
  l.price_subtotal AS subtotal,
  l.discount_line_id,
  l.discount_type_id__display AS discount_type,
  CASE
    WHEN l.discount_type_id__display IS NULL THEN NULL
    WHEN l.discount_type_id__display IN ('Marketing Offset', 'R&D Offset', 'Customer Service Offset', 'Warranty Shipping Offset')
      OR STARTS_WITH(l.discount_type_id__display, 'Customer Satisfaction') THEN 'Offset'
    ELSE 'Discount'
  END AS discount_class,
  IFNULL(l.is_delivery, FALSE) AS is_delivery,
  IFNULL(l.is_downpayment, FALSE) AS is_downpayment,
  l.qty_delivered,
  l.qty_invoiced,
  l.salesman_id__display AS salesperson
FROM raw_odoo.sale_order_line l
LEFT JOIN staging.stg_odoo__products p ON p.product_id = l.product_id
WHERE l.display_type IS NULL;
