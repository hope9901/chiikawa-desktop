#!/usr/bin/env python3
"""
Claude Code lifecycle hook bridge for ChiikawaDesktop.
Reads Claude Code hook JSON from stdin and posts a lightweight event to
http://127.0.0.1:47621/agent/event. Always exits 0 so Claude Code is never blocked.
"""

from __future__ import annotations

import json
import os
import sys
import urllib.request

BRIDGE_URL = os.environ.get("CHIIKAWA_BRIDGE_URL", "http://127.0.0.1:47621").rstrip("/")
TOOL_NAME = os.environ.get("CHIIKAWA_TOOL", "claude")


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
        # ChiikawaDesktop may not be running; fail silently so Claude Code never stalls.
        pass


def map_claude_event(event_name: str, payload: dict) -> tuple[str | None, str | None]:
    name = (event_name or "").strip()

    if name in ("UserPromptSubmit", "PreToolUse", "PostToolUse"):
        tool_used = payload.get("tool_name") if name == "PreToolUse" else None
        if tool_used:
            return ("working", f"열심히 일하는 중! ({tool_used}) 💻")
        return ("working", None)

    if name == "Stop":
        return ("complete", None)

    if name == "StopFailure":
        err_type = str(payload.get("error") or payload.get("error_type") or "").lower()
        if "rate_limit" in err_type or "limit" in err_type or "quota" in err_type or "credit" in err_type:
            return ("limit", "앗.. 토큰 한도에 도달했어..! 🪫")
        if "overload" in err_type:
            return ("limit", "서버가 너무 바쁘대..! 잠깐 쉬자 🪫")
        return ("limit", "앗.. 작업 중에 오류가 났어..! 🪫")

    if name == "PreCompact":
        return ("limit", "기억이 꽉 찼어! 컨텍스트 정리 중..! 🪫")

    if name == "PermissionRequest":
        return ("wait", "허락이 필요해! 확인해 줘! 👀")

    if name == "Notification":
        notif_type = str(payload.get("notification_type") or "").lower()
        msg = str(payload.get("message") or "").lower()
        if "limit" in msg or "token" in msg or "quota" in msg or "rate" in msg:
            return ("limit", "토큰 경고! 사용량을 확인해 줘! 🪫")
        if "permission" in notif_type or "permission" in msg:
            return ("wait", "승인 기다리는 중이야! 👀")
        return (None, None)

    return (None, None)


def main() -> None:
    raw = sys.stdin.read().strip()
    try:
        payload = json.loads(raw) if raw else {}
    except json.JSONDecodeError:
        payload = {}

    cli_event = sys.argv[1] if len(sys.argv) > 1 else ""
    event_name = payload.get("hook_event_name") or cli_event
    state, message = map_claude_event(event_name, payload)
    if state:
        post_event(state, message)


if __name__ == "__main__":
    main()
