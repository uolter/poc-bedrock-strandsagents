# AgentCore Gemini Chatbot (POC)

A deliberately small chatbot:

- **LLM:** Google `gemini-2.5-flash-lite`, called directly at Google's API with an API key
- **Agent framework:** [Strands Agents](https://strandsagents.com/) (Python)
- **Hosting:** Amazon Bedrock AgentCore Runtime (direct code deployment, no Docker)
- **Infrastructure:** Terraform
- **Region:** `eu-west-1` (Ireland)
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
| `aws_cloudwatch_log_group` | Agent logs; spans go to `aws/spans` via Transaction Search |
| `aws_cloudwatch_dashboard` | Custom metrics, runtime latency, evaluation scores |
| `aws_cloudwatch_metric_alarm` | Error burst and Helpfulness quality gates |
| `aws_bedrockagentcore_online_evaluation_config` | Scores every completed session continuously |

## Observability and evaluation

The agent runs as `opentelemetry-instrument main.py`, so ADOT configures traces and
metrics before the code starts. Strands emits GenAI spans for prompts, model calls and
the event loop; `agent/main.py` adds custom metrics:

| Metric (namespace `bedrock-agentcore`) | Meaning |
|---|---|
| `chatbot.requests` | Successful chat requests |
| `chatbot.errors` | Failed requests, by `error.type` |
| `chatbot.request.duration` | End-to-end agent handling time (ms, histogram) |
| `chatbot.tokens` | Input/output tokens consumed |
| `chatbot.turns` | Strands event-loop cycles per request |
| `chatbot.response.characters` | Answer length (histogram) |
| `chatbot.tool.calls` | Tool invocations by tool and outcome |
| `chatbot.tool.duration` | Tool execution time (ms, histogram) |

The first tool is `web_search`: a Strands function tool backed by Gemini's native
Google Search grounding. It returns a concise answer and source URLs. Each call emits
an OTel span named `tool.web_search` with provider, outcome, duration, and source count;
raw query text is not added as a custom span attribute. Search queries are still sent to
Google, and Strands' regular GenAI traces may contain conversation/tool content. Search
uses the same Gemini API key and is subject to that Google project’s grounding quota and billing.

AgentCore also vends platform metrics under `AWS/Bedrock-AgentCore` (latency, errors,
sessions, CPU/memory).

**Continuous evaluation** uses AgentCore Online Evaluation, not the classic Bedrock
job-based evaluations. It reads the agent's OTel spans from CloudWatch, runs built-in
LLM-as-a-judge evaluators (`Helpfulness`, `Correctness`, `Coherence`,
`InstructionFollowing`, `GoalSuccessRate`), and publishes scores to the
`Bedrock-AgentCore/Evaluations` namespace. Sampling is 100%.

Important semantics: online evaluation scores **sessions**, not individual tokens. A
session is scored after `evaluation_session_timeout_minutes` (default 5) of inactivity,
so expect scores a few minutes after a conversation ends. "Every response" therefore
means every completed session, which is the finest granularity the service exposes.

Where to look:

```bash
terraform -chdir=terraform output dashboard_name
terraform -chdir=terraform output evaluation_results_log_group
# CloudWatch > Dashboards, or AgentCore > Observability > Evaluations
```

Evaluation results are also queryable with CloudWatch Logs Insights:

```
fields @timestamp, `attributes.gen_ai.evaluation.name` as evaluator,
       `attributes.gen_ai.evaluation.score.value` as score,
       `attributes.session.id` as session
| sort @timestamp desc
| limit 50
```

### One-time account setup

Online evaluation and GenAI observability require CloudWatch **Transaction Search**.
There is no native Terraform resource for it, so `terraform/observability.tf` creates
the required X-Ray resource policy and then runs the AWS CLI (`update-trace-segment-destination`
and `update-indexing-rule`) through a `terraform_data` provisioner. This needs the
`aws` CLI on the machine running `terraform apply`, and it is account-wide.

Set `enable_transaction_search = false` if the account already has Transaction Search
enabled and you cannot change it.

## Prerequisites

- Terraform >= 1.6
- Python 3.13+ and [uv](https://docs.astral.sh/uv/)
- `pip install -r requirements-dev.txt` (boto3, for `chat.py`)
- AWS CLI v2 configured for `eu-west-1` (used once to enable Transaction Search)
- AWS credentials for `eu-west-1` (AgentCore Runtime, Observability and Evaluations are available there)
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
  --region eu-west-1 \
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
agent/main.py          AgentCore entrypoint + Strands/Gemini wiring + custom metrics
agent/requirements.txt Runtime dependencies (pinned, includes ADOT)
scripts/package.py     Builds build/agent.zip for ARM64
chat.py                Terminal client (SigV4 invoke)
terraform/             All infrastructure (main.tf, observability.tf, evaluation.tf)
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

To see the telemetry locally, run it the same way AgentCore does (requires the
runtime dependencies installed in the active environment):

```bash
OTEL_TRACES_EXPORTER=console OTEL_METRICS_EXPORTER=none \
GEMINI_API_KEY="AIza..." opentelemetry-instrument agent/main.py
```

## Teardown

```bash
make destroy
```

The S3 bucket is created with `force_destroy = true` so teardown works in one step.

## Cost

You pay for AgentCore Runtime usage while sessions are active (see `lifecycle_configuration`:
15 min idle / 1 h max) plus Gemini API tokens. Observability adds CloudWatch Logs and
trace ingestion; online evaluation adds judge-model tokens for each scored session.
For a POC all of these are small, but evaluation is not free: with 100% sampling every
completed session is judged by a Bedrock model. Lower `evaluation_sampling_percentage`
or set `enable_online_evaluation = false` to turn it off. Lower
`idle_runtime_session_timeout` in `terraform/main.tf` for a cheaper demo.

## Known limitations (intentional, this is a POC)

- **No streaming:** the CLI waits for the full answer. AgentCore supports streaming; the
  response parser already tolerates SSE payloads.
- **Memory is process-local:** history is lost when the runtime instance is recycled.
  Add AgentCore Memory or DynamoDB for durable chat history.
- **IAM-only inbound auth:** invocations use SigV4. To expose it to a web app, add an
  `authorizer_configuration` (JWT) and a proper front end.
- **No rate limiting / guardrails.**
