"""Turn Odoo field definitions and records into BigQuery columns and rows.

Mapping rules (raw layer: keep Odoo's values, only make them typed):
  many2one          -> <field> INT64 (the id) + <field>__display STRING (its name)
  many2many         -> <field> ARRAY<INT64>
  integer           -> INT64
  float / monetary  -> FLOAT64 (cast to NUMERIC in staging where money math matters)
  boolean           -> BOOL
  date              -> DATE
  datetime          -> TIMESTAMP (Odoo stores UTC)
  everything else   -> STRING (char, text, html, selection, reference; json/properties as JSON text)
Odoo returns False for empty non-boolean values; those become NULL.
Every row also gets _loaded_at, the time this run loaded it.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from datetime import datetime, timezone

from google.cloud import bigquery

from . import config

DISPLAY_SUFFIX = "__display"
LOADED_AT = "_loaded_at"


@dataclass(frozen=True)
class Column:
    odoo_name: str
    odoo_type: str


def select_fields(fields_meta: dict[str, dict]) -> list[Column]:
    """Pick the stored, copyable fields of a model, sorted by name with id first."""
    cols = []
    for name, meta in fields_meta.items():
        ftype = meta.get("type")
        if name == "id":
            continue
        if not meta.get("store"):
            continue
        if ftype in config.SKIPPED_FIELD_TYPES:
            continue
        if name in config.SKIPPED_FIELD_NAMES or name.startswith(
            config.SKIPPED_FIELD_PREFIXES
        ):
            continue
        cols.append(Column(name, ftype))
    cols.sort(key=lambda c: c.odoo_name)
    return [Column("id", "integer")] + cols


def bq_schema(columns: list[Column]) -> list[bigquery.SchemaField]:
    schema: list[bigquery.SchemaField] = []
    for col in columns:
        t = col.odoo_type
        if col.odoo_name == "id":
            schema.append(bigquery.SchemaField("id", "INT64", mode="REQUIRED"))
        elif t == "many2one":
            schema.append(bigquery.SchemaField(col.odoo_name, "INT64"))
            schema.append(
                bigquery.SchemaField(col.odoo_name + DISPLAY_SUFFIX, "STRING")
            )
        elif t == "many2many":
            schema.append(
                bigquery.SchemaField(col.odoo_name, "INT64", mode="REPEATED")
            )
        elif t == "integer":
            schema.append(bigquery.SchemaField(col.odoo_name, "INT64"))
        elif t in ("float", "monetary"):
            schema.append(bigquery.SchemaField(col.odoo_name, "FLOAT64"))
        elif t == "boolean":
            schema.append(bigquery.SchemaField(col.odoo_name, "BOOL"))
        elif t == "date":
            schema.append(bigquery.SchemaField(col.odoo_name, "DATE"))
        elif t == "datetime":
            schema.append(bigquery.SchemaField(col.odoo_name, "TIMESTAMP"))
        else:
            schema.append(bigquery.SchemaField(col.odoo_name, "STRING"))
    schema.append(bigquery.SchemaField(LOADED_AT, "TIMESTAMP"))
    return schema


def convert_record(
    record: dict, columns: list[Column], loaded_at: datetime
) -> dict:
    """Convert one Odoo read() result into a JSON-serialisable BigQuery row."""
    row: dict = {}
    for col in columns:
        name, t = col.odoo_name, col.odoo_type
        value = record.get(name)
        if t == "boolean":
            row[name] = None if value is None else bool(value)
            continue
        if t == "many2one":
            if isinstance(value, (list, tuple)) and value:
                row[name] = int(value[0])
                row[name + DISPLAY_SUFFIX] = (
                    str(value[1]) if len(value) > 1 and value[1] is not False else None
                )
            elif isinstance(value, int) and not isinstance(value, bool):
                row[name] = value
                row[name + DISPLAY_SUFFIX] = None
            else:
                row[name] = None
                row[name + DISPLAY_SUFFIX] = None
            continue
        if t == "many2many":
            row[name] = [int(v) for v in value] if isinstance(value, list) else []
            continue
        if value is False or value is None:
            row[name] = None
            continue
        if t == "integer":
            row[name] = int(value)
        elif t in ("float", "monetary"):
            row[name] = float(value)
        elif t == "date":
            row[name] = str(value)[:10]
        elif t == "datetime":
            row[name] = _odoo_datetime_to_iso(value)
        elif isinstance(value, (dict, list)):
            row[name] = json.dumps(value, ensure_ascii=False, sort_keys=True)
        else:
            row[name] = str(value)
    row[LOADED_AT] = loaded_at.astimezone(timezone.utc).isoformat()
    return row


def _odoo_datetime_to_iso(value: str) -> str:
    # Odoo returns "YYYY-MM-DD HH:MM:SS" in UTC.
    dt = datetime.strptime(str(value)[:19], "%Y-%m-%d %H:%M:%S")
    return dt.replace(tzinfo=timezone.utc).isoformat()
