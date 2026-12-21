-- One row per day with the headline score of each review platform, for BI and Claude.
-- Values are as the monitor last knew them that day; *_read_days says how old the read was
-- (0 = read that day). A NULL means the platform was not tracked yet on that date.
-- stale_platforms lists platforms whose value is a stale cached copy or more than 14 days old.
-- No reviewer names here, so analysts may read it (unlike raw_reputation).
CREATE OR REPLACE VIEW marts.reputation_daily
OPTIONS (description = 'Daily review-platform scores (Google, Yelp, BBB, Trustpilot, Facebook, eBay, Glassdoor, Indeed, RevDex) with read freshness. Built by models/reputation/02_reputation_daily.sql.') AS
WITH s AS (SELECT * FROM staging.stg_reputation__platform_scores)
SELECT
  snapshot_date AS date,
  MAX(IF(platform = 'google' AND metric = 'rating', value_num, NULL)) AS google_rating,
  MAX(IF(platform = 'google' AND metric = 'review_count', value_num, NULL)) AS google_reviews,
  MAX(IF(platform = 'google' AND metric = 'unreplied_count', value_num, NULL)) AS google_unreplied_90d,
  MAX(IF(platform = 'google' AND metric = 'unreplied_one_star', value_num, NULL)) AS google_unreplied_1star_90d,
  MAX(IF(platform = 'yelp' AND metric = 'rating', value_num, NULL)) AS yelp_rating,
  MAX(IF(platform = 'yelp' AND metric = 'review_count', value_num, NULL)) AS yelp_reviews,
  MAX(IF(platform = 'yelp' AND metric = 'not_recommended_count', value_num, NULL)) AS yelp_not_recommended,
  MAX(IF(platform = 'yelp' AND metric = 'rating', days_since_read, NULL)) AS yelp_read_days,
  MAX(IF(platform = 'bbb' AND metric = 'letter_rating', value_text, NULL)) AS bbb_grade,
  MAX(IF(platform = 'bbb' AND metric = 'complaints_3y', value_num, NULL)) AS bbb_complaints_3y,
  MAX(IF(platform = 'bbb' AND metric = 'letter_rating', days_since_read, NULL)) AS bbb_read_days,
  MAX(IF(platform = 'trustpilot' AND metric = 'rating', value_num, NULL)) AS trustpilot_rating,
  MAX(IF(platform = 'trustpilot' AND metric = 'review_count', value_num, NULL)) AS trustpilot_reviews,
  MAX(IF(platform = 'trustpilot' AND metric = 'rating', days_since_read, NULL)) AS trustpilot_read_days,
  MAX(IF(platform = 'facebook' AND metric = 'recommend_pct', value_num, NULL)) AS facebook_recommend_pct,
  MAX(IF(platform = 'facebook' AND metric = 'review_count', value_num, NULL)) AS facebook_reviews,
  MAX(IF(platform = 'facebook' AND metric = 'followers', value_num, NULL)) AS facebook_followers,
  MAX(IF(platform = 'instagram' AND metric = 'followers', value_num, NULL)) AS instagram_followers,
  MAX(IF(platform = 'youtube_owned' AND metric = 'subscribers', value_num, NULL)) AS youtube_subscribers,
  MAX(IF(platform = 'ebay' AND metric = 'positive_pct', value_num, NULL)) AS ebay_positive_pct,
  MAX(IF(platform = 'ebay' AND metric = 'items_sold', value_num, NULL)) AS ebay_items_sold,
  MAX(IF(platform = 'glassdoor' AND metric = 'rating', value_num, NULL)) AS glassdoor_rating,
  MAX(IF(platform = 'indeed' AND metric = 'rating', value_num, NULL)) AS indeed_rating,
  MAX(IF(platform = 'revdex' AND metric = 'review_count', value_num, NULL)) AS revdex_reviews,
  ARRAY_AGG(DISTINCT IF(read_status = 'stale_copy' OR days_since_read > 14, platform, NULL) IGNORE NULLS) AS stale_platforms
FROM s
GROUP BY snapshot_date;
