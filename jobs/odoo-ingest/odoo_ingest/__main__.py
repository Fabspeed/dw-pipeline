"""Entry point: python -m odoo_ingest --mode incremental|full|sweep [--models sale.order,...]"""

from __future__ import annotations

import argparse
import logging
import sys

from . import config
from .bq import Warehouse
from .odoo_client import OdooClient
from .sync import run


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Copy Odoo models into BigQuery")
    parser.add_argument(
        "--mode", choices=["incremental", "full", "sweep"], default="incremental"
    )
    parser.add_argument(
        "--models",
        help="Comma-separated Odoo models to run (default: all configured models)",
    )
    args = parser.parse_args(argv)

    logging.basicConfig(
        level=logging.INFO, format="%(levelname)s %(name)s: %(message)s", stream=sys.stdout
    )
    settings = config.Settings.from_env()

    specs = config.MODELS
    if args.models:
        wanted = {m.strip() for m in args.models.split(",") if m.strip()}
        unknown = wanted - {s.model for s in config.MODELS}
        if unknown:
            parser.error(f"unknown models: {', '.join(sorted(unknown))}")
        specs = [s for s in config.MODELS if s.model in wanted]

    odoo = OdooClient(
        settings.odoo_url, settings.odoo_db, settings.odoo_login, settings.odoo_api_key
    )
    odoo.authenticate()
    wh = Warehouse(settings.bq_project, settings.bq_dataset)

    results = run(odoo, wh, args.mode, specs)
    failed = [r for r in results if r.status != "ok"]
    for r in failed:
        logging.error("%s %s: %s", r.spec.model, r.status, r.error)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
