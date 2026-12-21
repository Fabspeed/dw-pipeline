# Reputation ingest

Read-only Cloud Run job that copies review and reputation data into BigQuery once a day (07:43 Eastern).
It only sends GET requests. Details, table descriptions and setup steps: [docs/reputation.md](../../docs/reputation.md).

| Source | Tables |
|---|---|
| Google Business Profile reviews, full history, via the Windsor.ai Connectors API | `raw_reputation.google_reviews`, `google_location_daily` |
| REVIEWS.io (store `fabspeed.com`) | `raw_reviewsio.reviews`, `stats_daily` |
| Reputation monitor state files in Drive | `raw_reputation.platform_scores` |

Review tables hold one full copy per day (partition `snapshot_date`); a same-day re-run replaces that day.
A snapshot more than 20% smaller than the previous one is refused. Each source loads independently;
`raw_reputation._load_log` records every run.

Keys live in Secret Manager (`windsor-api-key`, `reviewsio-api-key`), added by hand in the console;
they are never stored in this repo or passed on a command line.

Tests: `python -m pytest -q tests`
