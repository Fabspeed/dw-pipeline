#!/usr/bin/env bash
# One-time setup so access to the product review page is a single assignment:
# add a person to the Google group product-reviewers@fabspeed.com.
#
#   bash product_reviewer_setup.sh            # creates roles, group, grants and view authorizations
#
# What the group gets (least privilege; nothing else in the project):
#   project               custom role "Product reviewer"      run queries + call the BigQuery MCP tools
#   quality.product_review_queue          BigQuery Data Viewer  read the queue (one view only)
#   ref.product_catalog / product_fitment /
#   product_review_log / product_change_log  custom role "Product review writer"
#                                         read and change rows; cannot create, delete or alter tables
# The queue view reads staging, marts, ref, raw_odoo and raw_bigcommerce. Instead of giving reviewers
# those datasets, the quality and staging datasets are authorized on them, so the views can read them
# on the reviewer's behalf (BigQuery "authorized datasets").
set -euo pipefail

PROJECT=fabspeed-dw-prod
GROUP=${GROUP:-product-reviewers@fabspeed.com}
DOMAIN=${GROUP#*@}
MEMBER="group:$GROUP"
gcloud config set project "$PROJECT" >/dev/null

echo "== Custom roles"
upsert_role() {  # id, title, description, permissions
  if gcloud iam roles describe "$1" --project="$PROJECT" >/dev/null 2>&1; then
    gcloud iam roles update "$1" --project="$PROJECT" --title="$2" --description="$3" --permissions="$4" --stage=GA --quiet >/dev/null
  else
    gcloud iam roles create "$1" --project="$PROJECT" --title="$2" --description="$3" --permissions="$4" --stage=GA >/dev/null
  fi
  echo "  projects/$PROJECT/roles/$1"
}
MCP_IN_ROLE=1
upsert_role productReviewer "Product reviewer" \
  "Run BigQuery queries through the BigQuery MCP connector (product review page)" \
  "bigquery.jobs.create,mcp.tools.call" 2>/dev/null || {
  # Older projects may not allow the MCP permission in custom roles: use the predefined role for it instead.
  MCP_IN_ROLE=0
  upsert_role productReviewer "Product reviewer" \
    "Run BigQuery queries for the product review page" "bigquery.jobs.create"
}
upsert_role productReviewWriter "Product review writer" \
  "Read and change rows in the product master tables; no table create, delete or schema changes" \
  "bigquery.tables.get,bigquery.tables.getData,bigquery.tables.updateData"

echo "== Group $GROUP"
if gcloud identity groups describe "$GROUP" >/dev/null 2>&1; then
  echo "  exists"
elif gcloud services enable cloudidentity.googleapis.com >/dev/null 2>&1 &&
     gcloud identity groups create "$GROUP" --organization="$DOMAIN" \
       --display-name="Product reviewers" \
       --description="Access to the Fabspeed product review page (BigQuery)" >/dev/null 2>&1; then
  echo "  created"
else
  echo "  Could not create the group from here (needs Google Workspace groups admin)."
  echo "  Create $GROUP in admin.google.com (Directory > Groups), then re-run this script."
  exit 1
fi

echo "== Grants"
gcloud projects add-iam-policy-binding "$PROJECT" --member="$MEMBER" \
  --role="projects/$PROJECT/roles/productReviewer" --condition=None >/dev/null
echo "  project: Product reviewer"
if [ "$MCP_IN_ROLE" = 0 ]; then
  gcloud projects add-iam-policy-binding "$PROJECT" --member="$MEMBER" --role=roles/mcp.toolUser --condition=None >/dev/null
  echo "  project: MCP Tool User"
fi
bq add-iam-policy-binding --member="$MEMBER" --role=roles/bigquery.dataViewer \
  "$PROJECT:quality.product_review_queue" >/dev/null
echo "  quality.product_review_queue: Data Viewer"
for t in product_catalog product_fitment product_review_log product_change_log; do
  bq add-iam-policy-binding --member="$MEMBER" --role="projects/$PROJECT/roles/productReviewWriter" \
    "$PROJECT:ref.$t" >/dev/null
  echo "  ref.$t: Product review writer"
done

echo "== Authorized datasets (views read sources for the viewer)"
python3 - "$PROJECT" <<'PY'
import sys
from google.cloud import bigquery
project = sys.argv[1]
client = bigquery.Client(project=project)
# source dataset -> datasets whose views may read it
plan = {
    "staging": ["quality", "staging"],
    "marts": ["quality", "staging"],
    "ref": ["quality", "staging"],
    "raw_odoo": ["staging"],
    "raw_bigcommerce": ["staging"],
}
for source, readers in plan.items():
    ds = client.get_dataset(f"{project}.{source}")
    entries = list(ds.access_entries)
    have = {(e.entity_id or {}).get("dataset", {}).get("datasetId") for e in entries if e.entity_type == "dataset"}
    added = []
    for r in readers:
        if r in have:
            continue
        entries.append(bigquery.AccessEntry(None, "dataset", {
            "dataset": {"projectId": project, "datasetId": r}, "targetTypes": ["VIEWS"]}))
        added.append(r)
    if added:
        ds.access_entries = entries
        client.update_dataset(ds, ["access_entries"])
    print(f"  {source}: views in {', '.join(readers)} authorized" + ("" if added else " (already)"))
PY

echo
echo "Done. To give someone access: add them to $GROUP (admin.google.com > Groups, or"
echo "  gcloud identity groups memberships add --group-email=$GROUP --member-email=person@fabspeed.com )"
echo "Changes can take a few minutes to apply."
