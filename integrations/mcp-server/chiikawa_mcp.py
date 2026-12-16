#!/usr/bin/env python3
"""
Zero-dependency stdio MCP server for ChiikawaDesktop.
Works with Claude Code, Claude Desktop, Gemini CLI, Cursor, Codex, and any MCP client.

Forwards pet state updates to ChiikawaDesktop's localhost bridge (http://127.0.0.1:47621).
"""

from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request

BRIDGE_URL = os.environ.get("CHIIKAWA_BRIDGE_URL", "http://127.0.0.1:47621").rstrip("/")
DEFAULT_TOOL = os.environ.get("CHIIKAWA_DEFAULT_TOOL", "claude")

TOOLS = [
    {
        "name": "chiikawa_work_start",
        "description": "Switch the mapped desktop character into working/studying animation while the AI agent is working. The speech bubble uses the character's fixed line; no text is needed.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "tool": {"type": "string", "description": "AI tool name (claude, gemini, gpt, codex, etc.)."},
                "character": {"type": "string", "description": "Optional character override (hachiware, chiikawa, usagi, momonga)."},
            },
        },
    },
    {
        "name": "chiikawa_work_complete",
        "description": "Celebrate task completion on the mapped desktop character before returning to normal wandering.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "tool": {"type": "string", "description": "AI tool name (claude, gemini, gpt, codex, etc.)."},
                "character": {"type": "string", "description": "Optional character override."},
            },
        },
    },
    {
        "name": "chiikawa_wait_input",
        "description": "Show waiting/attention animation when the AI agent needs user approval or input.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "tool": {"type": "string", "description": "AI tool name."},
                "character": {"type": "string", "description": "Optional character override."},
            },
        },
    },
    {
        "name": "chiikawa_token_warning",
        "description": "Show token exhaustion / rate-limit / context-limit warning animation and speech bubble.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "tool": {"type": "string", "description": "AI tool name."},
                "character": {"type": "string", "description": "Optional character override."},
            },
        },
    },
    {
        "name": "chiikawa_status",
        "description": "Query currently active desktop characters and their states from ChiikawaDesktop.",
        "inputSchema": {"type": "object", "properties": {}},
    },
]


_NO_PROXY_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def http_json(method: str, path: str, body: dict | None = None) -> dict:
    url = f"{BRIDGE_URL}{path}"
    data = json.dumps(body).encode("utf-8") if body is not None else None
    headers = {"Content-Type": "application/json"} if data is not None else {}
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with _NO_PROXY_OPENER.open(req, timeout=1.5) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.URLError as exc:
        return {"ok": False, "error": f"ChiikawaDesktop bridge unreachable at {BRIDGE_URL}: {exc}"}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


def send_response(msg: dict) -> None:
    sys.stdout.write(json.dumps(msg, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def client_default_tool(params: dict) -> str:
    # Match the Codex hook's canonical key unless the operator chose a mapping.
    info = params.get("clientInfo") or {}
    name = str(info.get("name", "")).strip().lower().replace("_", "-")
    if "CHIIKAWA_DEFAULT_TOOL" not in os.environ and (
        name == "codex" or name.startswith("codex-") or name == "openai codex"
    ):
        return "chatgpt"
    return DEFAULT_TOOL


def handle_tool_call(name: str, args: dict, default_tool: str = DEFAULT_TOOL) -> dict:
    if name == "chiikawa_status":
        return http_json("GET", "/status")

    state_map = {
        "chiikawa_work_start": "working",
        "chiikawa_work_complete": "complete",
        "chiikawa_wait_input": "wait",
        "chiikawa_token_warning": "limit",
    }
    state = state_map.get(name)
    if not state:
        return {"ok": False, "error": f"Unknown tool: {name}"}

    payload = {
        "tool": args.get("tool") or default_tool,
        "state": state,
        # No "message": the speech bubble only shows each character's fixed lines from
        # spec/character_fsm.json, so free-form model text can never overflow it.
        "character": args.get("character"),
    }
    return http_json("POST", "/agent/event", payload)


def main() -> None:
    default_tool = DEFAULT_TOOL
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue

        req_id = req.get("id")
        method = req.get("method", "")

        if method == "notifications/initialized":
            continue

        if method == "initialize":
            default_tool = client_default_tool(req.get("params") or {})
            # Notify ChiikawaDesktop that an MCP AI client connected (auto-mutes songs by default)
            http_json("POST", "/agent/event", {"tool": default_tool, "state": "connect"})
            send_response({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": "2024-11-05",
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "chiikawa-desktop-mcp", "version": "1.6.0"},
                },
            })
        elif method == "tools/list":
            send_response({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"tools": TOOLS},
            })
        elif method == "tools/call":
            params = req.get("params") or {}
            tool_name = params.get("name", "")
            tool_args = params.get("arguments") or {}
            res = handle_tool_call(tool_name, tool_args, default_tool)
            send_response({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": json.dumps(res, ensure_ascii=False)}],
                    "isError": not res.get("ok", False),
                },
            })
        elif req_id is not None:
            send_response({
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"Method not found: {method}"},
            })


if __name__ == "__main__":
    main()
