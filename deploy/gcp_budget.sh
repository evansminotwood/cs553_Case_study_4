#!/usr/bin/env bash
# Create a $5 monthly budget with email alerts at 25/50/90/100% (actual) and 100% (forecast).
# Alerts go to the billing account admins' email by default.
set -euo pipefail
PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null)}"
BILLING_ACCOUNT="${BILLING_ACCOUNT:-$(gcloud billing projects describe "$PROJECT_ID" --format='value(billingAccountName)' | sed 's|billingAccounts/||')}"
gcloud services enable billingbudgets.googleapis.com cloudbilling.googleapis.com
# Budgets API rejects user creds without a quota project (USER_PROJECT_DENIED)
gcloud config set billing/quota_project "$PROJECT_ID"
gcloud billing budgets create \
  --billing-account="$BILLING_ACCOUNT" \
  --display-name="cs553-cs4-free-tier-guard" \
  --budget-amount="${BUDGET_USD:-5}USD" \
  --filter-projects="projects/${PROJECT_ID}" \
  --credit-types-treatment=exclude-all-credits \
  --threshold-rule=percent=0.25 \
  --threshold-rule=percent=0.5 \
  --threshold-rule=percent=0.9 \
  --threshold-rule=percent=1.0 \
  --threshold-rule=percent=1.0,basis=forecasted-spend
gcloud billing budgets list --billing-account="$BILLING_ACCOUNT"
