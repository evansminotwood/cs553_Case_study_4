# Shared settings for all deploy scripts. Override any of these via env vars.
_ENV_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/.env"
# shellcheck disable=SC1090
[[ -f "$_ENV_FILE" ]] && { set -a; source "$_ENV_FILE"; set +a; }
APP_NAME="${APP_NAME:-blackjack-tutor}"
APP_PORT=7860
# Optional server-side HF token (needs "Make calls to Inference Providers").
# If set, visitors can chat without pasting their own token.
HF_TOKEN="${HF_TOKEN:-}"
# Repo root (folder containing the Dockerfile)
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Extra credit: remote inference via Vertex AI (set INFERENCE_PROVIDER=hf to use Hugging Face)
INFERENCE_PROVIDER="${INFERENCE_PROVIDER:-vertex}"
VERTEX_PROJECT="${VERTEX_PROJECT:-cs553-cs4-516318}"
VERTEX_LOCATION="${VERTEX_LOCATION:-global}"
VERTEX_PROJECT_NUMBER="${VERTEX_PROJECT_NUMBER:-427281975757}"
# Keyless access from Azure/AWS (Workload Identity Federation, see deploy/gcp_vertex_setup.sh)
VERTEX_SA="vertex-invoker@${VERTEX_PROJECT}.iam.gserviceaccount.com"
WIF_POOL="cloud-workloads"
WIF_AUDIENCE_PREFIX="//iam.googleapis.com/projects/${VERTEX_PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/providers"
AWS_TASK_ROLE="${APP_NAME}-task-role"
AZURE_WIF_PROVIDER="${AZURE_WIF_PROVIDER:-azure-v2}"
