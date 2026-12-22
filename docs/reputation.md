# Reviews and reputation (`raw_reputation`, `raw_reviewsio`)

Set up 2026-12-21. One Cloud Run job, `reputation-ingest` ([jobs/reputation-ingest](../jobs/reputation-ingest)),
runs daily at 07:43 Eastern and loads three sources independently. A failed source does not stop the
others; the run then exits with an error, which emails kabeer@fabspeed.com ("Reputation ingest job failed").

| Source | How it is read | Tables |
|---|---|---|
| Google Business Profile reviews | Windsor.ai Connectors API (`google_my_business`, location `14269931740920111309`), **every review since 2015** on every run | `raw_reputation.google_reviews`, `raw_reputation.google_location_daily` |
| REVIEWS.io (store `fabspeed.com`) | REVIEWS.io API `/reviews` (product, company and third-party reviews) and `/stats/all` | `raw_reviewsio.reviews`, `raw_reviewsio.stats_daily` |
| Yelp, BBB, Trustpilot, Facebook, Instagram, YouTube, eBay, Glassdoor, Indeed, RevDex, Google totals | The reputation monitor's state files in Drive (folder "Fabspeed Reputation Monitor"), one per monitor run | `raw_reputation.platform_scores` |

Run log: `raw_reputation._load_log` (one row per source and table per run).

## Why it works this way

- **Google reviews are re-read in full each day.** Windsor picks review rows by creation date, and
  reviews change long after they are written: 1★ reviews edited to 5★ after a dispute is settled,
  owner replies added weeks later, reviews deleted. A rolling window would never see those changes.
  The full history is about 400 reviews, so the pull is small. Windsor's own scheduled BigQuery
  exports cannot do this (a run is capped at 30 days), hence the job.
- **Review tables keep one full copy per day** (partition `snapshot_date`). That is what makes edits,
  new replies and deletions visible: `staging.stg_google__reviews` derives `stars_first_seen`,
  `reply_first_seen` and `removed_on` from it. About 150K Google rows a year.
- **Other platforms have no API.** Only the monitor reads them (web fetches and a browser on Kabeer's
  computer). The job loads each new state file the monitor writes; the monitor itself was not changed.
- **A drop guard** refuses a snapshot that has 20% fewer rows than the previous one (for example if
  the Google account is disconnected in Windsor), instead of loading it.

## `platform_scores`: trust the value only as far as `read_status`

| read_status | Meaning |
|---|---|
| `fresh` | read on that day |
| `carried` | not re-read that day; the value is from `last_read_date` |
| `stale_copy` | the site returned an old cached page; value from `last_read_date` (BBB, Trustpilot and eBay from the cloud run, since Dec 2026) |
| `unverified` | cloud read of BBB / eBay / Trustpilot before 2026-12-05 dated that day, which may have been a cached copy (the monitor only started detecting cached pages that day) |
| `unknown` | backfilled row with no read date recorded (the first week of September) |

History from 2026-08-31 to 2026-12-21 was backfilled from the 134 state files in Drive (rows with
`source_file = 'backfill:monitor-state-files'`, keeping the last run of each day). From 2026-12-22 the
job loads every run (`MONITOR_LOAD_FROM`), so a day can have a cloud and a deep row; the staging view
keeps the last one.

## Reporting

- `marts.reputation_daily` (view): one row per day, headline score per platform, `*_read_days` and
  `stale_platforms`. No reviewer names, so analysts can read it.
- `staging.stg_reputation__platform_scores`: the long form behind it.
- `staging.stg_google__reviews`, `staging.stg_reviewsio__reviews`: one row per review. Create them
  after the job's first run (`models/reputation/03_*.sql`, `04_*.sql`); they need the raw tables.

`raw_reputation` and `raw_reviewsio` hold reviewer names and review text: engineers only, like the
other `raw_*` datasets.

## Setup (once, from Cloud Shell)

```bash
cd jobs/reputation-ingest
bash deploy.sh setup      # datasets, sa-reputation-ingest, grants, empty secrets, Drive API
```

Then, by hand:

1. Secret Manager → `windsor-api-key` → New version → the Windsor.ai API key (Windsor → Account).
2. Secret Manager → `reviewsio-api-key` → New version → the REVIEWS.io API key
   (dash.reviews.io → Integrations → API). The REVIEWS.io API needs the Plus package.
3. Google Drive → folder "Fabspeed Reputation Monitor" → Share → `sa-reputation-ingest@fabspeed-dw-prod.iam.gserviceaccount.com`, **Viewer**.

```bash
bash deploy.sh deploy
gcloud run jobs execute reputation-ingest --region=us-east4 --wait
bash deploy.sh schedule
bash deploy.sh alert
```

Check `raw_reputation._load_log`: three sources, status `ok`. Then create the two staging views above.

## When the alert email arrives

```sql
SELECT * FROM raw_reputation._load_log WHERE status = 'error' ORDER BY started_at DESC LIMIT 10
```

| Error contains | Meaning | Fix |
|---|---|---|
| `windsor-api-key` / HTTP 401 | Windsor key rotated or Google account disconnected in Windsor | new secret version, or reconnect Google Business Profile in Windsor |
| `refusing` with row counts | the source returned far fewer reviews than yesterday | check the account in Windsor / REVIEWS.io before re-running |
| `reviewsio-api-key` | REVIEWS.io key revoked, or the plan lost API access | new key / check the plan |
| Drive `403` or `File not found` | the monitor folder is no longer shared with the service account | share it again (Viewer) |

Re-run one source by hand:
`gcloud run jobs execute reputation-ingest --region=us-east4 --update-env-vars=SOURCES=google --wait`
(the override applies to that execution only). Re-running on the same day replaces that day's snapshot.
