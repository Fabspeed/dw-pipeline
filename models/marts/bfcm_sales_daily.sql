-- Daily sales by channel for the BFCM dashboard, with the dashboard's own definitions (Kabeer, 2026-11-20),
-- so its numbers stay as they were when it read Odoo directly. One row per day and channel.
--   channel     ecommerce  BigCommerce order id (any price list)
--               phone      retail price list, no BigCommerce id; phone_paid split out
--               phone_paid phone orders whose customer phone (order phone, customer phone / mobile, or parent
--                          company's) made an inbound CallRail call from Google Ads, Facebook Ads, Facebook Call Ad
--                          or Instagram Ads from 30 days before the order date up to and including it
--               partner    any other price list, no BigCommerce id
--   orders      confirmed orders (state sale / done), by Odoo order date (US Eastern)
--   gross_sales price x quantity of every line that is not negative, shipping included, before line discount %
--   discounts   negative (discount) lines + line discount %; gross - discounts = Odoo untaxed amount
--               Store credit applied as payment is left out of both; selling a gift card / store credit counts
--   refunds     posted credit notes (untaxed, store credit lines left out), dated by their own invoice date,
--               in the channel of the order they refund (the credit note's source document, else its order link)
--   net_sales   gross - discounts - refunds. Pre-tax.
-- Dates: Oct 15 - Jan 9 of the 2025 season and Oct 15 onward this season (the dashboard's two windows).
CREATE OR REPLACE VIEW marts.bfcm_sales_daily
OPTIONS (description = 'BFCM dashboard: daily orders, gross sales, discounts, refunds and net sales by channel (ecommerce, phone, phone_paid, partner), with the dashboard definitions') AS
WITH o AS (
  SELECT order_id, order_date, partner_id, customer_id,
    CASE WHEN order_source = 'Web' THEN 'ecommerce' WHEN channel = 'Phone' THEN 'phone' ELSE 'partner' END AS ch
  FROM staging.stg_odoo__sale_orders
  WHERE order_status = 'Confirmed'
),
phones AS (  -- last 10 digits of every number on the order, its customer and the customer's company
  SELECT DISTINCT o.order_id, RIGHT(REGEXP_REPLACE(p, r'[^0-9]', ''), 10) AS phone10
  FROM o
  JOIN raw_odoo.sale_order so ON so.id = o.order_id
  LEFT JOIN raw_odoo.res_partner c ON c.id = so.partner_id
  LEFT JOIN raw_odoo.res_partner pc ON pc.id = c.parent_id
  CROSS JOIN UNNEST([so.x_studio_phone, c.phone, c.mobile, pc.phone, pc.mobile]) AS p
  WHERE o.ch = 'phone' AND LENGTH(REGEXP_REPLACE(IFNULL(p, ''), r'[^0-9]', '')) >= 10
),
paid_calls AS (
  SELECT DISTINCT date AS call_date, RIGHT(REGEXP_REPLACE(calls__customer_phone_number, r'[^0-9]', ''), 10) AS phone10
  FROM raw_ads.callrail_calls
  WHERE calls__direction = 'inbound'
    AND calls__source IN ('Google Ads', 'Facebook Ads', 'Facebook Call Ad', 'Instagram Ads')
),
paid_orders AS (
  SELECT DISTINCT ph.order_id
  FROM phones ph
  JOIN o USING (order_id)
  JOIN paid_calls c ON c.phone10 = ph.phone10 AND c.call_date BETWEEN DATE_SUB(o.order_date, INTERVAL 30 DAY) AND o.order_date
),
oc AS (
  SELECT o.order_id, o.order_date, IF(o.ch = 'phone' AND p.order_id IS NOT NULL, 'phone_paid', o.ch) AS channel
  FROM o LEFT JOIN paid_orders p USING (order_id)
),
sales AS (
  SELECT oc.order_date AS date, oc.channel,
    COUNT(DISTINCT oc.order_id) AS orders,
    SUM(IF(l.subtotal >= 0, l.list_amount, 0)) AS gross_sales,
    SUM(IF(l.subtotal >= 0, l.list_amount - l.subtotal, -l.subtotal)) AS discounts
  FROM oc
  JOIN staging.stg_odoo__sale_order_lines l USING (order_id)
  WHERE l.line_type != 'Store credit'
  GROUP BY 1, 2
),
-- orders with no lines (or only store credit) still count as orders
counts AS (SELECT order_date AS date, channel, COUNT(*) AS orders FROM oc GROUP BY 1, 2),
refunds AS (
  SELECT i.invoice_date AS date,
    -- the refunded order may since have been cancelled: then its channel comes from the order itself
    COALESCE(oc.channel, CASE WHEN so2.order_source = 'Web' THEN 'ecommerce' WHEN so2.channel = 'Phone' THEN 'phone' ELSE 'partner' END) AS channel,
    -SUM(i.amount) AS refunds
  FROM staging.stg_odoo__invoice_lines i
  JOIN (SELECT id, REGEXP_EXTRACT(invoice_origin, r'S[0-9]+') AS origin FROM raw_odoo.account_move
        WHERE state = 'posted' AND move_type = 'out_refund') m ON m.id = i.invoice_id
  LEFT JOIN staging.stg_odoo__sale_orders so ON so.order_name = m.origin
  LEFT JOIN oc ON oc.order_id = COALESCE(so.order_id, i.order_id)
  LEFT JOIN staging.stg_odoo__sale_orders so2 ON so2.order_id = COALESCE(so.order_id, i.order_id)
  WHERE i.line_type != 'Store credit'
  GROUP BY 1, 2
),
grid AS (
  SELECT d AS date, ch AS channel
  FROM UNNEST(ARRAY_CONCAT(GENERATE_DATE_ARRAY('2025-10-15', '2026-01-09'),
                           GENERATE_DATE_ARRAY('2026-10-15', CURRENT_DATE('America/New_York')))) AS d,
       UNNEST(['ecommerce', 'phone_paid', 'phone', 'partner']) AS ch
)
SELECT
  FORMAT_DATE('%Y-%m-%d', g.date) AS date,
  g.channel,
  IFNULL(c.orders, 0) AS orders,
  ROUND(IFNULL(s.gross_sales, 0), 2) AS gross_sales,
  ROUND(IFNULL(s.discounts, 0), 2) AS discounts,
  ROUND(IFNULL(r.refunds, 0), 2) AS refunds,
  ROUND(IFNULL(s.gross_sales, 0) - IFNULL(s.discounts, 0) - IFNULL(r.refunds, 0), 2) AS net_sales
FROM grid g
LEFT JOIN counts c USING (date, channel)
LEFT JOIN sales s USING (date, channel)
LEFT JOIN refunds r USING (date, channel);
