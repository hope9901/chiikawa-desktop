param(
    [string]$EventName = ""
)

$ErrorActionPreference = "SilentlyContinue"
$bridgeUrl = if ($env:CHIIKAWA_BRIDGE_URL) { $env:CHIIKAWA_BRIDGE_URL.TrimEnd("/") } else { "http://127.0.0.1:47621" }
$toolName = if ($env:CHIIKAWA_TOOL) { $env:CHIIKAWA_TOOL } else { "claude" }

$raw = ""
try {
    if ([Console]::IsInputRedirected) {
        $raw = [Console]::In.ReadToEnd()
    }
} catch {}

$payload = $null
if (-not [string]::IsNullOrWhiteSpace($raw)) {
    try { $payload = $raw | ConvertFrom-Json } catch {}
}

$ev = $EventName
if ($payload -and $payload.hook_event_name) { $ev = [string]$payload.hook_event_name }

$state = $null
$message = $null

switch ($ev) {
    "UserPromptSubmit" { $state = "working" }
    "PostToolUse" { $state = "working" }
    "PreToolUse" {
        $state = "working"
        if ($payload -and $payload.tool_name) {
            $message = "Working ($($payload.tool_name))"
        }
    }
    "Stop" { $state = "complete" }
    "StopFailure" { $state = "limit" }
    "PreCompact" { $state = "limit" }
    "PermissionRequest" { $state = "wait" }
    "Notification" {
        $txt = if ($payload -and $payload.message) { ([string]$payload.message).ToLowerInvariant() } else { "" }
        $ntype = if ($payload -and $payload.notification_type) { ([string]$payload.notification_type).ToLowerInvariant() } else { "" }
        if ($txt -match "limit|token|quota|rate") { $state = "limit" }
        elseif ($ntype -match "permission" -or $txt -match "permission") { $state = "wait" }
    }
}

if ($state) {
    $body = @{
        tool = $toolName
        state = $state
        message = $message
    } | ConvertTo-Json -Compress
    try {
        $utf8Bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        Invoke-RestMethod -Uri "$bridgeUrl/agent/event" -Method Post -ContentType "application/json; charset=utf-8" -Body $utf8Bytes -TimeoutSec 1 -NoProxy | Out-Null
    } catch {
        try {
            Invoke-RestMethod -Uri "$bridgeUrl/agent/event" -Method Post -ContentType "application/json; charset=utf-8" -Body $utf8Bytes -TimeoutSec 1 | Out-Null
        } catch {}
    }
}
exit 0
