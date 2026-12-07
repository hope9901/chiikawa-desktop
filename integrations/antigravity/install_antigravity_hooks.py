#!/usr/bin/env python3
"""
Safely installs (or uninstalls) ChiikawaDesktop hooks into ~/.gemini/config/hooks.json
for Antigravity. Preserves all other hooks in the file.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

HOOK_KEY = "chiikawa-desktop"


def load_json(path: Path) -> dict:
    if not path.exists():
        return {}
    with path.open("r", encoding="utf-8") as f:
        return json.load(f)


def save_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")


def main() -> None:
    parser = argparse.ArgumentParser(description="Install/uninstall ChiikawaDesktop hooks for Antigravity.")
    parser.add_argument("--uninstall", action="store_true", help="Remove ChiikawaDesktop hooks from hooks.json")
    parser.add_argument("--config", default=str(Path.home() / ".gemini" / "config" / "hooks.json"), help="Path to Antigravity hooks.json")
    args = parser.parse_args()

    config_path = Path(args.config).expanduser().resolve()
    hook_script = (Path(__file__).resolve().parent / "hook.py").resolve()
    python_bin = sys.executable or "python3"

    data = load_json(config_path)

    if args.uninstall:
        data.pop(HOOK_KEY, None)
        save_json(config_path, data)
        print(f"Removed {HOOK_KEY} hooks from {config_path}")
        return

    data[HOOK_KEY] = {
        "enabled": True,
        "SessionStart": [
            {"type": "command", "command": f'"{python_bin}" "{hook_script}" SessionStart', "timeout": 5}
        ],
        "PreInvocation": [
            {"type": "command", "command": f'"{python_bin}" "{hook_script}" PreInvocation', "timeout": 5}
        ],
        "PreToolUse": [
            {
                "matcher": "ask_question",
                "hooks": [
                    {"type": "command", "command": f'"{python_bin}" "{hook_script}" PreToolUse', "timeout": 5}
                ],
            }
        ],
        "PostToolUse": [
            {
                "matcher": "ask_question",
                "hooks": [
                    {"type": "command", "command": f'"{python_bin}" "{hook_script}" PostToolUse', "timeout": 5}
                ],
            }
        ],
        "Stop": [
            {"type": "command", "command": f'"{python_bin}" "{hook_script}" Stop', "timeout": 5}
        ],
    }

    save_json(config_path, data)
    print(f"Installed ChiikawaDesktop hooks for Antigravity in {config_path}")


if __name__ == "__main__":
    main()
