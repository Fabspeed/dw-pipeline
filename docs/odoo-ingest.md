# Odoo → BigQuery (`odoo-ingest`)

Copies Odoo models into `fabspeed-dw-prod.raw_odoo`. Code: [`jobs/odoo-ingest`](../jobs/odoo-ingest).

## Connection

| Setting | Value |
|---|---|
| Odoo | 17.0+e (Enterprise), https://fabspeed.odoo.com |
| Database | `fabspeed-odoo1-master-796464` |
| API | JSON-RPC at `/jsonrpc` (Odoo 17 has no JSON-2 API) |
| Login | kabeer@llamacapital.partners, using an API key (not the password) |
| Key | Secret Manager `odoo-api-key`, latest version |

The job sees exactly what that Odoo user can see. If the user loses access to Sales or Accounting, the affected tables stop updating, and the weekly sweep refuses to run (see the safety stop under Modes).

Odoo has deprecated JSON-RPC from version 19 and will remove it in a later version. All Odoo calls go through `odoo_ingest/odoo_client.py`, so moving to JSON-2 after an Odoo upgrade only means changing that file.

## Tables

| Table | Odoo model | Filter | Rows at first load (2026-12-03) |
|---|---|---|---|
| `res_partner` | res.partner | includes archived | 141,139 |
| `product_category` | product.category | | 81 |
| `product_template` | product.template | includes archived | 11,624 |
| `product_product` | product.product | includes archived | 11,627 |
| `product_pricelist` | product.pricelist | includes archived | 14 |
| `sale_order` | sale.order | all states, since 2020-01-17 | 61,487 |
| `sale_order_line` | sale.order.line | | 210,948 |
| `account_move` | account.move | customer invoices and credit notes only (`out_invoice`, `out_refund`) | 45,360 |
| `account_move_line` | account.move.line | lines of those moves only | 296,079 |
| `helpdesk_team` | helpdesk.team | includes archived; first loaded 2026-12-21 | 35 |
| `helpdesk_stage` | helpdesk.stage | `fold` = closing stage (Closed, Resolved - Confirmation Pending) | 19 |
| `helpdesk_ticket` | helpdesk.ticket | includes archived (3,890); since 2020-02-20; `partner_id`, `sale_order_id` for joins | 11,037 |

Models are configured in [`odoo_ingest/config.py`](../jobs/odoo-ingest/odoo_ingest/config.py). Parent models (orders, invoices) are listed before their line models.

### Columns

Every **stored** field the Odoo user can read is copied, including custom `x_` and Studio fields. These are skipped:

- file and image fields (`binary`)
- one2many lists (the child tables already hold those links)
- chatter, activity and token fields (`message_*`, `activity_*`, `website_message*`, `access_*`, `signup_token`)

| Odoo type | BigQuery |
|---|---|
| many2one | `<field>` INT64 (the id) **and** `<field>__display` STRING (its name), e.g. `pricelist_id`, `pricelist_id__display` |
| many2many | `<field>` ARRAY&lt;INT64&gt; |
| integer | INT64 |
| float, monetary | FLOAT64 (cast to NUMERIC in staging for money math) |
| boolean | BOOL |
| date | DATE |
| datetime | TIMESTAMP, **UTC** |
| char, text, html, selection, reference | STRING |
| json, properties | STRING (JSON text) |

Odoo returns `False` for empty values. These become `NULL`, except in boolean fields. Every row also has `_loaded_at`, the time of the run that last wrote it.

Fields worth knowing on `sale_order`: `big_commerce_order_id` (the BigCommerce order number; note it is not `bc_order_id`), `pricelist_id` / `pricelist_id__display`, `x_received_via`, `date_order` (the confirmation date for confirmed orders), `state`.

## Modes

| Mode | When | What it does |
|---|---|---|
| `incremental` | hourly (default) | Reads records whose `write_date` is at or after the newest one already loaded, minus 60 minutes, plus **every line of a changed order or invoice**. Updates or inserts them by `id` with a MERGE. Then deletes lines of those changed parents that no longer exist in Odoo. A table that doesn't exist yet gets a full load instead, and so do line tables whose parent was fully reloaded in the same run. |
| `full` | manual | Re-reads everything and replaces the table. |
| `sweep` | weekly | Lists all current ids per model and deletes rows whose id no longer exists (records hard-deleted in Odoo). **Safety stop:** it refuses to delete more than 5% of a table, or more than 10 rows if the table is small, so an Odoo access problem can't wipe a table. |

Why lines are re-read through their parent: editing an order in Odoo can delete or rewrite lines without changing each line's own `write_date`.

Other behaviour:
- New fields added in Odoo appear as new nullable columns on the next run.
- Each model runs independently. If one fails, the others still run, a line model is skipped when its parent failed, and the job exits with an error, which triggers the alert.
- Odoo calls retry with backoff on timeouts and on HTTP 429/5xx responses.

## Under the hood

For each model, a run:

1. calls `fields_get` and builds the column list and BigQuery schema
2. searches for the ids to read, then reads them 500 at a time
3. writes them in chunks to a temporary `_stage_<table>`, which expires after 2 days
4. replaces (full) or MERGEs (incremental) into the real table, then runs the line delete
5. appends a row to `_load_log`

The first full load took about 22 minutes. The two line tables took longest (5 and 7 minutes).

## Settings (environment)

| Variable | Value |
|---|---|
| `ODOO_URL` | https://fabspeed.odoo.com |
| `ODOO_DB` | fabspeed-odoo1-master-796464 |
| `ODOO_LOGIN` | kabeer@llamacapital.partners |
| `ODOO_API_KEY` | from Secret Manager `odoo-api-key:latest` |
| `BQ_PROJECT` | fabspeed-dw-prod |
| `BQ_DATASET` | raw_odoo |

The job resources are 1 CPU, 2 GiB memory and 1 retry. The task timeout is 8 hours for `odoo-ingest` and 2 hours for the sweep. All of these are set in `deploy.sh`.

## Adding another Odoo model

1. Add a `ModelSpec` to `MODELS` in `config.py`. Put it after its parent, and set `parent_model` / `parent_field` if it is a line model.
2. Add a test if the model needs special filtering.
3. Run `bash deploy.sh deploy`. The next hourly run sees the new table doesn't exist yet and loads it in full.

Helpdesk (`helpdesk.team`, `helpdesk.stage`, `helpdesk.ticket`) added 2026-12-21.

Planned next: `mrp.production`, `stock.picking`.

## Helpdesk views

- `staging.stg_odoo__helpdesk_tickets` (`models/staging/stg_odoo__helpdesk_tickets.sql`): one row per ticket with
  status (Open / Closed / Archived from the stage's `fold` flag and `active`), days open, SLA and response times,
  customer (via `stg_odoo__partners`), sales order (`sale_order_id`, else the Studio "Sales Order" field) and
  product (`product_id`, else the Studio "SKU" field). Holds customer email, phone and the ticket text: engineers only.
- `marts.fct_helpdesk_tickets` (`models/marts/fct_helpdesk_tickets.sql`): the same rows without contact details,
  subject or description. A view, so the hourly `build_marts` scheduled query needs no change.

Things to know:
- `days_open` is null for 3,022 archived 2020-era tickets that have no close or stage-change date.
- `first_response_hours` is near 0 for most tickets (median 0.0), most likely because Odoo counts the automatic
  acknowledgement email as the first response. Don't report it as a real response time.
- Only 9 tickets created in 2025 link to a sales order (vs 359-513 in other years).
- 251 tickets point at products that aren't in `stg_odoo__products`, mostly placeholder SKUs
  (`001-0000-001-00`, `NO DATA REQUIRED`).
- `tag_ids` are Odoo tag ids only; tag names are not loaded (not needed for reporting).
