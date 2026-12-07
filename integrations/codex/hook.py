#!/usr/bin/env python3
"""
OpenAI Codex / ChatGPT desktop lifecycle hook bridge for ChiikawaDesktop.
Reads Codex hook JSON from stdin and posts a lightweight event to
http://127.0.0.1:47621/agent/event. Always exits 0 with empty stdout so Codex's
own permission/approval decisions are never altered.
"""

from __future__ import annotations

import json
import os
import sys
import urllib.request

BRIDGE_URL = os.environ.get("CHIIKAWA_BRIDGE_URL", "http://127.0.0.1:47621").rstrip("/")
TOOL_NAME = os.environ.get("CHIIKAWA_TOOL", "chatgpt")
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


def map_codex_event(event_name: str, payload: dict) -> tuple[str | None, str | None]:
    name = (event_name or "").strip()

    if name in ("UserPromptSubmit", "PostToolUse"):
        return ("working", None)

    if name == "PreToolUse":
        tool_used = payload.get("tool_name")
        if tool_used:
            return ("working", f"열심히 일하는 중! ({tool_used}) 💻")
        return ("working", None)

    if name == "PermissionRequest":
        return ("wait", "허락이 필요해! 확인해 줘! 👀")

    if name in ("StopFailure", "PreCompact"):
        return ("limit", "앗.. 토큰 한도에 도달했어..! 🪫")

    if name == "Stop":
        raw_lower = json.dumps(payload, ensure_ascii=False).lower()
        if any(k in raw_lower for k in ("rate_limit", "quota", "usage_limit", "429", "token_limit")):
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
    event_name = payload.get("hook_event_name") or cli_event
    state, message = map_codex_event(event_name, payload)
    if state:
        post_event(state, message)


if __name__ == "__main__":
    main()
