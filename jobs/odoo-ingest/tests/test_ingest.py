from datetime import datetime, timezone

import pytest

from odoo_ingest import config
from odoo_ingest.odoo_client import OdooClient, OdooError
from odoo_ingest.schema import bq_schema, convert_record, select_fields
from odoo_ingest.sync import run

from .fakes import FakeOdoo, FakeWarehouse

LOADED = datetime(2026, 12, 2, 21, 0, tzinfo=timezone.utc)

SO_FIELDS = {
    "id": {"type": "integer", "store": True},
    "name": {"type": "char", "store": True},
    "state": {"type": "selection", "store": True},
    "date_order": {"type": "datetime", "store": True},
    "write_date": {"type": "datetime", "store": True},
    "partner_id": {"type": "many2one", "store": True, "relation": "res.partner"},
    "pricelist_id": {"type": "many2one", "store": True, "relation": "product.pricelist"},
    "bc_order_id": {"type": "char", "store": True},
    "amount_untaxed": {"type": "monetary", "store": True},
    "tag_ids": {"type": "many2many", "store": True},
    "order_line": {"type": "one2many", "store": True},
    "image_1920": {"type": "binary", "store": True},
    "message_ids": {"type": "one2many", "store": True},
    "access_token": {"type": "char", "store": True},
    "amount_to_invoice": {"type": "monetary", "store": False},
    "is_hidden": {"type": "boolean", "store": True},
    "validity_date": {"type": "date", "store": True},
}
SOL_FIELDS = {
    "id": {"type": "integer", "store": True},
    "order_id": {"type": "many2one", "store": True, "relation": "sale.order"},
    "product_uom_qty": {"type": "float", "store": True},
    "price_unit": {"type": "float", "store": True},
    "discount": {"type": "float", "store": True},
    "write_date": {"type": "datetime", "store": True},
}


def so(rid, wd, **kw):
    rec = {
        "id": rid,
        "name": f"S{rid}",
        "state": "sale",
        "date_order": "2026-11-28 15:00:00",
        "write_date": wd,
        "partner_id": [7, "Jane Doe"],
        "pricelist_id": [1, "Retail (USD)"],
        "bc_order_id": False,
        "amount_untaxed": 100.0,
        "tag_ids": [],
        "is_hidden": False,
        "validity_date": False,
    }
    rec.update(kw)
    return rec


def line(rid, order_id, wd, qty=1.0):
    return {
        "id": rid,
        "order_id": [order_id, f"S{order_id}"],
        "product_uom_qty": qty,
        "price_unit": 50.0,
        "discount": 0.0,
        "write_date": wd,
    }


SALES_SPECS = [s for s in config.MODELS if s.model in ("sale.order", "sale.order.line")]


@pytest.fixture
def odoo():
    o = FakeOdoo()
    o.add_model("sale.order", SO_FIELDS)
    o.add_model("sale.order.line", SOL_FIELDS, {"order_id": "sale.order"})
    o.put("sale.order", so(1, "2026-11-01 10:00:00", bc_order_id="BC-1001"))
    o.put("sale.order", so(2, "2026-11-02 10:00:00"))
    for lid, oid in [(11, 1), (12, 1), (21, 2)]:
        o.put("sale.order.line", line(lid, oid, "2026-11-01 10:00:00"))
    return o


# -- schema ------------------------------------------------------------------


def test_select_fields_skips_binary_one2many_chatter_tokens_and_computed():
    names = [c.odoo_name for c in select_fields(SO_FIELDS)]
    assert names[0] == "id"
    for skipped in ("order_line", "image_1920", "message_ids", "access_token", "amount_to_invoice"):
        assert skipped not in names
    assert {"bc_order_id", "pricelist_id", "tag_ids", "write_date"} <= set(names)


def test_bq_schema_types():
    schema = {f.name: (f.field_type, f.mode) for f in bq_schema(select_fields(SO_FIELDS))}
    assert schema["id"] == ("INTEGER", "REQUIRED") or schema["id"] == ("INT64", "REQUIRED")
    assert schema["partner_id"][0] in ("INTEGER", "INT64")
    assert schema["partner_id__display"][0] == "STRING"
    assert schema["tag_ids"][1] == "REPEATED"
    assert schema["amount_untaxed"][0] in ("FLOAT", "FLOAT64")
    assert schema["date_order"][0] == "TIMESTAMP"
    assert schema["validity_date"][0] == "DATE"
    assert schema["is_hidden"][0] in ("BOOL", "BOOLEAN")
    assert "_loaded_at" in schema


def test_convert_record_handles_odoo_false_and_relations():
    cols = select_fields(SO_FIELDS)
    row = convert_record(so(5, "2026-11-01 10:00:00", partner_id=False), cols, LOADED)
    assert row["bc_order_id"] is None  # Odoo False -> NULL
    assert row["is_hidden"] is False  # real boolean stays False
    assert row["validity_date"] is None
    assert row["partner_id"] is None and row["partner_id__display"] is None
    assert row["pricelist_id"] == 1 and row["pricelist_id__display"] == "Retail (USD)"
    assert row["date_order"] == "2026-11-28T15:00:00+00:00"
    assert row["tag_ids"] == []
    assert row["_loaded_at"].startswith("2026-12-02T21:00:00")


# -- sync --------------------------------------------------------------------


def test_first_run_is_full_load(odoo):
    wh = FakeWarehouse()
    results = run(odoo, wh, "incremental", SALES_SPECS)
    assert [r.mode for r in results] == ["full", "full"]
    assert set(wh.tables["sale_order"]) == {1, 2}
    assert set(wh.tables["sale_order_line"]) == {11, 12, 21}
    assert wh.tables["sale_order"][1]["bc_order_id"] == "BC-1001"
    assert all(e["status"] == "ok" for e in wh.log)


def test_incremental_rereads_children_of_changed_parents_and_deletes_removed_lines(odoo):
    wh = FakeWarehouse()
    run(odoo, wh, "incremental", SALES_SPECS)

    # Order 1 is edited: line 12 removed, line 13 added, qty on line 11 changed.
    # Line 11's own write_date is NOT bumped (Odoo doesn't always), so it must
    # be picked up via its parent.
    odoo.put("sale.order", so(1, "2026-12-01 09:00:00", amount_untaxed=75.0))
    odoo.delete("sale.order.line", 12)
    odoo.put("sale.order.line", line(13, 1, "2026-12-01 09:00:00"))
    odoo.records["sale.order.line"][11]["product_uom_qty"] = 3.0
    # Order 2 untouched.

    results = run(odoo, wh, "incremental", SALES_SPECS)
    so_res, sol_res = results
    assert so_res.mode == sol_res.mode == "incremental"
    assert set(so_res.changed_ids) >= {1}
    assert wh.tables["sale_order"][1]["amount_untaxed"] == 75.0
    assert set(wh.tables["sale_order_line"]) == {11, 13, 21}
    assert wh.tables["sale_order_line"][11]["product_uom_qty"] == 3.0
    assert sol_res.rows_deleted == 1


def test_incremental_overlap_does_not_duplicate(odoo):
    wh = FakeWarehouse()
    run(odoo, wh, "incremental", SALES_SPECS)
    run(odoo, wh, "incremental", SALES_SPECS)
    assert len(wh.tables["sale_order"]) == 2
    assert len(wh.tables["sale_order_line"]) == 3


def test_new_odoo_field_is_added_as_column(odoo):
    wh = FakeWarehouse()
    run(odoo, wh, "incremental", SALES_SPECS)
    odoo.fields["sale.order"]["x_received_via"] = {"type": "selection", "store": True}
    odoo.put("sale.order", so(2, "2026-12-01 12:00:00", x_received_via="phone"))
    run(odoo, wh, "incremental", SALES_SPECS)
    assert "x_received_via" in {f.name for f in wh.schemas["sale_order"]}
    assert wh.tables["sale_order"][2]["x_received_via"] == "phone"


def test_child_is_skipped_when_parent_fails(odoo):
    wh = FakeWarehouse()

    def boom(model):
        if model == "sale.order":
            raise OdooError("AccessError: no access")
        return odoo.fields[model]

    odoo.fields_get = boom
    results = run(odoo, wh, "incremental", SALES_SPECS)
    assert [r.status for r in results] == ["failed", "skipped"]
    assert "sale_order_line" not in wh.tables


def test_customer_invoice_filter_on_moves_and_lines():
    o = FakeOdoo()
    move_fields = {
        "id": {"type": "integer", "store": True},
        "move_type": {"type": "selection", "store": True},
        "write_date": {"type": "datetime", "store": True},
    }
    line_fields = {
        "id": {"type": "integer", "store": True},
        "move_id": {"type": "many2one", "store": True},
        "write_date": {"type": "datetime", "store": True},
    }
    o.add_model("account.move", move_fields)
    o.add_model("account.move.line", line_fields, {"move_id": "account.move"})
    for mid, mtype in [(1, "out_invoice"), (2, "out_refund"), (3, "in_invoice"), (4, "entry")]:
        o.put("account.move", {"id": mid, "move_type": mtype, "write_date": "2026-11-01 00:00:00"})
        o.put("account.move.line", {"id": mid * 10, "move_id": [mid, f"M{mid}"], "write_date": "2026-11-01 00:00:00"})
    wh = FakeWarehouse()
    specs = [s for s in config.MODELS if s.model.startswith("account.move")]
    run(o, wh, "incremental", specs)
    assert set(wh.tables["account_move"]) == {1, 2}
    assert set(wh.tables["account_move_line"]) == {10, 20}


def test_sweep_removes_hard_deleted_and_refuses_mass_delete(odoo):
    wh = FakeWarehouse()
    run(odoo, wh, "incremental", SALES_SPECS)
    odoo.delete("sale.order.line", 21)
    results = run(odoo, wh, "sweep", SALES_SPECS)
    assert results[1].rows_deleted == 1
    assert set(wh.tables["sale_order_line"]) == {11, 12}

    # Simulate an access problem: Odoo suddenly returns no orders.
    for i in range(3, 40):
        wh.tables["sale_order"][i] = {"id": i}
    odoo.records["sale.order"].clear()
    results = run(odoo, wh, "sweep", SALES_SPECS)
    assert results[0].status == "failed"
    assert len(wh.tables["sale_order"]) == 39


# -- JSON-RPC client -----------------------------------------------------------


class FakeResp:
    def __init__(self, status, body):
        self.status_code = status
        self._body = body

    def json(self):
        return self._body

    def raise_for_status(self):
        if self.status_code >= 400:
            raise RuntimeError(self.status_code)


class FakeSession:
    def __init__(self, responses):
        self.responses = list(responses)
        self.payloads = []

    def post(self, url, json, timeout):
        self.payloads.append((url, json))
        return self.responses.pop(0)


def test_client_retries_then_calls_execute_kw(monkeypatch):
    monkeypatch.setattr("odoo_ingest.odoo_client.time.sleep", lambda s: None)
    sess = FakeSession(
        [
            FakeResp(200, {"result": 42}),  # authenticate
            FakeResp(503, {}),  # transient
            FakeResp(200, {"result": [1, 2, 3]}),
        ]
    )
    c = OdooClient("https://fabspeed.odoo.com/", "fabspeed", "bq-sync@fabspeed.com", "k", session=sess)
    assert c.authenticate() == 42
    assert c.search_ids("sale.order", [("state", "=", "sale")]) == [1, 2, 3]
    url, payload = sess.payloads[-1]
    assert url == "https://fabspeed.odoo.com/jsonrpc"
    params = payload["params"]
    assert params["service"] == "object" and params["method"] == "execute_kw"
    db, uid, _key, model, method, args, kwargs = params["args"]
    assert (db, uid, model, method) == ("fabspeed", 42, "sale.order", "search")
    assert kwargs["context"]["active_test"] is False


def test_client_raises_odoo_errors():
    sess = FakeSession(
        [FakeResp(200, {"error": {"message": "Odoo Server Error", "data": {"name": "odoo.exceptions.AccessError", "message": "nope"}}})]
    )
    c = OdooClient("https://x", "db", "u", "k", session=sess)
    with pytest.raises(OdooError, match="AccessError"):
        c.version()


def test_failed_login_is_clear():
    c = OdooClient("https://x", "db", "u", "k", session=FakeSession([FakeResp(200, {"result": False})]))
    with pytest.raises(OdooError, match="login failed"):
        c.authenticate()
