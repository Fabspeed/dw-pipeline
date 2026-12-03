"""In-memory stand-ins for Odoo and the BigQuery warehouse, for testing sync logic."""

from __future__ import annotations

from datetime import datetime, timezone

from odoo_ingest.bq import STAGE_PREFIX


def _match(rec: dict, cond, db: "FakeOdoo", model: str) -> bool:
    field, op, value = cond
    if "." in field:  # e.g. move_id.move_type
        rel, sub = field.split(".", 1)
        parent_model = db.relations[model][rel]
        parent = db.records[parent_model].get(rec[rel][0] if rec[rel] else None)
        return parent is not None and _match(parent, (sub, op, value), db, parent_model)
    v = rec.get(field)
    if isinstance(v, list) and v and isinstance(v[0], int) and len(v) == 2 and isinstance(v[1], str):
        v = v[0]  # many2one [id, name]
    if op == "in":
        return v in value
    if op == ">=":
        return v is not False and v >= value
    raise NotImplementedError(op)


class FakeOdoo:
    def __init__(self):
        self.fields: dict[str, dict] = {}
        self.records: dict[str, dict[int, dict]] = {}
        self.relations: dict[str, dict[str, str]] = {}
        self.read_calls = 0

    def add_model(self, model, fields, relations=None):
        self.fields[model] = fields
        self.records[model] = {}
        self.relations[model] = relations or {}

    def put(self, model, rec):
        self.records[model][rec["id"]] = rec

    def delete(self, model, rid):
        del self.records[model][rid]

    # OdooClient interface
    def fields_get(self, model):
        return self.fields[model]

    def search_ids(self, model, domain):
        return sorted(
            rid
            for rid, rec in self.records[model].items()
            if all(_match(rec, c, self, model) for c in domain)
        )

    def read_in_batches(self, model, ids, fields, batch_size):
        ids = list(ids)
        for i in range(0, len(ids), batch_size):
            self.read_calls += 1
            yield [
                {"id": rid, **{f: self.records[model][rid].get(f, False) for f in fields}}
                for rid in ids[i : i + batch_size]
            ]


class FakeWarehouse:
    def __init__(self):
        self.tables: dict[str, dict[int, dict]] = {}
        self.schemas: dict[str, list] = {}
        self.log: list[dict] = []

    def table_exists(self, table):
        return table in self.tables

    def max_write_date(self, table):
        vals = [r["write_date"] for r in self.tables.get(table, {}).values() if r.get("write_date")]
        if not vals:
            return None
        return max(datetime.fromisoformat(v) for v in vals)

    def row_count(self, table):
        return len(self.tables.get(table, {}))

    def create_empty(self, table, schema, *, temporary):
        self.tables[table] = {}
        self.schemas[table] = schema

    def append_rows(self, table, rows, schema):
        for r in rows:
            self.tables[table][r["id"]] = dict(r)

    def replace_from_stage(self, table):
        self.tables[table] = dict(self.tables[STAGE_PREFIX + table])
        self.schemas[table] = self.schemas[STAGE_PREFIX + table]

    def add_missing_columns(self, table, schema):
        existing = {f.name for f in self.schemas[table]}
        new = [f for f in schema if f.name not in existing]
        self.schemas[table] = list(self.schemas[table]) + new
        return [f.name for f in new]

    def merge_from_stage(self, table, schema):
        for rid, row in self.tables[STAGE_PREFIX + table].items():
            self.tables[table][rid] = dict(row)

    def delete_removed_children(self, table, parent_field, parent_ids):
        stage_ids = set(self.tables[STAGE_PREFIX + table])
        doomed = [
            rid
            for rid, r in self.tables[table].items()
            if r.get(parent_field) in set(parent_ids) and rid not in stage_ids
        ]
        for rid in doomed:
            del self.tables[table][rid]
        return len(doomed)

    def sweep_deleted(self, table, current_ids):
        if table not in self.tables:
            return 0
        keep = set(current_ids)
        doomed = [rid for rid in self.tables[table] if rid not in keep]
        total = len(self.tables[table])
        if total and len(doomed) > max(10, total * 0.05):
            raise RuntimeError("refusing")
        for rid in doomed:
            del self.tables[table][rid]
        return len(doomed)

    def write_load_log(self, entries):
        self.log.extend(entries)


def utc(s: str) -> str:
    """Odoo-style UTC datetime string."""
    return s


def now_utc():
    return datetime.now(timezone.utc)
