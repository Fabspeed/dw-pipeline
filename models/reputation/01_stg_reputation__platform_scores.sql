-- Platform scores, one row per day x platform x metric: the last monitor run of each day.
-- Source: raw_reputation.platform_scores (written by reputation-ingest from the monitor's Drive
-- state files; history before 2026-12-22 was backfilled from the same files).
-- read_status says how much to trust a value: fresh (read that day), carried (re-used from
-- last_read_date), stale_copy (the site returned an old cached page), unverified (backfilled cloud
-- read of BBB / eBay / Trustpilot that may have been cached), unknown (no read date recorded).
CREATE OR REPLACE VIEW staging.stg_reputation__platform_scores
OPTIONS (description = 'Reputation scores per day, platform and metric (last monitor run of the day), with read freshness') AS
SELECT
  snapshot_date,
  platform,
  metric,
  value_num,
  value_text,
  read_status,
  last_read_date,
  DATE_DIFF(snapshot_date, last_read_date, DAY) AS days_since_read,
  run_id,
  run_type
FROM raw_reputation.platform_scores
WHERE TRUE
QUALIFY ROW_NUMBER() OVER (PARTITION BY snapshot_date, platform, metric ORDER BY loaded_at DESC, run_id DESC) = 1;
