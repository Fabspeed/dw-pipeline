# Runbook

Commands run in **Cloud Shell** as a Fabspeed Google account (kabeer@fabspeed.com), in the project `fabspeed-dw-prod`:
https://shell.cloud.google.com/?project=fabspeed-dw-prod

Keep typed commands short. Cloud Shell in the browser can freeze on very long pasted lines; put long SQL in a file instead (as `ops/checks/` does).

## Is it working?

```bash
# Latest results per model (newest run first)
bq query --nouse_legacy_sql --format=pretty \
  'SELECT started_at, model, mode, status, rows_read, rows_deleted, error
   FROM raw_odoo._load_log ORDER BY started_at DESC LIMIT 20'

# Recent executions of the hourly job
gcloud run jobs executions list --job=odoo-ingest --region=us-east4 --limit=5

# Spot checks: order counts, history range, orphan lines, invoice states, load log
bash ops/checks/verify_raw_odoo.sh
```

Healthy looks like this:
- a new set of 9 `ok` rows in `_load_log` every hour
- `mode = incremental`
- `rows_read` in the tens or hundreds

## Run a load by hand

```bash
gcloud run jobs execute odoo-ingest --region=us-east4                     # incremental, now
gcloud run jobs execute odoo-ingest --region=us-east4 \
  --args=--mode,full                                                      # reload everything (~25 min)
gcloud run jobs execute odoo-ingest --region=us-east4 \
  --args=--mode,full,--models,sale.order,sale.order.line                  # reload some models
gcloud run jobs execute odoo-ingest-sweep --region=us-east4               # remove hard-deleted records
```

Don't start a manual full load while an hourly run is in progress. Check `executions list` first, or pause the schedule (below).

## Pause or resume the schedule

```bash
gcloud scheduler jobs pause  odoo-ingest-hourly --location=us-east4
gcloud scheduler jobs resume odoo-ingest-hourly --location=us-east4
```

## Read logs

```bash
gcloud logging read 'resource.type="cloud_run_job" AND resource.labels.job_name="odoo-ingest"' \
  --freshness=2h --limit=50 --format='value(timestamp,severity,textPayload)'
```

In the console: Cloud Run → Jobs → `odoo-ingest` → Executions → pick one → Logs.

## When the alert email arrives

1. **Find which model failed and why:** read `_load_log` for `status != 'ok'` and look at the `error` text.
2. **Match the error:**

| Error contains | Meaning | Fix |
|---|---|---|
| `Odoo login failed` | the API key was revoked or expired, or the login changed | Create a new key in Odoo (My Profile → Account Security → New API Key) and add it as a **new version** of the `odoo-api-key` secret. The next run picks it up. |
| `AccessError` | the Odoo user lost access to a model or field | restore that user's access rights in Odoo |
| `Odoo unreachable after 6 attempts` | Odoo was down or very slow | usually fixes itself next hour; if it repeats, check Odoo status |
| `sweep would delete N of M rows; refusing` | Odoo suddenly returned far fewer records | check the Odoo user's access, then run the sweep again by hand |
| BigQuery `Access Denied` | a permission on `sa-odoo-ingest` was removed | re-run `bash jobs/odoo-ingest/deploy.sh setup` (safe to repeat) |
| type mismatch in MERGE | an Odoo field changed type | reload that model in full: `--args=--mode,full,--models,<model>` |

3. **After fixing,** run `gcloud run jobs execute odoo-ingest --region=us-east4` and check that `_load_log` shows `ok`.

## Rotate the Odoo API key

1. Create a new key in Odoo for kabeer@llamacapital.partners.
2. Secret Manager → `odoo-api-key` → **New version** → paste → Add. Don't paste the key into Cloud Shell, which keeps a command history.
3. Run the job once by hand and confirm it shows `ok`.
4. Delete the old key in Odoo, then disable the old secret version.

## Deploy a code change

```bash
cd jobs/odoo-ingest
python -m pytest -q          # locally or in Cloud Shell
bash deploy.sh deploy        # rebuilds the image and updates both jobs
gcloud run jobs execute odoo-ingest --region=us-east4
```

## Windsor exports

These are managed in the Windsor dashboard (Destinations → BigQuery). There you can see each task's status and backfill progress and trigger a run (▶). If a task fails with a BigQuery permission error, check that `sa-windsor-loader` still has Data Editor on `raw_ads`.
