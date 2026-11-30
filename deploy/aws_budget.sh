#!/usr/bin/env bash
# $5 monthly cost budget with email alerts at 50/90/100% actual and 100% forecast.
# Usage: ALERT_EMAIL=you@example.com ./aws_budget.sh
set -euo pipefail
: "${ALERT_EMAIL:?set ALERT_EMAIL}"
export AWS_PAGER=""
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
n() { echo "{\"Notification\":{\"NotificationType\":\"$1\",\"ComparisonOperator\":\"GREATER_THAN\",\"Threshold\":$2,\"ThresholdType\":\"PERCENTAGE\"},\"Subscribers\":[{\"SubscriptionType\":\"EMAIL\",\"Address\":\"$ALERT_EMAIL\"}]}"; }
aws budgets create-budget --account-id "$ACCOUNT_ID" \
  --budget "{\"BudgetName\":\"cs553-cs4-budget\",\"BudgetLimit\":{\"Amount\":\"${BUDGET_USD:-5}\",\"Unit\":\"USD\"},\"TimeUnit\":\"MONTHLY\",\"BudgetType\":\"COST\"}" \
  --notifications-with-subscribers "[$(n ACTUAL 50),$(n ACTUAL 90),$(n ACTUAL 100),$(n FORECASTED 100)]"
aws budgets describe-budgets --account-id "$ACCOUNT_ID" --query 'Budgets[].[BudgetName,BudgetLimit.Amount]' --output table
