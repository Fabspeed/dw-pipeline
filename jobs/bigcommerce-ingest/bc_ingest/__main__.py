"""Copy the BigCommerce catalog into BigQuery (raw_bigcommerce). Full refresh each run.

Environment: BC_STORE_HASH, BC_ACCESS_TOKEN (from Secret Manager), BQ_PROJECT, BQ_DATASET.
The catalog is small (a few thousand products), so every run reads it all and replaces the
tables. A run that would shrink the products table by more than MAX_DROP_SHARE stops instead,
so an API scope or store problem can't silently empty the warehouse copy.
"""

from __future__ import annotations

import logging
import os
import sys
import uuid
from datetime import datetime, timedelta, timezone

from google.api_core.exceptions import NotFound
from google.cloud import bigquery

from .client import BigCommerceClient
from .extract import (
    ALL_TABLES, BRANDS, CATEGORIES, PRODUCTS, flatten_brands, flatten_categories, flatten_products,
)

log = logging.getLogger("bc_ingest")
MAX_DROP_SHARE = 0.20
LOAD_LOG_SCHEMA = [
    bigquery.SchemaField(n, t) for n, t in [
        ("run_id", "STRING"), ("table_name", "STRING"), ("started_at", "TIMESTAMP"),
        ("finished_at", "TIMESTAMP"), ("rows_loaded", "INT64"), ("status", "STRING"), ("error", "STRING"),
    ]
]


def env(name: str, default: str | None = None) -> str:
    v = os.environ.get(name, default)
    if not v:
        raise SystemExit(f"Missing environment variable {name}")
    return v


class Warehouse:
    def __init__(self, project: str, dataset: str):
        self.client = bigquery.Client(project=project)
        self.prefix = f"{project}.{dataset}"
        self.location = self.client.get_dataset(self.prefix).location

    def count(self, table: str) -> int:
        try:
            return self.client.get_table(f"{self.prefix}.{table}").num_rows or 0
        except NotFound:
            return 0

    def load(self, table: str, schema: list, rows: list[dict], *, replace: bool, expires: bool = False) -> None:
        ref = f"{self.prefix}.{table}"
        if replace:
            self.client.delete_table(ref, not_found_ok=True)
        t = bigquery.Table(ref, schema=schema)
        if expires:
            t.expires = datetime.now(timezone.utc) + timedelta(days=2)
        self.client.create_table(t, exists_ok=True)
        if rows:
            self.client.load_table_from_json(
                rows, ref, location=self.location,
                job_config=bigquery.LoadJobConfig(
                    schema=schema, source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
                    write_disposition=bigquery.WriteDisposition.WRITE_APPEND,
                ),
            ).result()

    def swap_in(self, table: str) -> None:
        """Replace the live table with its stage copy in one statement, so readers never see it half-loaded."""
        self.client.query(
            f"CREATE OR REPLACE TABLE `{self.prefix}.{table}` AS SELECT * FROM `{self.prefix}._stage_{table}`",
            location=self.location,
        ).result()
        self.client.delete_table(f"{self.prefix}._stage_{table}", not_found_ok=True)


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s: %(message)s", stream=sys.stdout)
    bc = BigCommerceClient(env("BC_STORE_HASH"), env("BC_ACCESS_TOKEN"))
    wh = Warehouse(env("BQ_PROJECT"), env("BQ_DATASET", "raw_bigcommerce"))
    run_id, started = uuid.uuid4().hex, datetime.now(timezone.utc)
    loaded_at = started.isoformat()

    rows = flatten_products(bc.products(), loaded_at)
    rows[CATEGORIES.name] = flatten_categories(bc.categories(), loaded_at)
    rows[BRANDS.name] = flatten_brands(bc.brands(), loaded_at)

    before, after = wh.count(PRODUCTS.name), len(rows[PRODUCTS.name])
    if before and after < before * (1 - MAX_DROP_SHARE):
        log.error("products would drop from %s to %s rows; refusing to replace. Check the API account.", before, after)
        return 1

    log_rows = []
    for t in ALL_TABLES:
        wh.load(f"_stage_{t.name}", t.schema, rows[t.name], replace=True, expires=True)
    for t in ALL_TABLES:
        wh.swap_in(t.name)
        log.info("%s: %s rows", t.name, len(rows[t.name]))
        log_rows.append({
            "run_id": run_id, "table_name": t.name, "started_at": loaded_at,
            "finished_at": datetime.now(timezone.utc).isoformat(), "rows_loaded": len(rows[t.name]),
            "status": "ok", "error": None,
        })
    wh.load("_load_log", LOAD_LOG_SCHEMA, log_rows, replace=False)
    return 0


if __name__ == "__main__":
    sys.exit(main())
