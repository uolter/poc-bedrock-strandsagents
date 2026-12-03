#!/usr/bin/env python3
"""Tiny terminal chatbot that talks to the deployed AgentCore runtime.

Usage:
    export AGENT_RUNTIME_ARN="$(terraform -chdir=terraform output -raw agent_runtime_arn)"
    python chat.py

Requires boto3 and AWS credentials allowed to call bedrock-agentcore:InvokeAgentRuntime.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import uuid

import boto3
from botocore.exceptions import BotoCoreError, ClientError

DEFAULT_REGION = os.environ.get("AWS_REGION", "eu-west-1")


def new_session_id() -> str:
    # AgentCore requires runtimeSessionId to be at least 33 characters.
    return uuid.uuid4().hex + uuid.uuid4().hex


def parse_response(body: bytes) -> str:
    """Handle both plain JSON and server-sent-event style payloads."""
    text = body.decode("utf-8", errors="replace").strip()
    if not text:
        return "(empty response)"

    try:
        data = json.loads(text)
    except json.JSONDecodeError:
        chunks = []
        for line in text.splitlines():
            if line.startswith("data:"):
                chunk = line[5:].strip()
                if chunk and chunk != "[DONE]":
                    chunks.append(chunk)
        if not chunks:
            return text
        text = "".join(chunks).strip()
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            return text

    if isinstance(data, dict):
        if "error" in data:
            return f"[error] {data['error']}"
        return data.get("response") or data.get("result") or json.dumps(data)
    return str(data)


def region_from_arn(arn: str) -> str | None:
    """Extract the region from arn:aws:bedrock-agentcore:<region>:<account>:..."""
    parts = arn.split(":")
    return parts[3] if len(parts) > 3 and parts[3] else None


def invoke(client, runtime_arn: str, session_id: str, prompt: str) -> str:
    response = client.invoke_agent_runtime(
        agentRuntimeArn=runtime_arn,
        runtimeSessionId=session_id,
        contentType="application/json",
        accept="application/json",
        payload=json.dumps({"prompt": prompt}).encode("utf-8"),
    )
    return parse_response(response["response"].read())


def main() -> None:
    parser = argparse.ArgumentParser(description="Chat with the AgentCore Gemini bot")
    parser.add_argument(
        "--runtime-arn",
        default=os.environ.get("AGENT_RUNTIME_ARN"),
        help="AgentCore runtime ARN (default: $AGENT_RUNTIME_ARN)",
    )
    parser.add_argument("--region", default=None, help="Defaults to the ARN's region, then $AWS_REGION")
    args = parser.parse_args()

    if not args.runtime_arn:
        sys.exit(
            "Missing runtime ARN. Run:\n"
            '  export AGENT_RUNTIME_ARN="$(terraform -chdir=terraform output -raw agent_runtime_arn)"'
        )

    client = boto3.client(
        "bedrock-agentcore",
        region_name=args.region or region_from_arn(args.runtime_arn) or DEFAULT_REGION,
    )
    session_id = new_session_id()

    print(f"Chatting with {args.runtime_arn}")
    print("Type your message, or 'exit' to quit.\n")

    while True:
        try:
            prompt = input("you> ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            break

        if prompt.lower() in {"exit", "quit"}:
            break
        if not prompt:
            continue

        try:
            print(f"bot> {invoke(client, args.runtime_arn, session_id, prompt)}\n")
        except (ClientError, BotoCoreError) as exc:
            print(f"[aws error] {exc}\n", file=sys.stderr)


if __name__ == "__main__":
    main()
