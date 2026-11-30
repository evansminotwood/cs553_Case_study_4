#!/usr/bin/env bash
# One-time: let the app call Vertex AI from all three clouds, with no keys anywhere.
# - Cloud Run: its runtime service account gets roles/aiplatform.user.
# - AWS / Azure: Workload Identity Federation. The ECS task role / Container App managed
#   identity is exchanged at Google STS for a token impersonating the vertex-invoker SA.
# Usage: AZURE_MI_PRINCIPAL_ID=<user-assigned identity principal id> AZURE_TENANT_ID=<tenant> AWS_ACCOUNT_ID=<id> ./gcp_vertex_setup.sh
set -euo pipefail
source "$(dirname "$0")/config.sh"
: "${AWS_ACCOUNT_ID:?}" "${AZURE_TENANT_ID:?}" "${AZURE_MI_PRINCIPAL_ID:?}"
PROJECT_ID="$VERTEX_PROJECT"
PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"
POOL_PATH="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}"

gcloud services enable aiplatform.googleapis.com iam.googleapis.com iamcredentials.googleapis.com sts.googleapis.com \
  --project "$PROJECT_ID"
bind() { gcloud projects add-iam-policy-binding "$PROJECT_ID" --condition=None -q --member "$1" --role "$2" >/dev/null; }

# Cloud Run (ADC)
bind "serviceAccount:${PROJECT_NUMBER}-compute@developer.gserviceaccount.com" roles/aiplatform.user

# Service account the federated workloads impersonate
gcloud iam service-accounts describe "$VERTEX_SA" --project "$PROJECT_ID" >/dev/null 2>&1 || \
  gcloud iam service-accounts create "${VERTEX_SA%%@*}" --project "$PROJECT_ID" --display-name "Vertex AI caller (Azure/AWS, keyless)"
bind "serviceAccount:${VERTEX_SA}" roles/aiplatform.user

gcloud iam workload-identity-pools describe "$WIF_POOL" --project "$PROJECT_ID" --location global >/dev/null 2>&1 || \
  gcloud iam workload-identity-pools create "$WIF_POOL" --project "$PROJECT_ID" --location global --display-name "Azure + AWS workloads"

provider() {  # name, then create-* args; updates the provider if it already exists
  local name="$1" verb="$2"; shift 2
  if gcloud iam workload-identity-pools providers describe "$name" --project "$PROJECT_ID" --location global \
      --workload-identity-pool "$WIF_POOL" >/dev/null 2>&1; then
    verb="update-${verb#create-}"
  fi
  gcloud iam workload-identity-pools providers "$verb" "$name" "$@" --project "$PROJECT_ID" --location global \
    --workload-identity-pool "$WIF_POOL"
}
impersonator() {
  gcloud iam service-accounts add-iam-policy-binding "$VERTEX_SA" --project "$PROJECT_ID" -q >/dev/null \
    --role roles/iam.workloadIdentityUser --member "$1"
}

# AWS: only the blackjack-tutor ECS task role in this account
provider aws-ecs create-aws --account-id "$AWS_ACCOUNT_ID" \
  --attribute-mapping "google.subject=assertion.arn,attribute.aws_role=assertion.arn.extract('assumed-role/{role}/')" \
  --attribute-condition "assertion.arn.startsWith('arn:aws:sts::${AWS_ACCOUNT_ID}:assumed-role/${AWS_TASK_ROLE}/')"
impersonator "principalSet://iam.googleapis.com/${POOL_PATH}/attribute.aws_role/${AWS_TASK_ROLE}"

# Azure: only the Container App's managed identity. Managed-identity tokens for
# api://AzureADTokenExchange are v2: issuer login.microsoftonline.com/<tenant>/v2.0 and audience
# fb60f99c-... (the AzureADTokenExchange app ID) rather than the api:// URI.
provider azure-v2 create-oidc --issuer-uri "https://login.microsoftonline.com/${AZURE_TENANT_ID}/v2.0" \
  --allowed-audiences "api://AzureADTokenExchange,fb60f99c-7a34-4190-8149-302f77469936" \
  --attribute-mapping "google.subject=assertion.sub" \
  --attribute-condition "assertion.sub == '${AZURE_MI_PRINCIPAL_ID}'"
impersonator "principal://iam.googleapis.com/${POOL_PATH}/subject/${AZURE_MI_PRINCIPAL_ID}"

echo "Vertex AI ready: Cloud Run (ADC), AWS + Azure (keyless federation via ${WIF_POOL})."
