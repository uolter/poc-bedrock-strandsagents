# AgentCore Gemini Chatbot (POC)

A deliberately small chatbot:

- **LLM:** Google `gemini-2.5-flash-lite`, called directly at Google's API with an API key
- **Agent framework:** [Strands Agents](https://strandsagents.com/) (Python)
- **Hosting:** Amazon Bedrock AgentCore Runtime (direct code deployment, no Docker)
- **Infrastructure:** Terraform
- **Region:** `eu-west-1` (Milan)
- **Interface:** terminal REPL (`chat.py`)

> **Why isn't Gemini on Bedrock?**
> Bedrock only serves Amazon, Anthropic, Meta, Mistral, Cohere, etc. Gemini is a Google
> model, so the agent calls `generativelanguage.googleapis.com` directly with a Google
> API key. AWS still runs and scales the *agent*: it just isn't the model provider.

## Architecture

```
 chat.py (your laptop)
      │  SigV4 (boto3)
      ▼
 Bedrock AgentCore Runtime  ──►  agent/main.py (Strands Agent)
   eu-west-1, PUBLIC network         │
                                      ├─► Google Gemini API   (GEMINI_API_KEY from SSM)
                                      └─► SSM Parameter Store (SecureString, KMS)
```

Terraform creates:

| Resource | Purpose |
|---|---|
| `aws_bedrockagentcore_agent_runtime` | Hosts the agent (Python 3.13, ARM64, zip from S3) |
| `aws_s3_bucket` + versioning | Stores `build/agent.zip`; new versions roll the runtime |
| `aws_ssm_parameter` (SecureString) | Gemini API key, read at runtime |
| `aws_iam_role` / policy | S3 read, SSM read, KMS decrypt, CloudWatch Logs |

## Prerequisites

- Terraform >= 1.6
- Python 3.13+ and [uv](https://docs.astral.sh/uv/)
- `pip install -r requirements-dev.txt` (boto3, for `chat.py`)
- AWS credentials for `eu-west-1` (AgentCore Runtime is available there)
- A Google AI Studio API key: <https://aistudio.google.com/apikey>

The local caller needs `bedrock-agentcore:InvokeAgentRuntime` on the runtime ARN.
An admin/developer role usually has it; if not, ask your platform team to grant it.

## Quickstart

```bash
# 1. (optional) Configuration
cp terraform/terraform.tfvars.example terraform/terraform.tfvars

# 2. Build the deployment zip (ARM64 wheels, no Docker needed)
make package

# 3. Deploy
make apply

# 4. Set the real Gemini key out-of-band (Terraform ignores changes to this value)
aws ssm put-parameter \
  --region eu-south-1 \
  --name /chatbot/gemini-api-key \
  --type SecureString \
  --value "AIza..." \
  --overwrite

# 5. Chat
make chat
```

`make apply` runs `package` first, so steps 2 and 3 can be merged into `make apply`.

To talk to it without the Makefile:

```bash
export AGENT_RUNTIME_ARN="$(terraform -chdir=terraform output -raw agent_runtime_arn)"
python chat.py
```

## Updating the agent

Edit `agent/main.py`, then:

```bash
make apply
```

A new zip version is uploaded to S3 and AgentCore rolls the runtime to it.
The LLM key only changes when the SSM parameter changes.

## Layout

```
agent/main.py          AgentCore entrypoint + Strands/Gemini wiring
agent/requirements.txt Runtime dependencies (pinned)
scripts/package.py     Builds build/agent.zip for ARM64
chat.py                Terminal client (SigV4 invoke)
terraform/             All infrastructure
```

## How the agent works

- `BedrockAgentCoreApp` exposes the AgentCore service contract (`/ping`, `/invocations`) on port 8080.
- `@app.entrypoint` receives `{"prompt": "..."}` and returns `{"response": "..."}`.
- The Gemini key is resolved lazily: `GEMINI_API_KEY` env var (local dev) → SSM Parameter Store
  (`GEMINI_API_KEY_PARAM`) at runtime. It is never stored in the zip or in Terraform-managed
  runtime environment variables. The parameter is created with `PLACEHOLDER` and Terraform's
  `ignore_changes = [value]` means it never pushes a key value or reverts a manual update.
  Because the key is cached per runtime instance, restart the session (or redeploy) after
  rotating it.
- One `Agent` is kept per AgentCore session (`context.session_id`), so conversations have
  memory. The cache is bounded by `MAX_SESSIONS` (default 32).

Run it locally without AWS:

```bash
GEMINI_API_KEY="AIza..." python agent/main.py
curl -s localhost:8080/ping
curl -s -X POST localhost:8080/invocations \
  -H 'Content-Type: application/json' -d '{"prompt":"hello"}'
```

## Teardown

```bash
make destroy
```

The S3 bucket is created with `force_destroy = true` so teardown works in one step.

## Cost

You pay for AgentCore Runtime usage while sessions are active (see `lifecycle_configuration`:
15 min idle / 1 h max) plus Gemini API tokens. The S3 bucket and SSM parameter are negligible.
Lower `idle_runtime_session_timeout` in `terraform/main.tf` for a cheaper demo.

## Known limitations (intentional, this is a POC)

- **No streaming:** the CLI waits for the full answer. AgentCore supports streaming; the
  response parser already tolerates SSE payloads.
- **Memory is process-local:** history is lost when the runtime instance is recycled.
  Add AgentCore Memory or DynamoDB for durable chat history.
- **IAM-only inbound auth:** invocations use SigV4. To expose it to a web app, add an
  `authorizer_configuration` (JWT) and a proper front end.
- **No rate limiting / guardrails.**
