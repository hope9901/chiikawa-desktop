#!/usr/bin/env python3
"""
Safely installs (or uninstalls) ChiikawaDesktop hooks into ~/.codex/hooks.json
for OpenAI Codex / ChatGPT. Preserves all other hooks in the file.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

HOOK_MARKER = "codex/hook."
EVENTS = [
    "UserPromptSubmit",
    "PreToolUse",
    "PostToolUse",
    "PermissionRequest",
    "Stop",
]
MATCHER_EVENTS = {"PreToolUse", "PostToolUse", "PermissionRequest"}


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


def remove_existing_chiikawa_hooks(hooks_dict: dict) -> None:
    for event_name in list(hooks_dict.keys()):
        entries = hooks_dict.get(event_name)
        if not isinstance(entries, list):
            continue
        filtered = []
        for entry in entries:
            sub_hooks = entry.get("hooks", []) if isinstance(entry, dict) else []
            if any(
                HOOK_MARKER in str(h.get("command", "")).replace("\\", "/")
                for h in sub_hooks
                if isinstance(h, dict)
            ):
                continue
            filtered.append(entry)
        if filtered:
            hooks_dict[event_name] = filtered
        else:
            del hooks_dict[event_name]


def main() -> None:
    parser = argparse.ArgumentParser(description="Install/uninstall ChiikawaDesktop hooks for Codex.")
    parser.add_argument("--uninstall", action="store_true", help="Remove ChiikawaDesktop hooks from ~/.codex/hooks.json")
    parser.add_argument("--config", default=str(Path.home() / ".codex" / "hooks.json"), help="Path to Codex hooks.json")
    args = parser.parse_args()

    config_path = Path(args.config).expanduser().resolve()
    hook_script = (Path(__file__).resolve().parent / "hook.py").resolve()
    python_bin = sys.executable or "python3"

    data = load_json(config_path)
    hooks = data.setdefault("hooks", {})
    remove_existing_chiikawa_hooks(hooks)

    if args.uninstall:
        if not hooks:
            data.pop("hooks", None)
        save_json(config_path, data)
        print(f"Removed ChiikawaDesktop hooks from {config_path}")
        return

    for event_name in EVENTS:
        cmd = f'"{python_bin}" "{hook_script}" {event_name}'
        entry: dict = {
            "hooks": [
                {
                    "type": "command",
                    "command": cmd,
                }
            ]
        }
        if event_name in MATCHER_EVENTS:
            entry["matcher"] = ""
        hooks.setdefault(event_name, []).append(entry)

    save_json(config_path, data)
    print(f"Installed ChiikawaDesktop hooks for Codex in {config_path}")
    print(f"Mapped events: {', '.join(EVENTS)}")


if __name__ == "__main__":
    main()
