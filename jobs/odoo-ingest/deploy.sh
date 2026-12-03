#!/usr/bin/env bash
# Deploy the Odoo -> BigQuery extractor as Cloud Run jobs in fabspeed-dw-prod.
# Run from Cloud Shell inside this folder:
#   bash deploy.sh setup      # APIs, service account, BigQuery grants, empty secret
#   (add the Odoo API key as a version of the odoo-api-key secret)
#   bash deploy.sh deploy     # build image, create/update the two Cloud Run jobs
#   bash deploy.sh schedule   # hourly incremental + weekly sweep in Cloud Scheduler
set -euo pipefail

PROJECT=fabspeed-dw-prod
REGION=us-east4
DATASET=raw_odoo
SA=sa-odoo-ingest@${PROJECT}.iam.gserviceaccount.com
JOB=odoo-ingest
SWEEP_JOB=odoo-ingest-sweep
SECRET=odoo-api-key
ODOO_URL=https://fabspeed.odoo.com
ODOO_DB=fabspeed-odoo1-master-796464
ODOO_LOGIN=kabeer@llamacapital.partners

gcloud config set project "$PROJECT" >/dev/null

setup() {
  gcloud services enable run.googleapis.com cloudbuild.googleapis.com \
    artifactregistry.googleapis.com secretmanager.googleapis.com \
    cloudscheduler.googleapis.com bigquery.googleapis.com

  gcloud iam service-accounts describe "$SA" >/dev/null 2>&1 ||
    gcloud iam service-accounts create sa-odoo-ingest \
      --display-name="Odoo ingest" \
      --description="Cloud Run job copying Odoo into raw_odoo"

  gcloud projects add-iam-policy-binding "$PROJECT" \
    --member="serviceAccount:$SA" --role=roles/bigquery.jobUser --condition=None >/dev/null

  bq query --use_legacy_sql=false --project_id="$PROJECT" \
    "GRANT \`roles/bigquery.dataEditor\` ON SCHEMA \`$PROJECT.$DATASET\` TO \"serviceAccount:$SA\""

  gcloud secrets describe "$SECRET" >/dev/null 2>&1 ||
    gcloud secrets create "$SECRET" --replication-policy=automatic
  gcloud secrets add-iam-policy-binding "$SECRET" \
    --member="serviceAccount:$SA" --role=roles/secretmanager.secretAccessor >/dev/null

  echo
  echo "Setup done. Next: add the Odoo API key as a version of secret '$SECRET', then run: bash deploy.sh deploy"
}

deploy() {
  if [ -z "$(gcloud secrets versions list "$SECRET" --filter='state=ENABLED' --limit=1 --format='value(name)')" ]; then
    echo "Secret '$SECRET' has no enabled version yet. Add the Odoo API key first." >&2
    exit 1
  fi
  local common=(
    --region="$REGION"
    --service-account="$SA"
    --set-env-vars="ODOO_URL=$ODOO_URL,ODOO_DB=$ODOO_DB,ODOO_LOGIN=$ODOO_LOGIN,BQ_PROJECT=$PROJECT,BQ_DATASET=$DATASET"
    --set-secrets="ODOO_API_KEY=$SECRET:latest"
    --memory=2Gi --cpu=1 --max-retries=1 --tasks=1
  )
  gcloud run jobs deploy "$JOB" --source=. "${common[@]}" \
    --task-timeout=8h --args=--mode,incremental
  local image
  image=$(gcloud run jobs describe "$JOB" --region="$REGION" \
    --format='value(spec.template.spec.template.spec.containers[0].image)')
  gcloud run jobs deploy "$SWEEP_JOB" --image="$image" "${common[@]}" \
    --task-timeout=2h --args=--mode,sweep
  for j in "$JOB" "$SWEEP_JOB"; do
    gcloud run jobs add-iam-policy-binding "$j" --region="$REGION" \
      --member="serviceAccount:$SA" --role=roles/run.invoker >/dev/null
  done
  echo
  echo "Deployed. First run (full history): gcloud run jobs execute $JOB --region=$REGION"
}

schedule() {
  local base="https://run.googleapis.com/v2/projects/$PROJECT/locations/$REGION/jobs"
  upsert() {  # name, cron, job
    local verb=create
    gcloud scheduler jobs describe "$1" --location="$REGION" >/dev/null 2>&1 && verb=update
    gcloud scheduler jobs "$verb" http "$1" --location="$REGION" \
      --schedule="$2" --time-zone="America/New_York" \
      --uri="$base/$3:run" --http-method=POST \
      --oauth-service-account-email="$SA"
  }
  upsert odoo-ingest-hourly "7 * * * *" "$JOB"
  upsert odoo-ingest-weekly-sweep "23 3 * * 0" "$SWEEP_JOB"
}

case "${1:-}" in
  setup) setup ;;
  deploy) deploy ;;
  schedule) schedule ;;
  *) echo "usage: bash deploy.sh setup|deploy|schedule" >&2; exit 2 ;;
esac
