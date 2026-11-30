#!/usr/bin/env bash
# $10 monthly cost budget on the subscription with email alerts at 50/90/100%.
# Usage: ALERT_EMAIL=you@example.com ./azure_budget.sh
set -euo pipefail
: "${ALERT_EMAIL:?set ALERT_EMAIL}"
SUB_ID="$(az account show --query id -o tsv)"
START="$(date -u +%Y-%m-01)"
END="$(date -u -v+1y +%Y-%m-01 2>/dev/null || date -u -d '+1 year' +%Y-%m-01)"
mk() { echo "{\"enabled\":true,\"operator\":\"GreaterThan\",\"threshold\":$1,\"contactEmails\":[\"$ALERT_EMAIL\"]${2:+,\"thresholdType\":\"$2\"}}"; }
BODY=$(cat <<JSON
{"properties":{"category":"Cost","amount":${BUDGET_USD:-10},"timeGrain":"Monthly",
 "timePeriod":{"startDate":"${START}T00:00:00Z","endDate":"${END}T00:00:00Z"},
 "notifications":{"actual50":$(mk 50),"actual90":$(mk 90),"actual100":$(mk 100),"forecast100":$(mk 100 Forecasted)}}}
JSON
)
az rest --method put \
  --url "https://management.azure.com/subscriptions/${SUB_ID}/providers/Microsoft.Consumption/budgets/cs553-cs4-budget?api-version=2023-05-01" \
  --body "$BODY" --query "{name:name,amount:properties.amount}" -o table
