#!/bin/bash
# End-to-end: a Claude window on screen (no hooks) must move the mapped character.
set -euo pipefail
cd "$(dirname "$0")/../.."
T="$(mktemp -d)"; F="$T/Claude.app/Contents"
mkdir -p "$F/MacOS"
swiftc Tests/ClaudeWatcher/FakeClaude.swift -o "$F/MacOS/Claude"
cat > "$F/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Claude</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIdentifier</key><string>com.anthropic.claudefordesktop</string></dict></plist>
P
codesign --force --sign - "$T/Claude.app"
echo idle > /tmp/fake-claude-mode

# CI machine only: grant Accessibility, which a person does in System Settings.
sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" \
  "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags) VALUES ('kTCCServiceAccessibility','com.chiikawa.desktop',0,2,4,1,'UNUSED',0);"

open ChiikawaDesktop.app; open "$T/Claude.app"
status() { curl -s --max-time 2 http://127.0.0.1:47621/status; }
character() { status | python3 -c 'import json,sys;print(next(c["state"] for c in json.load(sys.stdin)["activeCharacters"] if c["id"]=="hachiware"))' 2>/dev/null || true; }
expect() { # pattern, seconds, description
  local s=""; for _ in $(seq 1 $(($2 * 2))); do s="$(character)"; if [[ "$s" =~ $1 ]]; then echo "PASS  $3 ($s)"; return; fi; sleep 0.5; done
  echo "FAIL  $3 (state: $s)"; status; exit 1
}
never() { local s; for _ in $(seq 1 $(($2 * 2))); do s="$(character)"; if [[ "$s" =~ $1 ]]; then echo "FAIL  $3 ($s)"; exit 1; fi; sleep 0.5; done; echo "PASS  $3"; }

expect '.' 20 "app is up"
sleep 4; status | python3 -c 'import json,sys;print(json.load(sys.stdin)["claudeDesktopWatcher"])'
never 'WORK' 5 "idle Claude window (with a title starting 'Stop') does nothing"
echo stop > /tmp/fake-claude-mode; expect 'WORK_ACTIVE' 10 "Stop button shown: working"
echo idle > /tmp/fake-claude-mode; expect 'WORK_COMPLETE' 10 "Stop button gone: complete"
sleep 6
echo list > /tmp/fake-claude-mode; expect 'WORK_ACTIVE' 10 "session list says Claude is working: working"
curl -s -X POST -d '{"tool":"claude","state":"wait"}' http://127.0.0.1:47621/agent/event >/dev/null
echo idle > /tmp/fake-claude-mode; never 'WORK_COMPLETE|WORK_ACTIVE' 6 "a hook waiting for approval is not overridden"
