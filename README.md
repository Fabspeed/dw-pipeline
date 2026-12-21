# Fabspeed data pipeline

Loads Fabspeed's business data into BigQuery (`fabspeed-dw-prod`) so it can be reported on in a BI tool or by Claude.

**Current state:** raw data from Odoo, Google Ads, Meta Ads and CallRail lands in BigQuery on a schedule. The `staging` and `marts` layers (cleaned tables and business metrics) are not built yet. They wait on the metric definitions being confirmed.

## How data flows

```mermaid
flowchart LR
  subgraph Sources
    ODOO[Odoo 17<br/>fabspeed.odoo.com]
    GADS[Google Ads]
    META[Meta Ads]
    CR[CallRail]
    GA4[GA4]
  end

  subgraph GCP["Google Cloud: fabspeed-dw-prod"]
    JOB[Cloud Run job<br/>odoo-ingest<br/>hourly]
    SWEEP[Cloud Run job<br/>odoo-ingest-sweep<br/>weekly]
    SCHED[Cloud Scheduler]
    SM[Secret Manager<br/>odoo-api-key]
    subgraph BQ[BigQuery]
      RO[(raw_odoo)]
      RA[(raw_ads)]
      GA[(analytics_294268184<br/>planned)]
      ST[(staging, marts<br/>planned)]
    end
  end

  WINDSOR[Windsor.ai<br/>scheduled exports]

  SCHED --> JOB
  SCHED --> SWEEP
  SM --> JOB
  ODOO -- JSON-RPC --> JOB --> RO
  ODOO --> SWEEP --> RO
  GADS --> WINDSOR
  META --> WINDSOR
  CR --> WINDSOR
  WINDSOR --> RA
  GA4 -. native daily export .-> GA
  RO --> ST
  RA --> ST
  GA --> ST
```

## What runs, and when

All times are US Eastern unless noted.

| What | Where | Schedule | Writes to |
|---|---|---|---|
| `odoo-ingest`: changed Odoo records | Cloud Run job, us-east4 | Every hour at :07 | `raw_odoo.*` |
| `odoo-ingest-sweep`: removes records deleted in Odoo | Cloud Run job, us-east4 | Sundays 03:23 | `raw_odoo.*` |
| Google Ads campaign-daily export | Windsor.ai task 55675 | Daily 10:00 UTC | `raw_ads.google_ads_campaign_daily` |
| Meta Ads campaign-daily export | Windsor.ai task 55678 | Daily 10:00 UTC | `raw_ads.meta_ads_campaign_daily` |
| CallRail calls export | Windsor.ai task 55679 | Daily 10:00 UTC | `raw_ads.callrail_calls` |
| `reputation-ingest`: Google reviews, REVIEWS.io, monitor platform scores | Cloud Run job, us-east4 | Daily 07:43 | `raw_reputation.*`, `raw_reviewsio.*` ([docs](docs/reputation.md)) |

Failures in either Odoo job email kabeer@fabspeed.com through the Cloud Monitoring alert policy **"Odoo ingest job failed"**. Windsor task status (OK, failed, backfill running) is shown in the Windsor dashboard under Destinations → BigQuery.

## Repository layout

```
jobs/odoo-ingest/        Odoo → raw_odoo extractor (Python, Cloud Run job)
  odoo_ingest/           the package (client, schema mapping, BigQuery writes, sync logic)
  tests/                 unit tests against a fake Odoo and a fake warehouse
  deploy.sh              setup / deploy / schedule commands for Google Cloud
  Dockerfile
jobs/reputation-ingest/  Google reviews (via Windsor API), REVIEWS.io and monitor scores -> BigQuery (Cloud Run job)
models/reputation/       staging views and marts.reputation_daily
ops/monitoring/          Cloud Monitoring alert policies (JSON)
ops/checks/              SQL spot checks to run after loads or changes
docs/
  architecture.md        projects, datasets, service accounts, permissions
  odoo-ingest.md         how the Odoo job works and what it loads
  windsor-ads.md         Windsor export tasks: fields, settings, decisions
  reputation.md          reviews and reputation scores: sources, tables, read_status, setup
  runbook.md             day-to-day operations and fixing failures
```

## Quick start

Run the Odoo extractor's tests:

```bash
cd jobs/odoo-ingest
pip install -r requirements.txt pytest
python -m pytest -q
```

Deploy or change the Odoo jobs from Cloud Shell, signed in as a Fabspeed Google account with Owner on `fabspeed-dw-prod`:

```bash
cd jobs/odoo-ingest
bash deploy.sh setup      # once: APIs, service account, BigQuery grant, empty secret
bash deploy.sh deploy     # build the image and update both Cloud Run jobs
bash deploy.sh schedule   # create or update the Cloud Scheduler triggers
```

See [docs/runbook.md](docs/runbook.md) for re-running loads, rotating the Odoo key and handling failures.

## Rules for this repository

- **No secrets in git.** The Odoo API key lives only in Secret Manager (`odoo-api-key`). The Windsor service-account key was uploaded to Windsor and is not stored anywhere else.
- **Raw datasets are copies, not models.** Don't rename or reshape columns in `raw_*`. Do that in `staging`.
- **Times are UTC in raw tables.** Convert to `America/New_York` in staging.
