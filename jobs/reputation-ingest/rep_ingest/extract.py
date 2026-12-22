"""Turn API responses into BigQuery rows. Raw tables keep the source's own field names and values;
typing, renaming and time-zone conversion belong in staging. Every row carries the snapshot date of
the run, so each table holds one full copy of the source per day (see README)."""

from __future__ import annotations

from dataclasses import dataclass

from google.cloud import bigquery

S = bigquery.SchemaField


@dataclass(frozen=True)
class Table:
    dataset_env: str  # env var naming the dataset this table lives in
    name: str
    schema: list
    key: str | None = None  # column that must be filled on every row


SNAPSHOT = [S("snapshot_date", "DATE", mode="REQUIRED"), S("loaded_at", "TIMESTAMP", mode="REQUIRED")]

GOOGLE_REVIEWS = Table("BQ_DATASET_GOOGLE", "google_reviews", SNAPSHOT + [
    S("account_id", "STRING"), S("review_id", "STRING", mode="REQUIRED"),
    S("review_create_time", "TIMESTAMP"), S("review_update_time", "TIMESTAMP"),
    S("review_star_rating", "STRING"), S("review_reviewer", "STRING"), S("review_comment", "STRING"),
    S("review_reply_comment", "STRING"), S("review_reply_update_time", "TIMESTAMP"),
    S("review_media_urls", "STRING"),
], key="review_id")

GOOGLE_LOCATION_DAILY = Table("BQ_DATASET_GOOGLE", "google_location_daily", SNAPSHOT + [
    S("account_id", "STRING"), S("review_total_count", "INT64"), S("review_average_rating_total", "FLOAT64"),
    S("reviews_returned", "INT64"),
])

REVIEWSIO_REVIEWS = Table("BQ_DATASET_REVIEWSIO", "reviews", SNAPSHOT + [
    S("requested_type", "STRING"), S("id", "STRING", mode="REQUIRED"), S("type", "STRING"),
    S("type_label", "STRING"), S("source", "STRING"), S("rating", "FLOAT64"), S("title", "STRING"),
    S("comments", "STRING"), S("date_created", "STRING"), S("order_id", "STRING"), S("sku", "STRING"),
    S("helpful_count", "INT64"), S("author", "JSON"), S("replies", "JSON"), S("tags", "JSON"),
    S("attributes", "JSON"), S("photo_count", "INT64"), S("video_count", "INT64"),
    S("payload", "JSON"),
], key="id")

REVIEWSIO_STATS = Table("BQ_DATASET_REVIEWSIO", "stats_daily", SNAPSHOT + [
    S("review_kind", "STRING"), S("average_rating", "FLOAT64"), S("total_reviews", "INT64"),
])

ALL_TABLES = (GOOGLE_REVIEWS, GOOGLE_LOCATION_DAILY, REVIEWSIO_REVIEWS, REVIEWSIO_STATS)


def _num(v, cast=float):
    if v in (None, ""):
        return None
    try:
        return cast(float(v))
    except (TypeError, ValueError):
        return None


def _text(v):
    return None if v in (None, "") else str(v)


def _json(v):
    # JSON columns take the value itself; the client serializes it on load.
    return None if v in (None, "", [], {}) else v


def google_rows(rows: list[dict], snapshot_date: str, loaded_at: str) -> tuple[list[dict], list[dict]]:
    """Review rows plus one location row. Windsor repeats the location totals on every review row."""
    stamp = {"snapshot_date": snapshot_date, "loaded_at": loaded_at}
    reviews, seen = [], set()
    for r in rows:
        rid = r.get("review_id")
        if not rid or rid in seen:
            continue
        seen.add(rid)
        reviews.append({
            **stamp,
            "account_id": _text(r.get("account_id")),
            "review_id": rid,
            "review_create_time": _text(r.get("review_create_time")),
            "review_update_time": _text(r.get("review_update_time")),
            "review_star_rating": _text(r.get("review_star_rating")),
            "review_reviewer": _text(r.get("review_reviewer")),
            "review_comment": _text(r.get("review_comment")),
            "review_reply_comment": _text(r.get("review_reply_comment")),
            "review_reply_update_time": _text(r.get("review_reply_update_time")),
            "review_media_urls": _text(r.get("review_media_urls")),
        })
    first = rows[0] if rows else {}
    location = [{
        **stamp,
        "account_id": _text(first.get("account_id")),
        "review_total_count": _num(first.get("review_total_count"), int),
        "review_average_rating_total": _num(first.get("review_average_rating_total")),
        "reviews_returned": len(reviews),
    }] if rows else []
    return reviews, location


def reviewsio_rows(items: list[tuple[str, dict]], snapshot_date: str, loaded_at: str) -> list[dict]:
    stamp = {"snapshot_date": snapshot_date, "loaded_at": loaded_at}
    out, seen = [], set()
    for requested_type, r in items:
        rid = _text(r.get("id"))
        if not rid or (requested_type, rid) in seen:
            continue
        seen.add((requested_type, rid))
        out.append({
            **stamp,
            "requested_type": requested_type,
            "id": rid,
            "type": _text(r.get("type")),
            "type_label": _text(r.get("type_label")),
            "source": _text(r.get("source")),
            "rating": _num(r.get("rating")),
            "title": _text(r.get("title")),
            "comments": _text(r.get("comments")),
            "date_created": _text(r.get("date_created")),
            "order_id": _text(r.get("order_id")),
            "sku": _text(r.get("sku")),
            "helpful_count": _num(r.get("helpful_count"), int),
            "author": _json(r.get("author")),
            "replies": _json(r.get("replies")),
            "tags": _json(r.get("tags")),
            "attributes": _json(r.get("attributes")),
            "photo_count": len(r.get("photos") or []),
            "video_count": len(r.get("videos") or []),
            "payload": r,
        })
    return out


def reviewsio_stats_rows(body: dict, snapshot_date: str, loaded_at: str) -> list[dict]:
    out = []
    for key, kind in (("product_review_stats", "product"), ("company_review_stats", "company"),
                      ("third_party_review_stats", "third_party")):
        s = body.get(key) or {}
        out.append({
            "snapshot_date": snapshot_date, "loaded_at": loaded_at, "review_kind": kind,
            "average_rating": _num(s.get("average_rating")), "total_reviews": _num(s.get("total_reviews"), int),
        })
    return out
