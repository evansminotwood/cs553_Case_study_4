# Extra credit: Vertex AI as the inference provider

With `INFERENCE_PROVIDER=vertex`, the API product sends its remote inference requests to
**Vertex AI**, using **Gemini `gemini-3.8-flash`** in location `global` of project `cs553-cs4-516318`,
instead of the Hugging Face Inference API. Gemini's reply streams back into the chat. The answer header
reads **`[Remote API — Vertex AI gemini-3.8-flash]`**, so you can see which provider produced it.

## How it is integrated (`app.py`)

| Piece | What it does |
|---|---|
| `INFERENCE_PROVIDER`, `VERTEX_MODEL`, `GOOGLE_CLOUD_PROJECT`, `VERTEX_LOCATION` env vars | Select the provider and the model. The default stays `hf`, so the CS3 behavior is unchanged. |
| `_get_vertex_client()` | Creates `google.genai.Client(vertexai=True, …)`, following the course's `vertex_ai_demo.py`. On Cloud Run it authenticates as the service's runtime service account (Application Default Credentials). |
| `_federated_gcp_credentials()` | Azure and AWS have no GCP identity, so they use keyless **Workload Identity Federation**. The workload's own cloud identity is exchanged at Google STS for a token that impersonates the `vertex-invoker` service account. google-auth can't read ECS task credentials or the Container Apps identity endpoint on its own, so two small suppliers fetch them: the ECS task-role credentials from `169.254.170.2`, and the managed-identity token for `api://AzureADTokenExchange` from `IDENTITY_ENDPOINT`. |
| `_vertex_stream()` | Converts the chat history to Gemini `Content` objects (system message → `system_instruction`, `assistant` → `model`). It calls `generate_content_stream` with the UI's temperature, top-p, and max tokens, using `thinking_level=LOW`, and yields text chunks. |
| `respond()` | Uses the same streaming loop, Prometheus metrics, and failover as before; only the token source changes. In Vertex mode no Hugging Face sign-in is required. |

Dependency: `google-genai>=2.30,<3`. The 3.x releases require Python 3.11, and the CS3 image uses `python:3.10-slim`.

**Thinking budget fix.** Gemini 3's thinking tokens count against `max_output_tokens`. Even at `LOW`, thinking used
245 of 256 tokens, which cut the answer to one fragment (`finish_reason=MAX_TOKENS`). `MINIMAL` is not supported
by this model. The app therefore requests `max_tokens + 2048` tokens, so the slider effectively sets the answer length.

## Cloud setup

No keys exist anywhere. The project's organization policy (`iam.disableServiceAccountKeyCreation`) forbids
service account keys, so the Azure and AWS deployments use federation.

- `deploy/gcp_vertex_setup.sh` does the following:
  - Enables Vertex AI and grants `roles/aiplatform.user` to the Cloud Run runtime service account and to `vertex-invoker`.
  - Creates the `cloud-workloads` identity pool with these providers:
    - **`aws-ecs`**: an AWS provider for account `277416467085`. Its condition allows only the `blackjack-tutor-task-role` role.
    - **`azure-v1` / `azure-v2`**: OIDC providers for the WPI Entra tenant (the v1 and v2 token issuers). Their condition allows only
      the Container App's managed identity (`assertion.sub`).
  - Grants only those principals `roles/iam.workloadIdentityUser` on `vertex-invoker`.
- `deploy/gcp_deploy.sh` sets `INFERENCE_PROVIDER=vertex`, `GOOGLE_CLOUD_PROJECT`, and `VERTEX_LOCATION`.
- `deploy/azure_deploy.sh` enables the app's system-assigned managed identity and sets `GCP_WIF_SOURCE=azure`, `GCP_WIF_AUDIENCE`
  (the provider), and `GCP_WIF_SERVICE_ACCOUNT`.
- `deploy/aws_deploy.sh` creates `blackjack-tutor-task-role`, a role with no AWS permissions that only provides an identity, and attaches it
  to the ECS Express service as the task role. It sets `GCP_WIF_SOURCE=aws` and the matching audience and service account.
- Cost: Vertex AI spend is covered by the existing GCP budget, which applies to all services on the project.

## Sample request and response (live Cloud Run deployment)

Request: Gradio's HTTP API. Inputs are the message, the chat history, the system message, max tokens, temperature,
top-p, use-local-model, and simulate-outage.

```bash
URL=https://blackjack-tutor-427281975757.us-east1.run.app

curl -s -X POST "$URL/gradio_api/call/respond" -H 'Content-Type: application/json' -d '{
  "data": ["I have a pair of 8s and the dealer shows a 10. What should I do? Answer in 3 short sentences.",
           [], "You are a friendly, patient Blackjack tutor.", 256, 0.7, 0.95, false, false]}'
# {"event_id":"2503ed8e9f3046f6907f4359bb34b631"}

curl -sN "$URL/gradio_api/call/respond/2503ed8e9f3046f6907f4359bb34b631"
```

Response (final server-sent event):

```
event: complete
data: ["🌐 **[Remote API — Vertex AI gemini-3.8-flash]**\n\nYou should split your pair of 8s into two separate hands, even against the dealer's strong 10. A total of 16 is the worst hand in blackjack, so you never want to keep them together. Splitting gives you two fresh chances to build much better hands starting from an 8!", null]
```

Server log for the request (Cloud Logging): `[MODE] api via vertex (with automatic failover)`.
