"""Daily copy of Fabspeed's review and reputation data into BigQuery.

Sources, each loaded independently (one failing does not stop the others; the run exits non-zero
if any failed, which fires the alert policy):
  google      Google Business Profile reviews, full history, via the Windsor.ai Connectors API
              -> raw_reputation.google_reviews, raw_reputation.google_location_daily
  reviewsio   REVIEWS.io product, company and third-party reviews + stats
              -> raw_reviewsio.reviews, raw_reviewsio.stats_daily
  monitor     platform scores (Yelp, BBB, Facebook, ...) from the reputation monitor's state files
              in Google Drive -> raw_reputation.platform_scores

The review tables keep one full copy per day (partition = snapshot_date). Re-running on the same day
replaces that day's partition, so runs are idempotent. A source whose row count falls by more than
MAX_DROP_SHARE against the previous snapshot is refused rather than loaded.

Environment: BQ_PROJECT, BQ_DATASET_GOOGLE (raw_reputation), BQ_DATASET_REVIEWSIO (raw_reviewsio),
WINDSOR_API_KEY, GBP_LOCATION_ID, REVIEWSIO_STORE, REVIEWSIO_API_KEY, MONITOR_FOLDER_ID,
MONITOR_LOAD_FROM (first snapshot date to take from Drive; earlier dates came from the backfill),
SOURCES (optional, comma-separated subset of google,reviewsio,monitor).
"""

from __future__ import annotations

import logging
import os
import sys
import uuid
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from google.cloud import bigquery

from . import extract as X
from .clients import REVIEWSIO_TYPES, ReviewsIoClient, WindsorClient
from .monitor_state import PLATFORM_SCORES_SCHEMA, DriveStateReader, rows_from_state

log = logging.getLogger("rep_ingest")
MAX_DROP_SHARE = 0.20
LOAD_LOG_SCHEMA = [
    bigquery.SchemaField(n, t) for n, t in [
        ("run_id", "STRING"), ("source", "STRING"), ("table_name", "STRING"), ("snapshot_date", "DATE"),
        ("started_at", "TIMESTAMP"), ("finished_at", "TIMESTAMP"), ("rows_loaded", "INT64"),
        ("status", "STRING"), ("error", "STRING"),
    ]
]


def env(name: str, default: str | None = None) -> str:
    v = os.environ.get(name, default)
    if not v:
        raise SystemExit(f"Missing environment variable {name}")
    return v


class Warehouse:
    def __init__(self, project: str):
        self.project = project
        self.client = bigquery.Client(project=project)

    def ref(self, dataset: str, table: str) -> str:
        return f"{self.project}.{dataset}.{table}"

    def ensure(self, ref: str, schema: list, partition: str | None = "snapshot_date") -> None:
        t = bigquery.Table(ref, schema=schema)
        if partition:
            t.time_partitioning = bigquery.TimePartitioning(field=partition)
        self.client.create_table(t, exists_ok=True)

    def previous_count(self, ref: str, snapshot_date: str) -> int:
        q = (f"SELECT COUNT(*) n FROM `{ref}` WHERE snapshot_date = "
             f"(SELECT MAX(snapshot_date) FROM `{ref}` WHERE snapshot_date < @d)")
        job = self.client.query(q, job_config=bigquery.QueryJobConfig(
            query_parameters=[bigquery.ScalarQueryParameter("d", "DATE", snapshot_date)]))
        return next(iter(job.result())).n

    def replace_partition(self, ref: str, schema: list, rows: list[dict], snapshot_date: str) -> None:
        """Load rows into one day's partition, replacing whatever that day held."""
        self.ensure(ref, schema)
        target = f"{ref}${snapshot_date.replace('-', '')}"
        self.client.load_table_from_json(rows, target, job_config=bigquery.LoadJobConfig(
            schema=schema, source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
            write_disposition=bigquery.WriteDisposition.WRITE_TRUNCATE,
        )).result()

    def append(self, ref: str, schema: list, rows: list[dict], partition: str | None = "snapshot_date") -> None:
        self.ensure(ref, schema, partition)
        if rows:
            self.client.load_table_from_json(rows, ref, job_config=bigquery.LoadJobConfig(
                schema=schema, source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
                write_disposition=bigquery.WriteDisposition.WRITE_APPEND,
            )).result()

    def loaded_run_ids(self, ref: str) -> set[str]:
        self.ensure(ref, PLATFORM_SCORES_SCHEMA)
        return {r.run_id for r in self.client.query(f"SELECT DISTINCT run_id FROM `{ref}`").result()}


def guarded_snapshot(wh: Warehouse, ref: str, table: X.Table, rows: list[dict], snapshot_date: str) -> int:
    if not rows:
        raise RuntimeError(f"{table.name}: source returned no rows; refusing to write an empty snapshot")
    wh.ensure(ref, table.schema)
    before = wh.previous_count(ref, snapshot_date)
    if before and len(rows) < before * (1 - MAX_DROP_SHARE):
        raise RuntimeError(f"{table.name}: {len(rows)} rows vs {before} in the previous snapshot; refusing. "
                           "Check the source account before loading.")
    wh.replace_partition(ref, table.schema, rows, snapshot_date)
    return len(rows)


def load_google(wh: Warehouse, snapshot_date: str, loaded_at: str) -> dict[str, int]:
    raw = WindsorClient(env("WINDSOR_API_KEY")).google_reviews(env("GBP_LOCATION_ID"), snapshot_date)
    reviews, location = X.google_rows(raw, snapshot_date, loaded_at)
    ds = env("BQ_DATASET_GOOGLE", "raw_reputation")
    return {
        X.GOOGLE_REVIEWS.name: guarded_snapshot(wh, wh.ref(ds, X.GOOGLE_REVIEWS.name), X.GOOGLE_REVIEWS, reviews, snapshot_date),
        X.GOOGLE_LOCATION_DAILY.name: guarded_snapshot(
            wh, wh.ref(ds, X.GOOGLE_LOCATION_DAILY.name), X.GOOGLE_LOCATION_DAILY, location, snapshot_date),
    }


def load_reviewsio(wh: Warehouse, snapshot_date: str, loaded_at: str) -> dict[str, int]:
    client = ReviewsIoClient(env("REVIEWSIO_STORE"), env("REVIEWSIO_API_KEY"))
    items = [(t, r) for t in REVIEWSIO_TYPES for r in client.reviews(t)]
    reviews = X.reviewsio_rows(items, snapshot_date, loaded_at)
    stats = X.reviewsio_stats_rows(client.stats(), snapshot_date, loaded_at)
    ds = env("BQ_DATASET_REVIEWSIO", "raw_reviewsio")
    return {
        X.REVIEWSIO_REVIEWS.name: guarded_snapshot(wh, wh.ref(ds, X.REVIEWSIO_REVIEWS.name), X.REVIEWSIO_REVIEWS, reviews, snapshot_date),
        X.REVIEWSIO_STATS.name: guarded_snapshot(wh, wh.ref(ds, X.REVIEWSIO_STATS.name), X.REVIEWSIO_STATS, stats, snapshot_date),
    }


def load_monitor(wh: Warehouse, snapshot_date: str, loaded_at: str) -> dict[str, int]:
    ref = wh.ref(env("BQ_DATASET_GOOGLE", "raw_reputation"), "platform_scores")
    load_from = env("MONITOR_LOAD_FROM", "2026-12-22")
    done = wh.loaded_run_ids(ref)
    reader = DriveStateReader(env("MONITOR_FOLDER_ID"))
    rows = []
    for f in sorted(reader.list_state_files(modified_since=load_from), key=lambda f: f["modifiedTime"]):
        state = reader.read(f["id"])
        new = rows_from_state(state, f["name"], loaded_at)
        if new and new[0]["snapshot_date"] >= load_from and new[0]["run_id"] not in done:
            rows += new
            done.add(new[0]["run_id"])
    wh.append(ref, PLATFORM_SCORES_SCHEMA, rows)
    return {"platform_scores": len(rows)}


SOURCES = {"google": load_google, "reviewsio": load_reviewsio, "monitor": load_monitor}


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s: %(message)s", stream=sys.stdout)
    wh = Warehouse(env("BQ_PROJECT"))
    run_id = uuid.uuid4().hex
    snapshot_date = datetime.now(ZoneInfo("America/New_York")).date().isoformat()
    wanted = [s.strip() for s in os.environ.get("SOURCES", ",".join(SOURCES)).split(",") if s.strip()]
    log_rows, failed = [], []
    for source in wanted:
        started = datetime.now(timezone.utc)
        loaded_at = started.isoformat()
        try:
            counts = SOURCES[source](wh, snapshot_date, loaded_at)
            for table, n in counts.items():
                log.info("%s.%s: %s rows", source, table, n)
                log_rows.append({"run_id": run_id, "source": source, "table_name": table, "snapshot_date": snapshot_date,
                                 "started_at": loaded_at, "finished_at": datetime.now(timezone.utc).isoformat(),
                                 "rows_loaded": n, "status": "ok", "error": None})
        except Exception as e:  # noqa: BLE001 - one source must not stop the others
            log.error("%s failed: %s", source, e)
            failed.append(source)
            log_rows.append({"run_id": run_id, "source": source, "table_name": None, "snapshot_date": snapshot_date,
                             "started_at": loaded_at, "finished_at": datetime.now(timezone.utc).isoformat(),
                             "rows_loaded": 0, "status": "error", "error": str(e)[:2000]})
    wh.append(wh.ref(env("BQ_DATASET_GOOGLE", "raw_reputation"), "_load_log"), LOAD_LOG_SCHEMA, log_rows,
              partition=None)
    if failed:
        log.error("sources failed: %s", ", ".join(failed))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
