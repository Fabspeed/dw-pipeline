# odoo-ingest

A Cloud Run job that copies Odoo 17 models into `fabspeed-dw-prod.raw_odoo`.

How it works, which tables it loads and how the columns map: [docs/odoo-ingest.md](../../docs/odoo-ingest.md). Operating it: [docs/runbook.md](../../docs/runbook.md).

```
odoo_ingest/
  config.py        models to copy, skipped fields, environment settings
  odoo_client.py   JSON-RPC client (retries, errors); the only file that talks to Odoo
  schema.py        Odoo field types → BigQuery columns; record → row conversion
  bq.py            stage tables, MERGE, line deletes, weekly sweep, load log
  sync.py          per-model logic for incremental / full / sweep
  __main__.py      CLI: python -m odoo_ingest --mode incremental|full|sweep [--models a,b]
tests/             fake Odoo + fake warehouse; no network needed
deploy.sh          setup | deploy | schedule (run in Cloud Shell)
```

## Test

```bash
pip install -r requirements.txt pytest
python -m pytest -q
```

## Run locally against Odoo and BigQuery

Use this sparingly. It writes to the production `raw_odoo`.

```bash
export ODOO_URL=https://fabspeed.odoo.com ODOO_DB=fabspeed-odoo1-master-796464 \
       ODOO_LOGIN=kabeer@llamacapital.partners BQ_PROJECT=fabspeed-dw-prod BQ_DATASET=raw_odoo
export ODOO_API_KEY="$(gcloud secrets versions access latest --secret=odoo-api-key)"
gcloud auth application-default login
python -m odoo_ingest --mode incremental --models product.pricelist
```

## Deploy

```bash
bash deploy.sh deploy     # rebuilds the image and updates odoo-ingest and odoo-ingest-sweep
```
