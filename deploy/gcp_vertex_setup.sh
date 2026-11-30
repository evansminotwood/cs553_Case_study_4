#!/usr/bin/env bash
# One-time: let the app call Vertex AI from all three clouds.
# - Cloud Run: its runtime service account gets roles/aiplatform.user (no key needed).
# - Azure / AWS: a dedicated service account key, saved to gcp-vertex-key.json
#   (gitignored); the deploy scripts store it in each cloud's secret store.
set -euo pipefail
source "$(dirname "$0")/config.sh"
PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}"
PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"
SA="vertex-invoker@${PROJECT_ID}.iam.gserviceaccount.com"
KEY_FILE="${ROOT_DIR}/gcp-vertex-key.json"

gcloud services enable aiplatform.googleapis.com
gcloud projects add-iam-policy-binding "$PROJECT_ID" --condition=None -q >/dev/null \
  --member "serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com" --role roles/aiplatform.user

gcloud iam service-accounts describe "$SA" >/dev/null 2>&1 || \
  gcloud iam service-accounts create vertex-invoker --display-name "Vertex AI caller (Azure/AWS deployments)"
gcloud projects add-iam-policy-binding "$PROJECT_ID" --condition=None -q >/dev/null \
  --member "serviceAccount:${SA}" --role roles/aiplatform.user

echo "Vertex AI ready for Cloud Run."
if [[ ! -f "$KEY_FILE" ]]; then
  echo "For Azure/AWS, create the key yourself (a long-lived credential; keep it private):"
  echo "  gcloud iam service-accounts keys create \"$KEY_FILE\" --iam-account \"$SA\" && chmod 600 \"$KEY_FILE\""
fi
