-- Apply after reputation-ingest has loaded REVIEWS.io at least once (it creates raw_reviewsio.reviews).
--
-- REVIEWS.io reviews as of the latest daily snapshot. requested_type is what the job asked the API
-- for: product_review (by SKU), store_review (company), store_third_party_review (reviews REVIEWS.io
-- syndicates from other sites, e.g. Google). date_created is the API's local text timestamp.
-- Contains reviewer names: staging only.
CREATE OR REPLACE VIEW staging.stg_reviewsio__reviews
OPTIONS (description = 'REVIEWS.io product, company and third-party reviews: latest snapshot, one row per review') AS
WITH latest AS (SELECT MAX(snapshot_date) AS d FROM raw_reviewsio.reviews)
SELECT
  r.requested_type AS review_kind,
  r.id AS review_id,
  r.type_label,
  r.source,
  r.rating,
  r.title,
  r.comments,
  SAFE.PARSE_DATETIME('%Y-%m-%d %H:%M:%S', r.date_created) AS created_at,
  r.order_id,
  NULLIF(r.sku, '') AS sku,
  JSON_VALUE(r.author, '$.name') AS reviewer,
  ARRAY_LENGTH(JSON_QUERY_ARRAY(r.replies)) > 0 AS has_reply,
  r.helpful_count,
  r.photo_count,
  r.video_count,
  r.snapshot_date
FROM raw_reviewsio.reviews r, latest
WHERE r.snapshot_date = latest.d;
