#!/usr/bin/env bash
# Deploy the read-only BigCommerce catalog -> BigQuery job (raw_bigcommerce) in fabspeed-dw-prod.
# Run from Cloud Shell inside this folder:
#   bash deploy.sh setup                          # dataset, service account, grants, empty secret
#   (add the read-only API token as a version of the bigcommerce-api-token secret, in the console)
#   bash deploy.sh deploy                         # build image, create/update the Cloud Run job
#   bash deploy.sh schedule                       # hourly at :15 in Cloud Scheduler
set -euo pipefail

PROJECT=fabspeed-dw-prod
REGION=us-east4
DATASET=raw_bigcommerce
SA=sa-bigcommerce-ingest@${PROJECT}.iam.gserviceaccount.com
JOB=bigcommerce-ingest
SECRET=bigcommerce-api-token
BC_STORE_HASH=${BC_STORE_HASH:-fh9wsjv2}

gcloud config set project "$PROJECT" >/dev/null

setup() {
  gcloud services enable run.googleapis.com cloudbuild.googleapis.com \
    artifactregistry.googleapis.com secretmanager.googleapis.com cloudscheduler.googleapis.com

  local location
  location=$(bq show --format=prettyjson "$PROJECT:raw_odoo" | python3 -c 'import json,sys; print(json.load(sys.stdin)["location"])')
  bq show "$PROJECT:$DATASET" >/dev/null 2>&1 ||
    bq mk --dataset --location="$location" --description="BigCommerce catalog copy (read-only API job)" "$PROJECT:$DATASET"

  gcloud iam service-accounts describe "$SA" >/dev/null 2>&1 ||
    gcloud iam service-accounts create sa-bigcommerce-ingest \
      --display-name="BigCommerce ingest" \
      --description="Cloud Run job copying the BigCommerce catalog into raw_bigcommerce"

  gcloud projects add-iam-policy-binding "$PROJECT" \
    --member="serviceAccount:$SA" --role=roles/bigquery.jobUser --condition=None >/dev/null
  bq query --use_legacy_sql=false --project_id="$PROJECT" \
    "GRANT \`roles/bigquery.dataEditor\` ON SCHEMA \`$PROJECT.$DATASET\` TO \"serviceAccount:$SA\""

  gcloud secrets describe "$SECRET" >/dev/null 2>&1 ||
    gcloud secrets create "$SECRET" --replication-policy=automatic
  gcloud secrets add-iam-policy-binding "$SECRET" \
    --member="serviceAccount:$SA" --role=roles/secretmanager.secretAccessor >/dev/null

  echo
  echo "Setup done. Next: add the read-only BigCommerce API token as a version of secret '$SECRET'"
  echo "in the console (Security > Secret Manager), then run: bash deploy.sh deploy"
}

deploy() {
  : "${BC_STORE_HASH:?Set BC_STORE_HASH, e.g. BC_STORE_HASH=abc123 bash deploy.sh deploy}"
  if [ -z "$(gcloud secrets versions list "$SECRET" --filter='state=ENABLED' --limit=1 --format='value(name)')" ]; then
    echo "Secret '$SECRET' has no enabled version yet. Add the BigCommerce API token first." >&2
    exit 1
  fi
  gcloud run jobs deploy "$JOB" --source=. \
    --region="$REGION" --service-account="$SA" \
    --set-env-vars="BC_STORE_HASH=$BC_STORE_HASH,BQ_PROJECT=$PROJECT,BQ_DATASET=$DATASET" \
    --set-secrets="BC_ACCESS_TOKEN=$SECRET:latest" \
    --memory=1Gi --cpu=1 --max-retries=1 --tasks=1 --task-timeout=30m
  gcloud run jobs add-iam-policy-binding "$JOB" --region="$REGION" \
    --member="serviceAccount:$SA" --role=roles/run.invoker >/dev/null
  echo
  echo "Deployed. First run: gcloud run jobs execute $JOB --region=$REGION --wait"
}

schedule() {
  local name=bigcommerce-ingest-hourly verb=create
  gcloud scheduler jobs describe "$name" --location="$REGION" >/dev/null 2>&1 && verb=update
  gcloud scheduler jobs "$verb" http "$name" --location="$REGION" \
    --schedule="15 * * * *" --time-zone="America/New_York" \
    --uri="https://run.googleapis.com/v2/projects/$PROJECT/locations/$REGION/jobs/$JOB:run" \
    --http-method=POST --oauth-service-account-email="$SA"
}

case "${1:-}" in
  setup) setup ;;
  deploy) deploy ;;
  schedule) schedule ;;
  *) echo "usage: bash deploy.sh setup|deploy|schedule" >&2; exit 2 ;;
esac
