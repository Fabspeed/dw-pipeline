"""Copy Odoo models into BigQuery raw tables.

Modes
  incremental  records changed since the newest write_date already loaded (minus an
               overlap), plus every child of a changed parent; MERGE by id; delete
               children that a changed parent no longer has. A model whose table
               doesn't exist yet gets a full load instead.
  full         re-read everything and replace the table.
  sweep        delete rows whose ids no longer exist in Odoo (hard deletes).
"""

from __future__ import annotations

import logging
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone

from . import config
from .bq import STAGE_PREFIX, Warehouse
from .odoo_client import OdooClient
from .schema import bq_schema, convert_record, select_fields

log = logging.getLogger(__name__)

ODOO_DT = "%Y-%m-%d %H:%M:%S"
PARENT_CHUNK = 5_000
STAGE_FLUSH_ROWS = 20_000


@dataclass
class ModelResult:
    spec: config.ModelSpec
    mode: str
    started_at: datetime
    finished_at: datetime | None = None
    since: datetime | None = None
    rows_read: int = 0
    rows_deleted: int = 0
    status: str = "ok"
    error: str | None = None
    changed_ids: list[int] = field(default_factory=list)

    def log_entry(self, run_id: str) -> dict:
        return {
            "run_id": run_id,
            "mode": self.mode,
            "model": self.spec.model,
            "table_name": self.spec.table,
            "started_at": self.started_at.isoformat(),
            "finished_at": (self.finished_at or datetime.now(timezone.utc)).isoformat(),
            "since": self.since.isoformat() if self.since else None,
            "rows_read": self.rows_read,
            "rows_deleted": self.rows_deleted,
            "status": self.status,
            "error": (self.error or "")[:2000] or None,
        }


def _chunks(items: list[int], size: int):
    for i in range(0, len(items), size):
        yield items[i : i + size]


def sync_model(
    spec: config.ModelSpec,
    odoo: OdooClient,
    wh: Warehouse,
    mode: str,
    *,
    parent_results: dict[str, ModelResult],
    loaded_at: datetime,
) -> ModelResult:
    result = ModelResult(spec, mode, started_at=datetime.now(timezone.utc))
    fields_meta = odoo.fields_get(spec.model)
    columns = select_fields(fields_meta)
    schema = bq_schema(columns)
    read_fields = [c.odoo_name for c in columns]

    if mode == "sweep":
        current = odoo.search_ids(spec.model, spec.domain)
        result.rows_deleted = wh.sweep_deleted(spec.table, current)
        result.finished_at = datetime.now(timezone.utc)
        return result

    parent = parent_results.get(spec.parent_model) if spec.parent_model else None
    effective = mode
    if mode == "incremental":
        if not wh.table_exists(spec.table) or "write_date" not in fields_meta:
            effective = "full"
        elif parent is not None and parent.mode == "full":
            effective = "full"  # parent was fully reloaded, so reload children too
    result.mode = effective

    parent_ids: list[int] = []
    if effective == "full":
        ids = odoo.search_ids(spec.model, spec.domain)
    else:
        max_wd = wh.max_write_date(spec.table)
        since = (max_wd or datetime(1970, 1, 1, tzinfo=timezone.utc)) - timedelta(
            minutes=config.INCREMENTAL_OVERLAP_MINUTES
        )
        result.since = since
        id_set = set(
            odoo.search_ids(
                spec.model,
                spec.domain + [("write_date", ">=", since.strftime(ODOO_DT))],
            )
        )
        if parent is not None and parent.changed_ids:
            parent_ids = sorted(parent.changed_ids)
            for chunk in _chunks(parent_ids, PARENT_CHUNK):
                id_set.update(
                    odoo.search_ids(
                        spec.model, spec.domain + [(spec.parent_field, "in", chunk)]
                    )
                )
        ids = sorted(id_set)

    stage = STAGE_PREFIX + spec.table
    wh.create_empty(stage, schema, temporary=True)
    buffer: list[dict] = []
    for records in odoo.read_in_batches(spec.model, ids, read_fields, spec.batch_size):
        buffer.extend(convert_record(r, columns, loaded_at) for r in records)
        result.rows_read += len(records)
        if len(buffer) >= STAGE_FLUSH_ROWS:
            wh.append_rows(stage, buffer, schema)
            buffer = []
        log.info("%s: read %d / %d", spec.model, result.rows_read, len(ids))
    wh.append_rows(stage, buffer, schema)

    if effective == "full":
        wh.replace_from_stage(spec.table)
    else:
        if result.rows_read:
            wh.add_missing_columns(spec.table, schema)
            wh.merge_from_stage(spec.table, schema)
        if parent_ids:
            result.rows_deleted = wh.delete_removed_children(
                spec.table, spec.parent_field, parent_ids
            )
    result.changed_ids = ids
    result.finished_at = datetime.now(timezone.utc)
    return result


def run(
    odoo: OdooClient,
    wh: Warehouse,
    mode: str,
    models: list[config.ModelSpec] | None = None,
) -> list[ModelResult]:
    run_id = uuid.uuid4().hex[:12]
    loaded_at = datetime.now(timezone.utc)
    results: dict[str, ModelResult] = {}
    ordered: list[ModelResult] = []
    for spec in models or config.MODELS:
        parent = results.get(spec.parent_model) if spec.parent_model else None
        if parent is not None and parent.status != "ok":
            res = ModelResult(spec, mode, started_at=datetime.now(timezone.utc))
            res.status, res.error = "skipped", f"parent {spec.parent_model} failed"
        else:
            try:
                res = sync_model(
                    spec, odoo, wh, mode, parent_results=results, loaded_at=loaded_at
                )
            except Exception as exc:  # keep going with the other models
                log.exception("%s failed", spec.model)
                res = ModelResult(spec, mode, started_at=loaded_at)
                res.status, res.error = "failed", f"{type(exc).__name__}: {exc}"
        res.finished_at = res.finished_at or datetime.now(timezone.utc)
        log.info(
            "%s [%s] %s: %d read, %d deleted",
            spec.model,
            res.mode,
            res.status,
            res.rows_read,
            res.rows_deleted,
        )
        results[spec.model] = res
        ordered.append(res)
    try:
        wh.write_load_log([r.log_entry(run_id) for r in ordered])
    except Exception:
        log.exception("could not write the load log")
    return ordered
