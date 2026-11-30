#!/usr/bin/env bash
# Build the image, push to Artifact Registry, deploy to Cloud Run.
# Prereq: gcloud auth login && gcloud config set project <PROJECT_ID>
set -euo pipefail
source "$(dirname "$0")/config.sh"

PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}"
REGION="${GCP_REGION:-us-east1}"
REPO="${APP_NAME}"
IMAGE="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPO}/${APP_NAME}:latest"

gcloud services enable run.googleapis.com artifactregistry.googleapis.com secretmanager.googleapis.com cloudresourcemanager.googleapis.com

gcloud artifacts repositories describe "$REPO" --location "$REGION" >/dev/null 2>&1 || \
  gcloud artifacts repositories create "$REPO" --repository-format=docker --location "$REGION"
# Keep only the newest image so storage stays inside the 0.5 GB free tier
gcloud artifacts repositories set-cleanup-policies "$REPO" --location "$REGION" --no-dry-run \
  --policy=<(echo '[{"name":"keep-latest","action":{"type":"Keep"},"mostRecentVersions":{"keepCount":1}},{"name":"delete-old","action":{"type":"Delete"},"condition":{"tagState":"ANY"}}]')

gcloud auth configure-docker "${REGION}-docker.pkg.dev" --quiet
docker build --platform linux/amd64 --build-arg PRODUCT=api -t "$IMAGE" "$ROOT_DIR"
docker push "$IMAGE"

SECRET_ARGS=()
if [[ -n "$HF_TOKEN" ]]; then
  if gcloud secrets describe hf-token >/dev/null 2>&1; then
    printf %s "$HF_TOKEN" | gcloud secrets versions add hf-token --data-file=-
  else
    printf %s "$HF_TOKEN" | gcloud secrets create hf-token --data-file=-
  fi
  PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"
  gcloud secrets add-iam-policy-binding hf-token --quiet \
    --member="serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com" \
    --role=roles/secretmanager.secretAccessor >/dev/null
  SECRET_ARGS=(--set-secrets "HF_TOKEN=hf-token:latest")
fi

gcloud run deploy "$APP_NAME" \
  --image "$IMAGE" --region "$REGION" \
  --port "$APP_PORT" --cpu 1 --memory 512Mi \
  --min-instances 0 --max-instances 1 \
  --allow-unauthenticated ${SECRET_ARGS[@]+"${SECRET_ARGS[@]}"} \
  --update-env-vars "INFERENCE_PROVIDER=${INFERENCE_PROVIDER},GOOGLE_CLOUD_PROJECT=${VERTEX_PROJECT},VERTEX_LOCATION=${VERTEX_LOCATION}"

echo "Cloud Run URL: $(gcloud run services describe "$APP_NAME" --region "$REGION" --format='value(status.url)')"
