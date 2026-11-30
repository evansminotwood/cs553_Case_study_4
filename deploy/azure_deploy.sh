#!/usr/bin/env bash
# Build the image, push to Azure Container Registry, deploy to Azure Container Apps.
# Prereq: az login (and `az account set -s <subscription>` if you have several)
set -euo pipefail
source "$(dirname "$0")/config.sh"

# Azure for Students only allows: canadacentral northcentralus belgiumcentral norwayeast swedencentral
LOCATION="${AZ_LOCATION:-northcentralus}"
RG="${AZ_RG:-cs553-cs4-rg}"
ENV_NAME="${APP_NAME}-env"
SUB_ID="$(az account show --query id -o tsv)"
# ACR names must be globally unique, alphanumeric only
ACR="${AZ_ACR:-cs553cs4$(echo -n "$SUB_ID" | shasum | cut -c1-8)}"
# Unique tag per build: the Express environment keeps serving the image it already resolved for ":latest"
IMAGE="${ACR}.azurecr.io/${APP_NAME}:$(date -u +%Y%m%d%H%M%S)"

az extension add --name containerapp --upgrade --only-show-errors
for ns in Microsoft.App Microsoft.OperationalInsights Microsoft.ContainerRegistry; do
  az provider register --namespace "$ns" --wait
done

az group create -n "$RG" -l "$LOCATION" -o none
az acr show -n "$ACR" -o none 2>/dev/null || az acr create -n "$ACR" -g "$RG" --sku Basic --admin-enabled true -o none

az acr login -n "$ACR"
docker build --platform linux/amd64 --build-arg PRODUCT=api -t "$IMAGE" "$ROOT_DIR"
docker push "$IMAGE"

az containerapp env show -n "$ENV_NAME" -g "$RG" -o none 2>/dev/null || \
  az containerapp env create -n "$ENV_NAME" -g "$RG" -l "$LOCATION" -o none

ACR_USER="$(az acr credential show -n "$ACR" --query username -o tsv)"
ACR_PASS="$(az acr credential show -n "$ACR" --query 'passwords[0].value' -o tsv)"

SECRETS=(); ENVS=()
if [[ -n "$HF_TOKEN" ]]; then
  SECRETS+=("hf-token=${HF_TOKEN}"); ENVS+=("HF_TOKEN=secretref:hf-token")
fi
# Vertex AI, keyless: the app's managed identity is federated to GCP (deploy/gcp_vertex_setup.sh).
# Express environments only support user-assigned identities.
IDENTITY_NAME="${APP_NAME}-id"
az identity show -n "$IDENTITY_NAME" -g "$RG" -o none 2>/dev/null || \
  az identity create -n "$IDENTITY_NAME" -g "$RG" -l "$LOCATION" -o none
IDENTITY_ID="$(az identity show -n "$IDENTITY_NAME" -g "$RG" --query id -o tsv)"
IDENTITY_CLIENT_ID="$(az identity show -n "$IDENTITY_NAME" -g "$RG" --query clientId -o tsv)"
if [[ "$INFERENCE_PROVIDER" == "vertex" ]]; then
  ENVS+=("INFERENCE_PROVIDER=vertex" "GOOGLE_CLOUD_PROJECT=${VERTEX_PROJECT}" "VERTEX_LOCATION=${VERTEX_LOCATION}"
         "GCP_WIF_SOURCE=azure" "GCP_WIF_AUDIENCE=${WIF_AUDIENCE_PREFIX}/${AZURE_WIF_PROVIDER}"
         "GCP_WIF_SERVICE_ACCOUNT=${VERTEX_SA}" "AZURE_CLIENT_ID=${IDENTITY_CLIENT_ID}")
else
  ENVS+=("INFERENCE_PROVIDER=hf")
fi
SECRET_ARGS=()
if [[ ${#SECRETS[@]} -gt 0 ]]; then SECRET_ARGS=(--secrets "${SECRETS[@]}"); fi

if az containerapp show -n "$APP_NAME" -g "$RG" -o none 2>/dev/null; then
  if [[ ${#SECRETS[@]} -gt 0 ]]; then
    az containerapp secret set -n "$APP_NAME" -g "$RG" "${SECRET_ARGS[@]}" -o none
  fi
  az containerapp identity assign -n "$APP_NAME" -g "$RG" --user-assigned "$IDENTITY_ID" -o none
  az containerapp update -n "$APP_NAME" -g "$RG" --image "$IMAGE" --set-env-vars "${ENVS[@]}" -o none
else
  az containerapp create -n "$APP_NAME" -g "$RG" --environment "$ENV_NAME" \
    --image "$IMAGE" \
    --registry-server "${ACR}.azurecr.io" --registry-username "$ACR_USER" --registry-password "$ACR_PASS" \
    --ingress external --target-port "$APP_PORT" \
    --cpu 0.5 --memory 1.0Gi --min-replicas 0 --max-replicas 1 --user-assigned "$IDENTITY_ID" \
    ${SECRET_ARGS[@]+"${SECRET_ARGS[@]}"} --env-vars "${ENVS[@]}" -o none
fi

echo "Container App URL: https://$(az containerapp show -n "$APP_NAME" -g "$RG" --query properties.configuration.ingress.fqdn -o tsv)"
