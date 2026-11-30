#!/usr/bin/env bash
# Build the image, push to ECR, run it as an ECS Fargate service with a public IP.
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

SECRETS_JSON="[]"
if [[ -n "$HF_TOKEN" ]]; then
  aws ssm put-parameter --name "/${APP_NAME}/HF_TOKEN" --type SecureString --value "$HF_TOKEN" --overwrite >/dev/null
  aws iam put-role-policy --role-name "$EXEC_ROLE" --policy-name "${APP_NAME}-ssm" --policy-document \
    "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"ssm:GetParameters\",\"Resource\":\"arn:aws:ssm:${AWS_REGION}:${ACCOUNT_ID}:parameter/${APP_NAME}/*\"}]}"
  SECRETS_JSON="[{\"name\":\"HF_TOKEN\",\"valueFrom\":\"arn:aws:ssm:${AWS_REGION}:${ACCOUNT_ID}:parameter/${APP_NAME}/HF_TOKEN\"}]"
fi

# --- Logs + cluster + task definition ---
aws logs create-log-group --log-group-name "/ecs/${APP_NAME}" 2>/dev/null || true
aws logs put-retention-policy --log-group-name "/ecs/${APP_NAME}" --retention-in-days 7
aws ecs create-cluster --cluster-name "$CLUSTER" >/dev/null

TASK_DEF=$(cat <<JSON
{"family":"${APP_NAME}","networkMode":"awsvpc","requiresCompatibilities":["FARGATE"],
 "cpu":"256","memory":"512",
 "runtimePlatform":{"cpuArchitecture":"X86_64","operatingSystemFamily":"LINUX"},
 "executionRoleArn":"arn:aws:iam::${ACCOUNT_ID}:role/${EXEC_ROLE}",
 "containerDefinitions":[{"name":"${APP_NAME}","image":"${IMAGE}","essential":true,
   "portMappings":[{"containerPort":${APP_PORT},"protocol":"tcp"}],
   "secrets":${SECRETS_JSON},
   "logConfiguration":{"logDriver":"awslogs","options":{"awslogs-group":"/ecs/${APP_NAME}","awslogs-region":"${AWS_REGION}","awslogs-stream-prefix":"ecs"}}}]}
JSON
)
TASK_ARN=$(aws ecs register-task-definition --cli-input-json "$TASK_DEF" --query taskDefinition.taskDefinitionArn --output text)

# --- Networking: default VPC, public subnets, SG open on the app port ---
VPC_ID=$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)
[[ "$VPC_ID" == "None" ]] && VPC_ID=$(aws ec2 create-default-vpc --query Vpc.VpcId --output text)
SUBNETS=$(aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" Name=default-for-az,Values=true --query 'Subnets[].SubnetId' --output text | tr '\t' ',')
SG_ID=$(aws ec2 describe-security-groups --filters Name=vpc-id,Values="$VPC_ID" Name=group-name,Values="${APP_NAME}-sg" --query 'SecurityGroups[0].GroupId' --output text)
if [[ "$SG_ID" == "None" ]]; then
  SG_ID=$(aws ec2 create-security-group --group-name "${APP_NAME}-sg" --description "${APP_NAME} public port" --vpc-id "$VPC_ID" --query GroupId --output text)
  aws ec2 authorize-security-group-ingress --group-id "$SG_ID" --protocol tcp --port "$APP_PORT" --cidr 0.0.0.0/0 >/dev/null
fi

# --- Service ---
STATUS=$(aws ecs describe-services --cluster "$CLUSTER" --services "$APP_NAME" --query 'services[0].status' --output text 2>/dev/null || echo NONE)
if [[ "$STATUS" == "ACTIVE" ]]; then
  aws ecs update-service --cluster "$CLUSTER" --service "$APP_NAME" --task-definition "$TASK_ARN" --force-new-deployment >/dev/null
else
  aws ecs create-service --cluster "$CLUSTER" --service-name "$APP_NAME" \
    --task-definition "$TASK_ARN" --desired-count 1 --launch-type FARGATE \
    --network-configuration "awsvpcConfiguration={subnets=[${SUBNETS}],securityGroups=[${SG_ID}],assignPublicIp=ENABLED}" >/dev/null
fi

echo "Waiting for service to become stable (a few minutes)..."
aws ecs wait services-stable --cluster "$CLUSTER" --services "$APP_NAME"
TASK=$(aws ecs list-tasks --cluster "$CLUSTER" --service-name "$APP_NAME" --desired-status RUNNING --query 'taskArns[0]' --output text)
ENI=$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$TASK" --query "tasks[0].attachments[0].details[?name=='networkInterfaceId'].value" --output text)
IP=$(aws ec2 describe-network-interfaces --network-interface-ids "$ENI" --query 'NetworkInterfaces[0].Association.PublicIp' --output text)
echo "ECS URL: http://${IP}:${APP_PORT}"
