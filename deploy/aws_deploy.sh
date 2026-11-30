#!/usr/bin/env bash
# Build the image, push to ECR, run it as an ECS Express Mode service (HTTPS URL, managed ALB).
# Prereq: aws configure (or aws configure sso / aws login) with an admin-capable user
set -euo pipefail
source "$(dirname "$0")/config.sh"

export AWS_REGION="${AWS_REGION:-us-east-2}"
export AWS_PAGER=""
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
IMAGE="${REGISTRY}/${APP_NAME}:latest"
CLUSTER="${APP_NAME}-cluster"
EXEC_ROLE="ecsTaskExecutionRole"

# --- ECR: repo + push (lifecycle keeps 1 image -> stays under 500 MB free tier) ---
aws ecr describe-repositories --repository-names "$APP_NAME" >/dev/null 2>&1 || \
  aws ecr create-repository --repository-name "$APP_NAME" >/dev/null
aws ecr put-lifecycle-policy --repository-name "$APP_NAME" --lifecycle-policy-text \
  '{"rules":[{"rulePriority":1,"selection":{"tagStatus":"any","countType":"imageCountMoreThan","countNumber":1},"action":{"type":"expire"}}]}' >/dev/null
aws ecr get-login-password | docker login --username AWS --password-stdin "$REGISTRY"
docker build --platform linux/amd64 --build-arg PRODUCT=api --provenance=false -t "$IMAGE" "$ROOT_DIR"
docker push "$IMAGE"

# --- IAM: task execution role (pull from ECR, write logs, read SSM secret) ---
if ! aws iam get-role --role-name "$EXEC_ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$EXEC_ROLE" --assume-role-policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ecs-tasks.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  aws iam attach-role-policy --role-name "$EXEC_ROLE" \
    --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
  sleep 10  # IAM propagation
fi

SECRETS=()
ssm_secret() {  # store $2 in SSM as SecureString and expose it to the container as env var $1
  aws ssm put-parameter --name "/${APP_NAME}/$1" --type SecureString --value "$2" --overwrite >/dev/null
  SECRETS+=("{\"name\":\"$1\",\"valueFrom\":\"arn:aws:ssm:${AWS_REGION}:${ACCOUNT_ID}:parameter/${APP_NAME}/$1\"}")
}
if [[ -n "$HF_TOKEN" ]]; then ssm_secret HF_TOKEN "$HF_TOKEN"; fi
# Vertex AI needs GCP credentials outside GCP: only switch to it when the key exists
VERTEX_ENV=""
if [[ "$INFERENCE_PROVIDER" == "vertex" && -n "$VERTEX_KEY_B64" ]]; then
  ssm_secret GCP_SA_KEY_B64 "$VERTEX_KEY_B64"
  VERTEX_ENV=",{\"name\":\"INFERENCE_PROVIDER\",\"value\":\"vertex\"},{\"name\":\"GOOGLE_CLOUD_PROJECT\",\"value\":\"${VERTEX_PROJECT}\"},{\"name\":\"VERTEX_LOCATION\",\"value\":\"${VERTEX_LOCATION}\"}"
fi
SECRETS_JSON="[$(IFS=,; echo "${SECRETS[*]-}")]"
if [[ ${#SECRETS[@]} -gt 0 ]]; then
  aws iam put-role-policy --role-name "$EXEC_ROLE" --policy-name "${APP_NAME}-ssm" --policy-document \
    "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"ssm:GetParameters\",\"Resource\":\"arn:aws:ssm:${AWS_REGION}:${ACCOUNT_ID}:parameter/${APP_NAME}/*\"}]}"
fi

# --- Infrastructure role: lets ECS Express Mode create the ALB, target group, SGs, autoscaling ---
INFRA_ROLE="ecsInfrastructureRoleForExpressServices"
if ! aws iam get-role --role-name "$INFRA_ROLE" >/dev/null 2>&1; then
  aws iam create-role --role-name "$INFRA_ROLE" --assume-role-policy-document \
    '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ecs.amazonaws.com"},"Action":"sts:AssumeRole"}]}' >/dev/null
  aws iam attach-role-policy --role-name "$INFRA_ROLE" \
    --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSInfrastructureRoleforExpressGatewayServices
  sleep 15  # IAM propagation
fi

# --- Logs + cluster ---
aws logs create-log-group --log-group-name "/ecs/${APP_NAME}" 2>/dev/null || true
aws logs put-retention-policy --log-group-name "/ecs/${APP_NAME}" --retention-in-days 7
aws ecs create-cluster --cluster-name "$CLUSTER" >/dev/null

# --- ECS Express Mode service: HTTPS URL (*.ecs.<region>.on.aws) behind a managed ALB ---
# SPACE_HOST: the ALB terminates TLS, so Gradio's mock "Sign in" would redirect to http://
# (which the ALB doesn't serve). With SPACE_HOST set, Gradio builds https://$SPACE_HOST/login/callback.
container_json() {
  local env="[{\"name\":\"SPACE_HOST\",\"value\":\"${1:-}\"}${VERTEX_ENV}]"
  echo "{\"image\":\"${IMAGE}\",\"containerPort\":${APP_PORT},
   \"awsLogsConfiguration\":{\"logGroup\":\"/ecs/${APP_NAME}\",\"logStreamPrefix\":\"ecs\"},
   \"environment\":${env},\"secrets\":${SECRETS_JSON}}"
}
endpoint_host() {
  aws ecs describe-express-gateway-service --service-arn "$SERVICE_ARN" \
    --query 'service.activeConfigurations[0].ingressPaths[0].endpoint' --output text 2>/dev/null | sed 's|^https://||'
}
SERVICE_ARN="arn:aws:ecs:${AWS_REGION}:${ACCOUNT_ID}:service/${CLUSTER}/${APP_NAME}"
if aws ecs describe-express-gateway-service --service-arn "$SERVICE_ARN" >/dev/null 2>&1; then
  aws ecs update-express-gateway-service --service-arn "$SERVICE_ARN" --primary-container "$(container_json "$(endpoint_host)")" >/dev/null
else
  aws ecs create-express-gateway-service --cluster "$CLUSTER" --service-name "$APP_NAME" \
    --execution-role-arn "arn:aws:iam::${ACCOUNT_ID}:role/${EXEC_ROLE}" \
    --infrastructure-role-arn "arn:aws:iam::${ACCOUNT_ID}:role/${INFRA_ROLE}" \
    --primary-container "$(container_json)" --health-check-path "/" \
    --cpu 256 --memory 512 \
    --scaling-target '{"minTaskCount":1,"maxTaskCount":1}' >/dev/null
  # The URL only exists after creation; redeploy once with SPACE_HOST set to it.
  aws ecs wait services-stable --cluster "$CLUSTER" --services "$APP_NAME"
  aws ecs update-express-gateway-service --service-arn "$SERVICE_ARN" --primary-container "$(container_json "$(endpoint_host)")" >/dev/null
fi

echo "Waiting for service to become stable (a few minutes)..."
aws ecs wait services-stable --cluster "$CLUSTER" --services "$APP_NAME"
echo "ECS Express URL: https://$(endpoint_host)"
