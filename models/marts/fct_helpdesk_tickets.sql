-- Helpdesk tickets for reporting: one row per ticket (archived included; filter on status).
-- Built on staging.stg_odoo__helpdesk_tickets, which has the definitions. Leaves out the customer's email,
-- phone, the ticket subject and description (free text that often holds names, VINs and addresses):
-- join to marts.dim_customer on customer_id for the customer, or read staging for the text.
-- A view, not a table, so it needs no change to the hourly build_marts scheduled query (11k rows, cheap).
CREATE OR REPLACE VIEW marts.fct_helpdesk_tickets
OPTIONS (description = 'Odoo helpdesk tickets: status, type, team, timing, SLA, customer type, order and product. No contact details or free text. See staging.stg_odoo__helpdesk_tickets.') AS
SELECT
  ticket_id, ticket_ref, team, stage, stage_sequence, status, is_open, is_archived,
  ticket_type, priority, priority_level, tag_ids, assigned_to, channel, source,
  created_at, created_date, assigned_at, closed_at, closed_date, last_stage_change_at,
  days_open, days_in_stage, hours_to_assign, hours_to_close,
  first_response_hours, avg_response_hours, total_response_hours,
  sla_deadline, sla_reached, sla_reached_late, is_past_sla,
  oldest_unanswered_message_at, awaiting_reply, closed_by_customer, customer_rating,
  customer_id, customer_type, customer_market,
  sale_order_id, order_name, order_date, order_status, order_channel, order_channel_segment,
  product_id, sku, main_category, product_category, make, model, generation,
  invoice_count, picking_count, updated_at
FROM staging.stg_odoo__helpdesk_tickets;
