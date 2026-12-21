-- Apply after reputation-ingest has run at least once (it creates raw_reputation.google_reviews).
--
-- Google reviews as of the latest daily snapshot, plus their history:
--   first_seen / last_seen   snapshot dates the review was present
--   removed_on               first snapshot it was missing from after last_seen (deleted by the
--                            reviewer or by Google); NULL while it is live
--   star_rating_first        rating the first time the warehouse saw it, to spot edits like 1 -> 5
-- Times are converted to America/New_York. Contains reviewer names: staging only, not for marts.
CREATE OR REPLACE VIEW staging.stg_google__reviews
OPTIONS (description = 'Google Business Profile reviews: latest state, first/last seen, removal date, rating changes') AS
WITH snaps AS (
  SELECT DISTINCT snapshot_date FROM raw_reputation.google_reviews
),
latest_snap AS (SELECT MAX(snapshot_date) AS d FROM snaps),
history AS (
  SELECT
    review_id,
    MIN(snapshot_date) AS first_seen,
    MAX(snapshot_date) AS last_seen,
    ARRAY_AGG(review_star_rating ORDER BY snapshot_date LIMIT 1)[OFFSET(0)] AS star_rating_first,
    MIN(IF(review_reply_comment IS NOT NULL, snapshot_date, NULL)) AS reply_first_seen
  FROM raw_reputation.google_reviews
  GROUP BY review_id
),
last_row AS (
  SELECT * FROM raw_reputation.google_reviews
  WHERE TRUE
  QUALIFY ROW_NUMBER() OVER (PARTITION BY review_id ORDER BY snapshot_date DESC) = 1
)
SELECT
  r.review_id,
  r.account_id AS location_id,
  r.review_reviewer AS reviewer,
  CASE r.review_star_rating WHEN 'ONE' THEN 1 WHEN 'TWO' THEN 2 WHEN 'THREE' THEN 3
       WHEN 'FOUR' THEN 4 WHEN 'FIVE' THEN 5 END AS stars,
  CASE h.star_rating_first WHEN 'ONE' THEN 1 WHEN 'TWO' THEN 2 WHEN 'THREE' THEN 3
       WHEN 'FOUR' THEN 4 WHEN 'FIVE' THEN 5 END AS stars_first_seen,
  r.review_comment AS comment,
  DATETIME(r.review_create_time, 'America/New_York') AS created_at_et,
  DATE(r.review_create_time, 'America/New_York') AS created_date,
  DATETIME(r.review_update_time, 'America/New_York') AS updated_at_et,
  r.review_update_time > TIMESTAMP_ADD(r.review_create_time, INTERVAL 1 HOUR) AS was_edited,
  r.review_reply_comment IS NOT NULL AS has_reply,
  r.review_reply_comment AS reply,
  DATETIME(r.review_reply_update_time, 'America/New_York') AS reply_updated_at_et,
  DATE_DIFF(DATE(r.review_reply_update_time, 'America/New_York'),
            DATE(r.review_create_time, 'America/New_York'), DAY) AS days_to_reply_update,
  h.first_seen,
  h.last_seen,
  h.reply_first_seen,
  IF(h.last_seen < l.d,
     (SELECT MIN(s.snapshot_date) FROM snaps s WHERE s.snapshot_date > h.last_seen), NULL) AS removed_on,
  h.last_seen = l.d AS is_live
FROM last_row r
JOIN history h USING (review_id)
CROSS JOIN latest_snap l;
