#!/usr/bin/env bash
# Spot checks for raw_odoo. Run from Cloud Shell: bash ops/checks/verify_raw_odoo.sh
q() { bq query --nouse_legacy_sql --format=pretty "$1" 2>/dev/null; }

echo "== Confirmed orders Oct 31 - Nov 20 (ET); BFCM dashboard has 367 =="
q "SELECT COUNT(*) AS confirmed_orders,
          COUNTIF(big_commerce_order_id IS NOT NULL) AS with_bc_id,
          ROUND(SUM(amount_untaxed), 2) AS untaxed_total
   FROM raw_odoo.sale_order
   WHERE state IN ('sale','done')
     AND DATE(date_order, 'America/New_York') BETWEEN '2026-10-31' AND '2026-11-20'"

echo "== History range =="
q "SELECT MIN(DATE(date_order)) AS oldest_order, MAX(write_date) AS newest_change,
          COUNT(*) AS orders, COUNTIF(state IN ('sale','done')) AS confirmed
   FROM raw_odoo.sale_order"

echo "== Orphan lines (line whose order is missing) =="
q "SELECT COUNT(*) AS orphan_lines FROM raw_odoo.sale_order_line l
   LEFT JOIN raw_odoo.sale_order o ON o.id = l.order_id WHERE o.id IS NULL"

echo "== Customer invoices and credit notes =="
q "SELECT move_type, state, COUNT(*) AS n FROM raw_odoo.account_move GROUP BY 1, 2 ORDER BY 1, 2"

echo "== Load log =="
q "SELECT model, mode, status, rows_read, rows_deleted,
          TIMESTAMP_DIFF(finished_at, started_at, SECOND) AS secs
   FROM raw_odoo._load_log ORDER BY started_at"
