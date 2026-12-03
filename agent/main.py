"""Minimal Strands chatbot served by Amazon Bedrock AgentCore Runtime.

The LLM is Gemini (called directly at Google's API), while AWS hosts the agent and
handles scaling, sessions and invocation. The Gemini key is read from SSM Parameter
Store at runtime, so it never lives in the deployment package or in environment variables.
"""

import logging
import os
import threading
from collections import OrderedDict

from bedrock_agentcore.runtime import BedrockAgentCoreApp
from strands import Agent
from strands.models.gemini import GeminiModel

logging.basicConfig(level=os.environ.get("LOG_LEVEL", "INFO"))
log = logging.getLogger("chatbot")

MODEL_ID = os.environ.get("MODEL_ID", "gemini-2.5-flash-lite")
SYSTEM_PROMPT = os.environ.get(
    "SYSTEM_PROMPT", "You are a friendly assistant. Keep answers short and clear."
)
SSM_PARAM = os.environ.get("GEMINI_API_KEY_PARAM", "/chatbot/gemini-api-key")
REGION = os.environ.get("AWS_REGION", "eu-west-1")
MAX_SESSIONS = int(os.environ.get("MAX_SESSIONS", "32"))

app = BedrockAgentCoreApp()

_api_key: str | None = None
_api_key_lock = threading.Lock()


def get_api_key() -> str:
    """Return the Gemini API key from the environment or SSM Parameter Store."""
    global _api_key
    if _api_key:
        return _api_key

    key = os.environ.get("GEMINI_API_KEY")
    if not key:
        import boto3

        log.info("Loading Gemini API key from SSM parameter %s", SSM_PARAM)
        key = boto3.client("ssm", region_name=REGION).get_parameter(
            Name=SSM_PARAM, WithDecryption=True
        )["Parameter"]["Value"]

    with _api_key_lock:
        _api_key = key
    return key


def build_agent() -> Agent:
    model = GeminiModel(
        model_id=MODEL_ID,
        client_args={"api_key": get_api_key()},
    )
    # callback_handler=None disables Strands' console printing (we return JSON instead).
    return Agent(model=model, system_prompt=SYSTEM_PROMPT, callback_handler=None)


# AgentCore reuses a running instance across invocations. Keep one Agent per
# runtime session so each conversation has its own history, bounded in memory.
_agents: "OrderedDict[str, Agent]" = OrderedDict()
_agents_lock = threading.Lock()


def get_agent(session_id: str) -> Agent:
    with _agents_lock:
        agent = _agents.get(session_id)
        if agent is None:
            log.info("Creating agent for session %s", session_id)
            agent = build_agent()
            _agents[session_id] = agent
            if len(_agents) > MAX_SESSIONS:
                evicted, _ = _agents.popitem(last=False)
                log.info("Evicted agent for session %s", evicted)
        else:
            _agents.move_to_end(session_id)
        return agent


@app.entrypoint
def invoke(payload, context):
    prompt = (payload or {}).get("prompt", "").strip()
    if not prompt:
        return {"error": "Missing 'prompt' in payload"}

    session_id = getattr(context, "session_id", None) or "default"
    agent = get_agent(session_id)

    try:
        result = agent(prompt)
        return {"response": str(result), "session_id": session_id}
    except Exception as exc:  # surface a clean error to the client
        log.exception("Agent invocation failed")
        return {"error": f"{type(exc).__name__}: {exc}", "session_id": session_id}


if __name__ == "__main__":
    # Bind on all interfaces: AgentCore expects the service contract on port 8080.
    app.run(host="0.0.0.0", port=8080)
