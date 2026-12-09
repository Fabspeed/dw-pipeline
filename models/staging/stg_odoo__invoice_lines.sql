-- Posted customer invoice and credit-note lines (product / charge lines only; no tax, receivable or
-- section rows). amount = untaxed amount in revenue sign (+ on invoices, - on credit notes).
-- Each line is tied to its sales order line and order (first linked sale line); credit notes without
-- a link inherit the order of the invoice they reverse. Lines with no order keep the invoice's own
-- partner and ship-to.
CREATE OR REPLACE VIEW staging.stg_odoo__invoice_lines
OPTIONS (description = 'Posted customer invoice / credit-note lines with order link, product line type and revenue-sign amount') AS
WITH mv AS (
  SELECT * FROM raw_odoo.account_move
  WHERE state = 'posted' AND move_type IN ('out_invoice', 'out_refund')
),
l AS (
  SELECT
    l.id AS invoice_line_id,
    l.move_id AS invoice_id,
    l.sequence,
    l.product_id,
    l.name AS description,
    l.quantity,
    l.price_unit,
    -l.balance AS amount,
    l.sale_line_ids[SAFE_OFFSET(0)] AS order_line_id,
    IFNULL(l.is_downpayment, FALSE) AS is_downpayment
  FROM raw_odoo.account_move_line l
  WHERE l.display_type = 'product' AND l.move_id IN (SELECT id FROM mv)
),
first_order AS (  -- the order of each invoice's first linked line, for credit notes that reverse it
  SELECT l.invoice_id, ARRAY_AGG(sol.order_id ORDER BY l.sequence, l.invoice_line_id LIMIT 1)[OFFSET(0)] AS order_id
  FROM l JOIN raw_odoo.sale_order_line sol ON sol.id = l.order_line_id
  GROUP BY 1
)
SELECT
  l.invoice_line_id,
  l.invoice_id,
  mv.name AS invoice_name,
  mv.move_type,
  IF(mv.move_type = 'out_refund', 'Credit note', 'Invoice') AS document_type,
  mv.invoice_date,
  mv.payment_state,
  mv.reversed_entry_id AS reversed_invoice_id,
  mv.partner_id AS invoice_partner_id,
  mv.partner_shipping_id AS invoice_ship_to_partner_id,
  mv.invoice_user_id__display AS invoice_salesperson,
  l.sequence,
  l.product_id,
  p.sku,
  -- Store credit / gift card lines with a positive line value (price x quantity, before any credit-note sign)
  -- sell credit or a gift card: a sale (Kabeer, 2026-12-08). Negative ones (negative price or quantity)
  -- apply credit or a gift card as payment.
  CASE WHEN p.line_type IN ('Store credit', 'Gift card') AND l.price_unit * l.quantity > 0 THEN 'Gift card'
       WHEN p.line_type IN ('Store credit', 'Gift card') AND l.price_unit * l.quantity < 0 THEN 'Store credit'
       ELSE COALESCE(p.line_type, IF(l.product_id IS NULL, 'No product', 'Product')) END AS line_type,
  IFNULL(p.is_product_line, FALSE) AS is_product_line,
  l.description,
  l.quantity * IF(mv.move_type = 'out_refund', -1, 1) AS quantity,
  l.price_unit,
  l.amount,
  l.is_downpayment,
  l.order_line_id,
  sol.discount_line_id AS order_discount_line_id,   -- product lines: the discount line that discounts them
  sol.discount_type_id__display AS order_line_discount_type,
  COALESCE(sol.order_id, rev.order_id) AS order_id,
  CASE WHEN sol.order_id IS NOT NULL THEN 'order_line' WHEN rev.order_id IS NOT NULL THEN 'reversed_invoice' END AS order_link
FROM l
JOIN mv ON mv.id = l.invoice_id
LEFT JOIN staging.stg_odoo__products p ON p.product_id = l.product_id
LEFT JOIN raw_odoo.sale_order_line sol ON sol.id = l.order_line_id
LEFT JOIN first_order rev ON rev.invoice_id = mv.reversed_entry_id;
