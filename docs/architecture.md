# Architecture

## Google Cloud

| Item | Value |
|---|---|
| Organization | fabspeed.com (from Google Workspace) |
| Project | `fabspeed-dw-prod` (a dev project `fabspeed-dw-dev` is planned) |
| BigQuery location | US multi-region. All datasets must stay in the same location to be joined. |
| Cloud Run / Scheduler region | `us-east4` |
| Container images | Artifact Registry repository `cloud-run-source-deploy` (us-east4), created by `gcloud run jobs deploy --source` |

The org was created after May 2024, so Google's secure-by-default organization policies apply. One exception was found: the **"Disable service account key creation"** policies (both the managed and the legacy version) are **inactive** on this project. That's why the Windsor key could be created. Consider enforcing them at the org level, with an exception for `fabspeed-dw-prod` only.

## Datasets

| Dataset | Contents | Loaded by |
|---|---|---|
| `raw_odoo` | Odoo models, one table each (see [odoo-ingest.md](odoo-ingest.md)) | `odoo-ingest` Cloud Run job |
| `raw_ads` | Google Ads, Meta Ads, CallRail (see [windsor-ads.md](windsor-ads.md)) | Windsor.ai |
| `analytics_294268184` | GA4 event export: daily only, no streaming, no user-data export | GA4 BigQuery link (planned) |
| `raw_reputation` | Google reviews (daily full copy), Google totals, platform scores from the reputation monitor (see [reputation.md](reputation.md)) | `reputation-ingest` Cloud Run job |
| `raw_reviewsio` | REVIEWS.io reviews (daily full copy) and stats | `reputation-ingest` Cloud Run job |
| `raw_quickbooks`, `raw_sheets` | — | planned |
| `staging` | cleaned, typed, Eastern-time views over raw | planned |
| `marts` | business metrics (orders, net sales, channel, AOV …) for BI and Claude | planned |

## Service accounts and permissions

Each loader can write only to its own raw dataset.

| Service account | Used by | Roles |
|---|---|---|
| `sa-odoo-ingest@fabspeed-dw-prod.iam.gserviceaccount.com` | both Odoo Cloud Run jobs; Cloud Scheduler uses it to start them | BigQuery Job User (project) · BigQuery Data Editor on `raw_odoo` only · Secret Accessor on `odoo-api-key` · Cloud Run Invoker on `odoo-ingest` and `odoo-ingest-sweep` |
| `sa-windsor-loader@fabspeed-dw-prod.iam.gserviceaccount.com` | Windsor.ai BigQuery destination (JSON key uploaded to Windsor) | BigQuery Job User (project) · BigQuery Data Editor on `raw_ads` and `raw_reputation` (granted 2026-12-21; no Windsor task writes there yet) |
| `sa-reputation-ingest@fabspeed-dw-prod.iam.gserviceaccount.com` | `reputation-ingest` Cloud Run job; Cloud Scheduler uses it to start the job | BigQuery Job User (project) · BigQuery Data Editor on `raw_reputation` and `raw_reviewsio` · Secret Accessor on `windsor-api-key`, `reviewsio-api-key` · Viewer on the Drive folder "Fabspeed Reputation Monitor" |

Dataset-level grants are made with SQL, for example:

```sql
GRANT `roles/bigquery.dataEditor`
ON SCHEMA `fabspeed-dw-prod.raw_odoo`
TO "serviceAccount:sa-odoo-ingest@fabspeed-dw-prod.iam.gserviceaccount.com";
```

People should get access through Workspace groups (`gcp-admins@`, `data-engineers@`, `data-analysts@`), not as individuals. Analysts get BigQuery Data Viewer on `marts` plus BigQuery Job User. Only engineers see `raw_*`, because `raw_odoo.res_partner` and `raw_ads.callrail_calls` contain customer names and phone numbers, and `raw_reputation` / `raw_reviewsio` contain reviewer names.

## Secrets

| Secret | Holds | Read by |
|---|---|---|
| `odoo-api-key` (Secret Manager) | API key of the Odoo user the job logs in as | `sa-odoo-ingest` (mounted into the job as `ODOO_API_KEY`) |
| `windsor-api-key` | Windsor.ai Connectors API key | `sa-reputation-ingest` |
| `reviewsio-api-key` | REVIEWS.io private API key (store `fabspeed.com`) | `sa-reputation-ingest` |

## Monitoring

- **Alert policy "Odoo ingest job failed"** ([ops/monitoring/odoo-ingest-alert-policy.json](../ops/monitoring/odoo-ingest-alert-policy.json)) fires on any ERROR log from `odoo-ingest` or `odoo-ingest-sweep`. It emails kabeer@fabspeed.com, at most once an hour, and auto-closes after 24 hours.
- **`raw_odoo._load_log`** has one row per model per run: mode, status, rows read and deleted, and the error text.
