# Blackjack Tutor: Case Study 4 (cloud container deployments)

This is the **API product** from Case Study 3: the Case Study 1 Blackjack Tutor, Dockerized,
with Prometheus metrics. It is deployed as a container to GCP Cloud Run, Azure Container Apps,
and AWS ECS (Fargate).

`app.py`, `Dockerfile`, and `entrypoint.sh` come from Case Study 3, reduced to the API product. The image
contains no torch or model weights (~159 MB) and listens on port 7860.

## Changes for the cloud

| Change | Why |
|---|---|
| `requirements-api.txt`: `huggingface_hub>=0.34,<1` → `>=1,<2` | HF now routes `openai/gpt-oss-20b` to the `coreweave` provider, which the 0.x client rejects (`Provider 'coreweave' not supported`). |
| Local-model product removed | Cloud free tiers have no GPU, and the CPU Qwen image is several GB. The CS3 "Use Local Model" and "Simulate Remote Outage" options, the failover to the local container, the `local` Docker build, and `requirements-local.txt` were removed because that container isn't deployed. If the remote model fails, the chat shows a short "temporarily unavailable" message. |
| `HF_TOKEN` comes from each cloud's secret store | It was `secrets.env` on the VM in CS3. Outside a Space, Gradio's "Sign in" logs the visitor in as the owner of `HF_TOKEN`, as in CS3. |
| No nginx gateway, ngrok, Prometheus, or Grafana | Each cloud provides its own HTTPS ingress and a public URL. The `/metrics` (:8000) and node exporter (:9100) ports still run in the container but aren't exposed. |
| Cloud Run `--max-instances 1` | Gradio keeps the login session in process memory, so a second instance would lose it. |

## Extra credit: Vertex AI

With `INFERENCE_PROVIDER=vertex`, which the deploy scripts set, remote inference goes to Vertex AI (`gemini-3.8-flash`)
instead of the Hugging Face API. See [VERTEX_AI.md](VERTEX_AI.md) for the integration and a sample request and response.

## Deploy

Put `HF_TOKEN=hf_...` in `.env` (gitignored). The token needs the **Make calls to Inference Providers** permission.
Each script builds a `linux/amd64` image, pushes it to that cloud's own registry, and stores the token in that cloud's secret store.

| Cloud | Login | Deploy | Cost guard | Tear down |
|---|---|---|---|---|
| GCP Cloud Run | `gcloud auth login && gcloud config set project <ID>` | `deploy/gcp_deploy.sh` | `deploy/gcp_budget.sh` | `deploy/gcp_clean.sh` |
| Azure Container Apps | `az login` | `deploy/azure_deploy.sh` | `ALERT_EMAIL=... deploy/azure_budget.sh` | `deploy/azure_clean.sh` |
| AWS ECS Fargate | `aws login` / `aws configure` | `deploy/aws_deploy.sh` | `ALERT_EMAIL=... deploy/aws_budget.sh` | `deploy/aws_clean.sh` |

Regions: GCP `us-east1`. AWS `us-east-2`, because the account's organization policy denies every other region. Azure `northcentralus`, because Azure for Students only allows `canadacentral`, `northcentralus`, `belgiumcentral`, `norwayeast`, and `swedencentral`.

| Cloud | Registry | Secret | Notes |
|---|---|---|---|
| Cloud Run | Artifact Registry, cleanup policy keeps 1 image (0.5 GB free tier) | Secret Manager | Scales to zero; HTTPS URL |
| Container Apps | ACR Basic (~$0.17/day, not free) | Container Apps secret (`secretref:`) | 0–1 replicas; HTTPS URL |
| ECS (Express Mode, Fargate) | ECR, lifecycle policy keeps 1 image | SSM Parameter Store SecureString | 1 task (0.25 vCPU / 0.5 GB) behind a managed ALB with an HTTPS URL (`*.ecs.us-east-2.on.aws`). `SPACE_HOST` is set to that hostname because the ALB terminates TLS and serves HTTPS only; without it, Gradio's "Sign in" redirect points to `http://` and fails. |

Run locally:

```bash
docker build --platform linux/amd64 -t blackjack-tutor .
docker run --rm -p 7860:7860 --env-file .env blackjack-tutor   # http://localhost:7860
```

## CI/CD (GitHub Action → Cloud Run)

`.github/workflows/deploy-cloud-run.yml` runs on every push to `main` that touches the app.
It builds the image, pushes it to Artifact Registry, deploys it to Cloud Run, and smoke-tests the URL.
It authenticates with Workload Identity Federation, so no JSON key is stored in GitHub.

One-time setup, after `deploy/gcp_deploy.sh` has created the service:

```bash
GITHUB_REPO=evansminotwood/cs553_Case_study_4 deploy/gcp_github_setup.sh
```

Then add the two repo secrets it prints: `GCP_WIF_PROVIDER` and `GCP_DEPLOY_SA`.
