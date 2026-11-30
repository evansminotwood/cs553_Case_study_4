# Extra credit: Vertex AI as the inference provider

With `INFERENCE_PROVIDER=vertex`, the API product sends its remote inference requests to
**Vertex AI**, using **Gemini `gemini-3.8-flash`** in location `global` of project `cs553-cs4-516318`,
instead of the Hugging Face Inference API. Gemini's reply streams back into the chat. The answer header
reads **`[Remote API — Vertex AI gemini-3.8-flash]`**, so you can see which provider produced it.

## How it is integrated (`app.py`)

| Piece | What it does |
|---|---|
| `INFERENCE_PROVIDER`, `VERTEX_MODEL`, `GOOGLE_CLOUD_PROJECT`, `VERTEX_LOCATION` env vars | Select the provider and the model. The default stays `hf`, so the CS3 behavior is unchanged. |
| `_get_vertex_client()` | Creates `google.genai.Client(vertexai=True, …)`, following the course's `vertex_ai_demo.py`. On Cloud Run it authenticates as the service's runtime service account (Application Default Credentials). Elsewhere it builds credentials from a service account key passed as base64 in `GCP_SA_KEY_B64`. |
| `_vertex_stream()` | Converts the chat history to Gemini `Content` objects (system message → `system_instruction`, `assistant` → `model`). It calls `generate_content_stream` with the UI's temperature, top-p, and max tokens, using `thinking_level=LOW`, and yields text chunks. |
| `respond()` | Uses the same streaming loop, Prometheus metrics, and failover as before; only the token source changes. In Vertex mode no Hugging Face sign-in is required. |

Dependency: `google-genai>=2.30,<3`. The 3.x releases require Python 3.11, and the CS3 image uses `python:3.10-slim`.

**Thinking budget fix.** Gemini 3's thinking tokens count against `max_output_tokens`. Even at `LOW`, thinking used
245 of 256 tokens, which cut the answer to one fragment (`finish_reason=MAX_TOKENS`). `MINIMAL` is not supported
by this model. The app therefore requests `max_tokens + 2048` tokens, so the slider effectively sets the answer length.

## Cloud setup

- `deploy/gcp_vertex_setup.sh` enables `aiplatform.googleapis.com` and grants `roles/aiplatform.user` to the Cloud Run
  runtime service account. It also creates a `vertex-invoker` service account for use outside GCP.
- `deploy/gcp_deploy.sh` sets `INFERENCE_PROVIDER=vertex`, `GOOGLE_CLOUD_PROJECT`, and `VERTEX_LOCATION` on the service.
- Azure and AWS switch to Vertex only when `gcp-vertex-key.json` exists (gitignored). The key is stored as a Container Apps
  secret or an SSM SecureString and reaches the app as `GCP_SA_KEY_B64`.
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
