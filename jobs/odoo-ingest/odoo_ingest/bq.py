"""BigQuery side: staging loads, MERGE into raw tables, deletes and the load log."""

from __future__ import annotations

import logging
from datetime import datetime, timedelta, timezone

from google.api_core.exceptions import NotFound
from google.cloud import bigquery

log = logging.getLogger(__name__)

STAGE_PREFIX = "_stage_"
IDS_PREFIX = "_ids_"
LOAD_LOG_TABLE = "_load_log"
LOAD_CHUNK_ROWS = 20_000
# A weekly sweep refuses to delete more than this share of a table at once,
# so a permissions problem in Odoo can't silently wipe the raw tables.
MAX_SWEEP_DELETE_SHARE = 0.05

LOAD_LOG_SCHEMA = [
    bigquery.SchemaField("run_id", "STRING"),
    bigquery.SchemaField("mode", "STRING"),
    bigquery.SchemaField("model", "STRING"),
    bigquery.SchemaField("table_name", "STRING"),
    bigquery.SchemaField("started_at", "TIMESTAMP"),
    bigquery.SchemaField("finished_at", "TIMESTAMP"),
    bigquery.SchemaField("since", "TIMESTAMP"),
    bigquery.SchemaField("rows_read", "INT64"),
    bigquery.SchemaField("rows_deleted", "INT64"),
    bigquery.SchemaField("status", "STRING"),
    bigquery.SchemaField("error", "STRING"),
]


class Warehouse:
    def __init__(self, project: str, dataset: str, client: bigquery.Client | None = None):
        self.project = project
        self.dataset = dataset
        self.client = client or bigquery.Client(project=project)
        self.location = self.client.get_dataset(f"{project}.{dataset}").location

    def ref(self, table: str) -> str:
        return f"{self.project}.{self.dataset}.{table}"

    def q(self, table: str) -> str:
        return f"`{self.ref(table)}`"

    def _query(self, sql: str, params: list | None = None):
        job = self.client.query(
            sql,
            job_config=bigquery.QueryJobConfig(query_parameters=params or []),
            location=self.location,
        )
        return job.result()

    # -- reads ---------------------------------------------------------------

    def table_exists(self, table: str) -> bool:
        try:
            self.client.get_table(self.ref(table))
            return True
        except NotFound:
            return False

    def max_write_date(self, table: str) -> datetime | None:
        if not self.table_exists(table):
            return None
        rows = list(self._query(f"SELECT MAX(write_date) AS m FROM {self.q(table)}"))
        return rows[0]["m"] if rows else None

    def row_count(self, table: str) -> int:
        if not self.table_exists(table):
            return 0
        return self.client.get_table(self.ref(table)).num_rows or 0

    # -- staging -------------------------------------------------------------

    def create_empty(
        self, table: str, schema: list[bigquery.SchemaField], *, temporary: bool
    ) -> None:
        """(Re)create an empty table. Temporary (stage/id) tables expire after 2 days."""
        self.client.delete_table(self.ref(table), not_found_ok=True)
        t = bigquery.Table(self.ref(table), schema=schema)
        if temporary:
            t.expires = datetime.now(timezone.utc) + timedelta(days=2)
        self.client.create_table(t)

    def append_rows(
        self, table: str, rows: list[dict], schema: list[bigquery.SchemaField]
    ) -> None:
        """Append rows with load jobs (not streaming), so MERGE/DELETE can run right after."""
        for start in range(0, len(rows), LOAD_CHUNK_ROWS):
            job = self.client.load_table_from_json(
                rows[start : start + LOAD_CHUNK_ROWS],
                self.ref(table),
                job_config=bigquery.LoadJobConfig(
                    schema=schema,
                    write_disposition=bigquery.WriteDisposition.WRITE_APPEND,
                    source_format=bigquery.SourceFormat.NEWLINE_DELIMITED_JSON,
                ),
                location=self.location,
            )
            job.result()

    # -- writes to raw tables ------------------------------------------------

    def replace_from_stage(self, table: str) -> None:
        """Full load: swap the raw table for the stage table's contents."""
        self._query(
            f"CREATE OR REPLACE TABLE {self.q(table)} CLUSTER BY id "
            f"AS SELECT * FROM {self.q(STAGE_PREFIX + table)}"
        )

    def add_missing_columns(self, table: str, schema: list[bigquery.SchemaField]) -> list[str]:
        """New fields added in Odoo become new nullable columns."""
        t = self.client.get_table(self.ref(table))
        existing = {f.name for f in t.schema}
        new = [
            bigquery.SchemaField(f.name, f.field_type, mode="REPEATED" if f.mode == "REPEATED" else "NULLABLE")
            for f in schema
            if f.name not in existing
        ]
        if new:
            t.schema = list(t.schema) + new
            self.client.update_table(t, ["schema"])
            log.info("%s: added columns %s", table, [f.name for f in new])
        return [f.name for f in new]

    def merge_from_stage(self, table: str, schema: list[bigquery.SchemaField]) -> None:
        cols = [f.name for f in schema]
        updates = ", ".join(f"T.`{c}` = S.`{c}`" for c in cols if c != "id")
        col_list = ", ".join(f"`{c}`" for c in cols)
        values = ", ".join(f"S.`{c}`" for c in cols)
        self._query(
            f"""
            MERGE {self.q(table)} T
            USING {self.q(STAGE_PREFIX + table)} S
            ON T.id = S.id
            WHEN MATCHED THEN UPDATE SET {updates}
            WHEN NOT MATCHED THEN INSERT ({col_list}) VALUES ({values})
            """
        )

    def delete_removed_children(
        self, table: str, parent_field: str, parent_ids: list[int]
    ) -> int:
        """Delete child rows (e.g. order lines) of re-read parents that Odoo no longer has.

        The stage table holds every current child of those parents.
        """
        deleted = 0
        for start in range(0, len(parent_ids), 10_000):
            chunk = parent_ids[start : start + 10_000]
            job = self.client.query(
                f"""
                DELETE FROM {self.q(table)}
                WHERE `{parent_field}` IN UNNEST(@parents)
                  AND id NOT IN (SELECT id FROM {self.q(STAGE_PREFIX + table)})
                """,
                job_config=bigquery.QueryJobConfig(
                    query_parameters=[
                        bigquery.ArrayQueryParameter("parents", "INT64", chunk)
                    ]
                ),
                location=self.location,
            )
            job.result()
            deleted += job.num_dml_affected_rows or 0
        return deleted

    def sweep_deleted(self, table: str, current_ids: list[int]) -> int:
        """Weekly: remove rows whose ids no longer exist in Odoo at all."""
        if not self.table_exists(table):
            return 0
        total = self.row_count(table)
        ids_table = IDS_PREFIX + table
        ids_schema = [bigquery.SchemaField("id", "INT64", mode="REQUIRED")]
        self.create_empty(ids_table, ids_schema, temporary=True)
        self.append_rows(ids_table, [{"id": i} for i in current_ids], ids_schema)
        to_delete = list(
            self._query(
                f"SELECT COUNT(*) AS n FROM {self.q(table)} "
                f"WHERE id NOT IN (SELECT id FROM {self.q(ids_table)})"
            )
        )[0]["n"]
        if total and to_delete > max(10, total * MAX_SWEEP_DELETE_SHARE):
            raise RuntimeError(
                f"{table}: sweep would delete {to_delete} of {total} rows; refusing. "
                "Check the Odoo integration user's access rights."
            )
        if to_delete:
            self._query(
                f"DELETE FROM {self.q(table)} "
                f"WHERE id NOT IN (SELECT id FROM {self.q(ids_table)})"
            )
        return to_delete

    # -- load log ------------------------------------------------------------

    def ensure_load_log(self) -> None:
        if not self.table_exists(LOAD_LOG_TABLE):
            t = bigquery.Table(self.ref(LOAD_LOG_TABLE), schema=LOAD_LOG_SCHEMA)
            t.time_partitioning = bigquery.TimePartitioning(field="started_at")
            self.client.create_table(t, exists_ok=True)

    def write_load_log(self, entries: list[dict]) -> None:
        if not entries:
            return
        self.ensure_load_log()
        self.append_rows(LOAD_LOG_TABLE, entries, LOAD_LOG_SCHEMA)
