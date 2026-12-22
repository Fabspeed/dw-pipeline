"""Which Odoo models are copied into BigQuery, and how."""

from __future__ import annotations

import os
from dataclasses import dataclass, field

CUSTOMER_MOVE_TYPES = ["out_invoice", "out_refund"]


@dataclass(frozen=True)
class ModelSpec:
    model: str  # Odoo model, e.g. "sale.order"
    table: str  # BigQuery table in the raw dataset
    domain: list = field(default_factory=list)  # always-applied Odoo filter
    # Child models (order lines, invoice lines): when a parent record changes,
    # all of its children are re-read and children that no longer exist are deleted.
    parent_model: str | None = None
    parent_field: str | None = None
    batch_size: int = 500  # records per Odoo read() call


# Order matters: parents are loaded before their children in the same run.
MODELS: list[ModelSpec] = [
    ModelSpec("res.partner", "res_partner"),
    ModelSpec("product.category", "product_category"),
    ModelSpec("product.template", "product_template"),
    ModelSpec("product.product", "product_product"),
    ModelSpec("product.pricelist", "product_pricelist"),
    ModelSpec("sale.order", "sale_order"),
    ModelSpec(
        "sale.order.line",
        "sale_order_line",
        parent_model="sale.order",
        parent_field="order_id",
    ),
    # Customer invoices and credit notes only (not bills, bank or payroll entries).
    ModelSpec(
        "account.move",
        "account_move",
        domain=[("move_type", "in", CUSTOMER_MOVE_TYPES)],
    ),
    ModelSpec(
        "account.move.line",
        "account_move_line",
        domain=[("move_id.move_type", "in", CUSTOMER_MOVE_TYPES)],
        parent_model="account.move",
        parent_field="move_id",
    ),
    # Helpdesk: teams and stages are small lookup tables (stage.fold marks closing stages);
    # tickets carry partner_id and sale_order_id for joins to customers and orders.
    ModelSpec("helpdesk.team", "helpdesk_team"),
    ModelSpec("helpdesk.stage", "helpdesk_stage"),
    ModelSpec("helpdesk.ticket", "helpdesk_ticket"),
]

# Field types that are never copied: file contents and reverse relations
# (one2many lists are just the children's ids, which the child tables already hold).
SKIPPED_FIELD_TYPES = {"binary", "one2many"}

# Chatter, activity and token fields: noisy, not business data, or secret-like.
SKIPPED_FIELD_PREFIXES = ("message_", "activity_", "website_message", "access_")
SKIPPED_FIELD_NAMES = {"__last_update", "access_token", "signup_token"}

# How far back each incremental run re-reads, to cover clock skew and
# transactions that committed after the previous run finished.
INCREMENTAL_OVERLAP_MINUTES = 60


@dataclass(frozen=True)
class Settings:
    odoo_url: str
    odoo_db: str
    odoo_login: str
    odoo_api_key: str
    bq_project: str
    bq_dataset: str

    @classmethod
    def from_env(cls) -> "Settings":
        missing = [
            name
            for name in (
                "ODOO_URL",
                "ODOO_DB",
                "ODOO_LOGIN",
                "ODOO_API_KEY",
                "BQ_PROJECT",
            )
            if not os.environ.get(name)
        ]
        if missing:
            raise SystemExit(f"Missing environment variables: {', '.join(missing)}")
        return cls(
            odoo_url=os.environ["ODOO_URL"].rstrip("/"),
            odoo_db=os.environ["ODOO_DB"],
            odoo_login=os.environ["ODOO_LOGIN"],
            odoo_api_key=os.environ["ODOO_API_KEY"],
            bq_project=os.environ["BQ_PROJECT"],
            bq_dataset=os.environ.get("BQ_DATASET", "raw_odoo"),
        )
