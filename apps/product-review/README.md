# Product review page

Claude artifact: https://claude.ai/artifact/QQGTWBjKBpa19Pd2KirNM1 (declares the `mcp` capability for the
claude.ai connector named **BigQuery**, tool `execute_sql`, project `fabspeed-dw-prod`).

- Reads `quality.product_review_queue`; detail panel reads `ref.product_fitment`.
- Verify: records `verified` in `ref.product_review_log`; when categories are missing and a suggestion exists,
  first writes the suggested category to `ref.product_catalog` (logged in `ref.product_change_log`).
- Edit: upserts `ref.product_catalog`, adds `ref.product_fitment` rows on the parent product SKU (blank make =
  Universal), logs every changed field, records `edited`.
- Ignore: records `ignored` with a note.
- Copy fix list: tab-separated BigCommerce / Odoo fixes for the external workbook (pages can't download files).
- Who did it: `SESSION_USER()`, the viewer's own Google identity via the connector.

Reviewer access: membership of the Google group product-reviewers@fabspeed.com, set up once by
ops/iam/product_reviewer_setup.sh (custom roles "Product reviewer" and "Product review writer", a view grant
on quality.product_review_queue, table grants on four ref tables, and authorized datasets so the views can
read staging, marts, ref and raw data for the reviewer).
