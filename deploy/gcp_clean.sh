#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/config.sh"
REGION="${GCP_REGION:-us-central1}"
gcloud run services delete "$APP_NAME" --region "$REGION" --quiet
gcloud artifacts repositories delete "$APP_NAME" --location "$REGION" --quiet
