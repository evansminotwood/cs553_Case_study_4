#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/config.sh"
export AWS_REGION="${AWS_REGION:-us-east-2}" AWS_PAGER=""
CLUSTER="${APP_NAME}-cluster"
aws ecs update-service --cluster "$CLUSTER" --service "$APP_NAME" --desired-count 0 >/dev/null || true
aws ecs delete-service --cluster "$CLUSTER" --service "$APP_NAME" --force >/dev/null || true
aws ecs wait services-inactive --cluster "$CLUSTER" --services "$APP_NAME" || true
aws ecs delete-cluster --cluster "$CLUSTER" >/dev/null || true
aws ecr delete-repository --repository-name "$APP_NAME" --force >/dev/null || true
