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

SECRET_ARGS=(); ENV_ARGS=()
if [[ -n "$HF_TOKEN" ]]; then
  SECRET_ARGS=(--secrets "hf-token=${HF_TOKEN}")
  ENV_ARGS=(--env-vars "HF_TOKEN=secretref:hf-token")
fi

if az containerapp show -n "$APP_NAME" -g "$RG" -o none 2>/dev/null; then
  if [[ -n "$HF_TOKEN" ]]; then
    az containerapp secret set -n "$APP_NAME" -g "$RG" "${SECRET_ARGS[@]}" -o none
  fi
  az containerapp update -n "$APP_NAME" -g "$RG" --image "$IMAGE" ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} -o none
else
  az containerapp create -n "$APP_NAME" -g "$RG" --environment "$ENV_NAME" \
    --image "$IMAGE" \
    --registry-server "${ACR}.azurecr.io" --registry-username "$ACR_USER" --registry-password "$ACR_PASS" \
    --ingress external --target-port "$APP_PORT" \
    --cpu 0.5 --memory 1.0Gi --min-replicas 0 --max-replicas 1 \
    ${SECRET_ARGS[@]+"${SECRET_ARGS[@]}"} ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} -o none
fi

echo "Container App URL: https://$(az containerapp show -n "$APP_NAME" -g "$RG" --query properties.configuration.ingress.fqdn -o tsv)"
