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
IMAGE="${ACR}.azurecr.io/${APP_NAME}:latest"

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
# Vertex AI needs GCP credentials outside GCP: only switch to it when the key exists
if [[ "$INFERENCE_PROVIDER" == "vertex" && -n "$VERTEX_KEY_B64" ]]; then
  SECRETS+=("gcp-sa-key=${VERTEX_KEY_B64}"); ENVS+=("GCP_SA_KEY_B64=secretref:gcp-sa-key")
  ENVS+=("INFERENCE_PROVIDER=vertex" "GOOGLE_CLOUD_PROJECT=${VERTEX_PROJECT}" "VERTEX_LOCATION=${VERTEX_LOCATION}")
else
  ENVS+=("INFERENCE_PROVIDER=hf")
fi
SECRET_ARGS=()
if [[ ${#SECRETS[@]} -gt 0 ]]; then SECRET_ARGS=(--secrets "${SECRETS[@]}"); fi

if az containerapp show -n "$APP_NAME" -g "$RG" -o none 2>/dev/null; then
  if [[ ${#SECRETS[@]} -gt 0 ]]; then
    az containerapp secret set -n "$APP_NAME" -g "$RG" "${SECRET_ARGS[@]}" -o none
  fi
  az containerapp update -n "$APP_NAME" -g "$RG" --image "$IMAGE" --set-env-vars "${ENVS[@]}" -o none
else
  az containerapp create -n "$APP_NAME" -g "$RG" --environment "$ENV_NAME" \
    --image "$IMAGE" \
    --registry-server "${ACR}.azurecr.io" --registry-username "$ACR_USER" --registry-password "$ACR_PASS" \
    --ingress external --target-port "$APP_PORT" \
    --cpu 0.5 --memory 1.0Gi --min-replicas 0 --max-replicas 1 \
    ${SECRET_ARGS[@]+"${SECRET_ARGS[@]}"} --env-vars "${ENVS[@]}" -o none
fi

echo "Container App URL: https://$(az containerapp show -n "$APP_NAME" -g "$RG" --query properties.configuration.ingress.fqdn -o tsv)"
