#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/config.sh"
export AWS_REGION="${AWS_REGION:-us-east-2}" AWS_PAGER=""
CLUSTER="${APP_NAME}-cluster"
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
# Deleting the Express service also removes the ALB, target group, and security groups it created
aws ecs delete-express-gateway-service \
  --service-arn "arn:aws:ecs:${AWS_REGION}:${ACCOUNT_ID}:service/${CLUSTER}/${APP_NAME}" >/dev/null || true
aws ecs wait services-inactive --cluster "$CLUSTER" --services "$APP_NAME" || true
aws ecs delete-cluster --cluster "$CLUSTER" >/dev/null || true
aws ecr delete-repository --repository-name "$APP_NAME" --force >/dev/null || true
