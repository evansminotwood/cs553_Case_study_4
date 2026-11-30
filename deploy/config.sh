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
