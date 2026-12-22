-- Helpdesk tickets with status, timing, customer and order context. One row per ticket, archived included.
--
-- status       Open = active ticket in a stage that is not a closing stage (helpdesk.stage.fold = FALSE)
--              Closed = active ticket in a closing stage (Closed, Resolved - Confirmation Pending)
--              Archived = archived in Odoo (mostly old New/Unreviewed tickets); left out of open counts
-- days_open    created -> closed for closed tickets, created -> today for open ones (America/New_York days)
-- sale order   Odoo's sale_order_id, else the Studio "Sales Order" field (x_studio_sales_order); never conflict
-- product      Odoo's product_id, else the Studio "SKU" field (x_studio_sku)
-- priority     Odoo stars: 0 Low, 1 Medium, 2 High, 3 Urgent
-- Contains customer email and phone: staging only. marts.fct_helpdesk_tickets leaves them out.
CREATE OR REPLACE VIEW staging.stg_odoo__helpdesk_tickets
OPTIONS (description = 'Odoo helpdesk tickets: status (open/closed/archived), days open, SLA and response times, customer and sales-order context') AS
WITH t AS (
  SELECT
    t.*,
    COALESCE(t.sale_order_id, t.x_studio_sales_order) AS so_id,
    COALESCE(t.product_id, t.x_studio_sku) AS prod_id,
    s.fold AS stage_is_closing,
    s.sequence AS stage_sequence
  FROM raw_odoo.helpdesk_ticket t
  LEFT JOIN raw_odoo.helpdesk_stage s ON s.id = t.stage_id
)
SELECT
  t.id AS ticket_id,
  t.ticket_ref,
  t.name AS subject,
  t.team_id__display AS team,
  t.stage_id__display AS stage,
  t.stage_sequence,
  CASE WHEN NOT t.active THEN 'Archived'
       WHEN t.stage_is_closing THEN 'Closed'
       ELSE 'Open' END AS status,
  t.active AND NOT IFNULL(t.stage_is_closing, FALSE) AS is_open,
  NOT t.active AS is_archived,
  t.ticket_type_id__display AS ticket_type,
  CASE t.priority WHEN '0' THEN 'Low' WHEN '1' THEN 'Medium' WHEN '2' THEN 'High' WHEN '3' THEN 'Urgent' END AS priority,
  SAFE_CAST(t.priority AS INT64) AS priority_level,
  t.tag_ids,
  t.user_id__display AS assigned_to,
  t.medium_id__display AS channel,
  t.source_id__display AS source,

  -- timing
  t.create_date AS created_at,
  DATE(t.create_date, 'America/New_York') AS created_date,
  t.assign_date AS assigned_at,
  t.close_date AS closed_at,
  DATE(t.close_date, 'America/New_York') AS closed_date,
  t.date_last_stage_update AS last_stage_change_at,
  DATE_DIFF(
    IF(t.active AND NOT IFNULL(t.stage_is_closing, FALSE), CURRENT_DATE('America/New_York'),
       DATE(COALESCE(t.close_date, t.date_last_stage_update), 'America/New_York')),
    DATE(t.create_date, 'America/New_York'), DAY) AS days_open,
  DATE_DIFF(CURRENT_DATE('America/New_York'), DATE(t.date_last_stage_update, 'America/New_York'), DAY) AS days_in_stage,
  t.assign_hours AS hours_to_assign,
  t.close_hours AS hours_to_close,
  t.first_response_hours,
  t.avg_response_hours,
  t.total_response_hours,
  t.sla_deadline,
  t.sla_reached,
  t.sla_reached_late,
  t.active AND NOT IFNULL(t.stage_is_closing, FALSE) AND t.sla_deadline < CURRENT_TIMESTAMP() AS is_past_sla,
  t.oldest_unanswered_customer_message_date AS oldest_unanswered_message_at,
  t.oldest_unanswered_customer_message_date IS NOT NULL AS awaiting_reply,
  t.closed_by_partner AS closed_by_customer,
  NULLIF(t.rating_last_value, 0) AS customer_rating,

  -- customer
  t.partner_id,
  c.commercial_partner_id AS customer_id,
  COALESCE(c.customer_name, t.partner_name, t.partner_id__display) AS customer_name,
  c.customer_type,
  c.market AS customer_market,
  COALESCE(NULLIF(t.partner_email, ''), c.email) AS customer_email,
  COALESCE(NULLIF(t.partner_phone, ''), NULLIF(t.x_studio_phone, '')) AS customer_phone,

  -- order and product
  t.so_id AS sale_order_id,
  COALESCE(o.order_name, t.sale_order_id__display, t.x_studio_sales_order__display) AS order_name,
  o.order_date,
  o.order_status,
  o.channel AS order_channel,
  o.channel_segment AS order_channel_segment,
  t.prod_id AS product_id,
  COALESCE(p.sku, t.product_id__display, t.x_studio_sku__display) AS sku,
  p.main_category,
  p.product_category,
  p.make,
  p.model,
  p.generation,
  ARRAY_LENGTH(t.invoice_ids) AS invoice_count,
  ARRAY_LENGTH(t.picking_ids) AS picking_count,

  t.description,
  t.write_date AS updated_at
FROM t
LEFT JOIN staging.stg_odoo__partners c ON c.partner_id = t.partner_id
LEFT JOIN staging.stg_odoo__sale_orders o ON o.order_id = t.so_id
LEFT JOIN staging.stg_odoo__products p ON p.product_id = t.prod_id;
