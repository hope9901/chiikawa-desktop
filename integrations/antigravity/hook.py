#!/usr/bin/env python3
"""
Antigravity lifecycle hook bridge for ChiikawaDesktop.
Reads Antigravity hook JSON (camelCase) from stdin, forwards lightweight state events
to http://127.0.0.1:47621/agent/event, and always outputs "{}" on stdout with exit 0.
"""

from __future__ import annotations

import json
import os
import sys
import urllib.request

BRIDGE_URL = os.environ.get("CHIIKAWA_BRIDGE_URL", "http://127.0.0.1:47621").rstrip("/")
TOOL_NAME = os.environ.get("CHIIKAWA_TOOL", "antigravity")
_NO_PROXY_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def post_event(state: str, message: str | None = None) -> None:
    payload = {
        "tool": TOOL_NAME,
        "state": state,
        "message": message,
    }
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        f"{BRIDGE_URL}/agent/event",
        data=data,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with _NO_PROXY_OPENER.open(req, timeout=0.6):
            pass
    except Exception:
        pass


def map_antigravity_event(event_name: str, payload: dict) -> tuple[str | None, str | None]:
    name = (event_name or "").strip()

    if name == "SessionStart":
        return ("connect", None)

    if name == "PreInvocation":
        return ("working", None)

    if name == "PreToolUse":
        tool_name = str((payload.get("toolCall") or {}).get("name") or "").strip().lower()
        if tool_name == "ask_question":
            return ("wait", "질문에 답해 줘! 👀")
        return (None, None)

    if name == "PostToolUse":
        return ("working", None)

    if name == "Stop":
        term_reason = str(payload.get("terminationReason") or "").upper()
        raw_lower = json.dumps(payload, ensure_ascii=False).lower()
        if term_reason == "MAX_TOKEN_BUDGET_EXCEEDED" or any(
            k in raw_lower for k in ("max_token_budget_exceeded", "rate_limit", "quota", "exhausted", "429", "token_limit")
        ):
            return ("limit", "앗.. 토큰 한도에 도달했어..! 🪫")
        return ("complete", None)

    return (None, None)


def main() -> None:
    raw = sys.stdin.read().strip()
    try:
        payload = json.loads(raw) if raw else {}
    except json.JSONDecodeError:
        payload = {}

    cli_event = sys.argv[1] if len(sys.argv) > 1 else ""
    event_name = payload.get("hookEventName") or cli_event
    state, message = map_antigravity_event(event_name, payload)
    if state:
        post_event(state, message)

    # Antigravity hooks require a JSON object on stdout.
    if event_name == "PreToolUse":
        sys.stdout.write('{"decision": "allow"}\n')
    else:
        sys.stdout.write("{}\n")
    sys.stdout.flush()


if __name__ == "__main__":
    main()
