-- Sales orders with segment, status and ship-to geography.
--   order_source   Web when the order has a BigCommerce order id, else Direct (phone, email, dealer, showroom)
--   price_segment  Retail (Retail / Public or Default USD price list), Dealer (Dealer-* and Promotion-*
--                  price lists, incl. Pelican Parts and "Promotion Tier"), Unknown (no price list)
--   channel        how sales are split (Kabeer, 2026-12-08): E-Commerce = retail price list + BigCommerce
--                  order id; Phone = retail price list, no BigCommerce id; Partner = any non-retail price
--                  list (dealers, promotions, incl. dealer orders placed on the website, and orders with
--                  no price list)
--   order_status   Confirmed (sale/done), Cancelled, Quote (draft/sent/other)
--   cancel_type    for cancelled orders: Web order cancelled (BigCommerce orders are placed orders),
--                  Confirmed order cancelled (Odoo kept previous_state = sale), Quote cancelled (all others:
--                  Odoo does not record whether most cancelled orders were ever confirmed)
--   geography      ship-to address (falls back to the customer's address)
CREATE OR REPLACE VIEW staging.stg_odoo__sale_orders
OPTIONS (description = 'Odoo sales orders: status, cancel type, channel segment (web/direct x retail/dealer), ship-to geography') AS
SELECT
  s.id AS order_id,
  s.name AS order_name,
  s.state AS odoo_state,
  CASE WHEN s.state IN ('sale', 'done') THEN 'Confirmed' WHEN s.state = 'cancel' THEN 'Cancelled' ELSE 'Quote' END AS order_status,
  CASE WHEN s.state IS NULL OR s.state != 'cancel' THEN NULL
       WHEN NULLIF(TRIM(s.big_commerce_order_id), '') IS NOT NULL THEN 'Web order cancelled'
       WHEN s.previous_state IN ('sale', 'done') THEN 'Confirmed order cancelled'
       ELSE 'Quote cancelled' END AS cancel_type,
  s.cancel_reason_id__display AS cancel_reason,
  s.date_order AS ordered_at,
  DATE(s.date_order, 'America/New_York') AS order_date,
  NULLIF(TRIM(s.big_commerce_order_id), '') AS bigcommerce_order_id,
  IF(NULLIF(TRIM(s.big_commerce_order_id), '') IS NOT NULL, 'Web', 'Direct') AS order_source,
  s.pricelist_id__display AS pricelist,
  CASE WHEN s.pricelist_id__display IS NULL THEN 'Unknown'
       WHEN STARTS_WITH(s.pricelist_id__display, 'Retail') OR STARTS_WITH(s.pricelist_id__display, 'Default') THEN 'Retail'
       WHEN STARTS_WITH(s.pricelist_id__display, 'Dealer') OR STARTS_WITH(s.pricelist_id__display, 'Promotion') THEN 'Dealer'
       ELSE 'Other' END AS price_segment,
  CASE WHEN STARTS_WITH(s.pricelist_id__display, 'Dealer') OR STARTS_WITH(s.pricelist_id__display, 'Promotion')
       THEN TRIM(REGEXP_REPLACE(REGEXP_REPLACE(s.pricelist_id__display, r'\s*\(USD\)$', ''), r'^(Dealer|Promotion)\s*-\s*', '')) END AS dealer_tier,
  CONCAT(IF(NULLIF(TRIM(s.big_commerce_order_id), '') IS NOT NULL, 'Web', 'Direct'), ' / ',
    CASE WHEN s.pricelist_id__display IS NULL THEN 'Unknown'
         WHEN STARTS_WITH(s.pricelist_id__display, 'Retail') OR STARTS_WITH(s.pricelist_id__display, 'Default') THEN 'Retail'
         WHEN STARTS_WITH(s.pricelist_id__display, 'Dealer') OR STARTS_WITH(s.pricelist_id__display, 'Promotion') THEN 'Dealer'
         ELSE 'Other' END) AS channel_segment,
  CASE
    WHEN (STARTS_WITH(s.pricelist_id__display, 'Retail') OR STARTS_WITH(s.pricelist_id__display, 'Default'))
         AND NULLIF(TRIM(s.big_commerce_order_id), '') IS NOT NULL THEN 'E-Commerce'
    WHEN STARTS_WITH(s.pricelist_id__display, 'Retail') OR STARTS_WITH(s.pricelist_id__display, 'Default') THEN 'Phone'
    ELSE 'Partner'
  END AS channel,
  s.user_id__display AS salesperson,
  s.team_id__display AS sales_team,
  s.x_received_via AS received_via,
  s.partner_id,
  c.commercial_partner_id AS customer_id,
  c.customer_name,
  c.customer_type,
  c.is_brand_ambassador, c.is_employee, c.is_npd, c.is_sema, c.is_vendor, c.is_precision,
  s.partner_shipping_id AS ship_to_partner_id,
  COALESCE(sh.country, c.country) AS ship_country,
  IF(sh.country IS NOT NULL, sh.state, c.state) AS ship_state,
  IF(sh.country IS NOT NULL, sh.city, c.city) AS ship_city,
  IF(sh.country IS NOT NULL, sh.zip, c.zip) AS ship_zip,
  IF(sh.country IS NOT NULL, sh.market, c.market) AS ship_market,
  s.amount_untaxed,
  s.amount_total,
  s.invoice_status,
  s.tag_ids AS order_tag_ids,
  s.client_order_ref,
  s.origin
FROM raw_odoo.sale_order s
LEFT JOIN staging.stg_odoo__partners c ON c.partner_id = s.partner_id
LEFT JOIN staging.stg_odoo__partners sh ON sh.partner_id = s.partner_shipping_id;
