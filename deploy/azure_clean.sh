#!/usr/bin/env bash
# Deletes the whole resource group (Container App, environment, ACR, logs).
set -euo pipefail
az group delete -n "${AZ_RG:-cs553-cs4-rg}" --yes --no-wait
