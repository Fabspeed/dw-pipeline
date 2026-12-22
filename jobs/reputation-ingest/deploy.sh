#!/usr/bin/env bash
# Deploy the read-only review/reputation -> BigQuery job (raw_reputation, raw_reviewsio) in fabspeed-dw-prod.
# Run from Cloud Shell inside this folder:
#   bash deploy.sh setup      # datasets, service account, grants, empty secrets, Drive API
#   (add the two API keys as secret versions in the console, and share the monitor's Drive folder
#    with the service account as Viewer; setup prints both steps)
#   bash deploy.sh deploy     # build image, create/update the Cloud Run job
#   bash deploy.sh schedule   # daily at 07:43 Eastern in Cloud Scheduler
#   bash deploy.sh alert      # failure email to kabeer@fabspeed.com (same channel as the Odoo alert)
set -euo pipefail

PROJECT=fabspeed-dw-prod
REGION=us-east4
SA_NAME=sa-reputation-ingest
SA=${SA_NAME}@${PROJECT}.iam.gserviceaccount.com
JOB=reputation-ingest
DS_GOOGLE=raw_reputation
DS_REVIEWSIO=raw_reviewsio
SECRET_WINDSOR=windsor-api-key
SECRET_REVIEWSIO=reviewsio-api-key
GBP_LOCATION_ID=locations/14269931740920111309
REVIEWSIO_STORE=fabspeed.com
MONITOR_FOLDER_ID=1dvO2OHwlJUMEtHO9Il9lTUshT0rd6dMp   # Drive folder "Fabspeed Reputation Monitor"
MONITOR_LOAD_FROM=2026-12-22                           # earlier snapshots were backfilled on 2026-12-21

gcloud config set project "$PROJECT" >/dev/null

setup() {
  gcloud services enable run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com \
    secretmanager.googleapis.com cloudscheduler.googleapis.com drive.googleapis.com

  bq show "$PROJECT:$DS_GOOGLE" >/dev/null 2>&1 ||
    bq mk --dataset --location=US --description="Review platforms and reputation scores" "$PROJECT:$DS_GOOGLE"
  bq show "$PROJECT:$DS_REVIEWSIO" >/dev/null 2>&1 ||
    bq mk --dataset --location=US --description="REVIEWS.io reviews and stats (read-only API job)" "$PROJECT:$DS_REVIEWSIO"

  gcloud iam service-accounts describe "$SA" >/dev/null 2>&1 ||
    gcloud iam service-accounts create "$SA_NAME" --display-name="Reputation ingest" \
      --description="Cloud Run job copying Google reviews, REVIEWS.io and monitor scores into BigQuery"

  gcloud projects add-iam-policy-binding "$PROJECT" \
    --member="serviceAccount:$SA" --role=roles/bigquery.jobUser --condition=None >/dev/null
  for ds in "$DS_GOOGLE" "$DS_REVIEWSIO"; do
    bq query --use_legacy_sql=false --project_id="$PROJECT" \
      "GRANT \`roles/bigquery.dataEditor\` ON SCHEMA \`$PROJECT.$ds\` TO \"serviceAccount:$SA\""
  done

  for s in "$SECRET_WINDSOR" "$SECRET_REVIEWSIO"; do
    gcloud secrets describe "$s" >/dev/null 2>&1 || gcloud secrets create "$s" --replication-policy=automatic
    gcloud secrets add-iam-policy-binding "$s" \
      --member="serviceAccount:$SA" --role=roles/secretmanager.secretAccessor >/dev/null
  done

  echo
  echo "Setup done. Two manual steps, then: bash deploy.sh deploy"
  echo " 1. Secret Manager (console): add a version to '$SECRET_WINDSOR' (Windsor.ai > Account > API key)"
  echo "    and to '$SECRET_REVIEWSIO' (REVIEWS.io dashboard > Integrations > API > API key)."
  echo " 2. Google Drive: share the folder 'Fabspeed Reputation Monitor' with $SA as Viewer."
}

deploy() {
  for s in "$SECRET_WINDSOR" "$SECRET_REVIEWSIO"; do
    if [ -z "$(gcloud secrets versions list "$s" --filter='state=ENABLED' --limit=1 --format='value(name)')" ]; then
      echo "Secret '$s' has no enabled version yet. Add the API key first." >&2
      exit 1
    fi
  done
  gcloud run jobs deploy "$JOB" --source=. \
    --region="$REGION" --service-account="$SA" \
    --set-env-vars="BQ_PROJECT=$PROJECT,BQ_DATASET_GOOGLE=$DS_GOOGLE,BQ_DATASET_REVIEWSIO=$DS_REVIEWSIO,GBP_LOCATION_ID=$GBP_LOCATION_ID,REVIEWSIO_STORE=$REVIEWSIO_STORE,MONITOR_FOLDER_ID=$MONITOR_FOLDER_ID,MONITOR_LOAD_FROM=$MONITOR_LOAD_FROM" \
    --set-secrets="WINDSOR_API_KEY=$SECRET_WINDSOR:latest,REVIEWSIO_API_KEY=$SECRET_REVIEWSIO:latest" \
    --memory=1Gi --cpu=1 --max-retries=1 --tasks=1 --task-timeout=30m
  gcloud run jobs add-iam-policy-binding "$JOB" --region="$REGION" \
    --member="serviceAccount:$SA" --role=roles/run.invoker >/dev/null
  echo
  echo "Deployed. First run: gcloud run jobs execute $JOB --region=$REGION --wait"
}

schedule() {
  # 07:43 Eastern: after the monitor's cloud daily run (07:03) has written its state file.
  local name=reputation-ingest-daily verb=create
  gcloud scheduler jobs describe "$name" --location="$REGION" >/dev/null 2>&1 && verb=update
  gcloud scheduler jobs "$verb" http "$name" --location="$REGION" \
    --schedule="43 7 * * *" --time-zone="America/New_York" \
    --uri="https://run.googleapis.com/v2/projects/$PROJECT/locations/$REGION/jobs/$JOB:run" \
    --http-method=POST --oauth-service-account-email="$SA"
}

alert() {
  local ch
  ch=$(gcloud beta monitoring channels list --filter='labels.email_address="kabeer@fabspeed.com"' \
    --format='value(name)' --limit=1)
  : "${ch:?No email notification channel for kabeer@fabspeed.com; create one in Monitoring > Alerting first}"
  gcloud alpha monitoring policies create \
    --policy-from-file=../../ops/monitoring/reputation-ingest-alert-policy.json --notification-channels="$ch"
}

case "${1:-}" in
  setup) setup ;;
  deploy) deploy ;;
  schedule) schedule ;;
  alert) alert ;;
  *) echo "usage: bash deploy.sh setup|deploy|schedule|alert" >&2; exit 2 ;;
esac
