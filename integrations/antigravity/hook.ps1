param(
    [string]$EventName = ""
)

$ErrorActionPreference = "SilentlyContinue"
$bridgeUrl = if ($env:CHIIKAWA_BRIDGE_URL) { $env:CHIIKAWA_BRIDGE_URL.TrimEnd("/") } else { "http://127.0.0.1:47621" }
$toolName = if ($env:CHIIKAWA_TOOL) { $env:CHIIKAWA_TOOL } else { "antigravity" }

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
if ($payload -and $payload.hookEventName) { $ev = [string]$payload.hookEventName }

$state = $null
switch ($ev) {
    "SessionStart" { $state = "connect" }
    "PreInvocation" { $state = "working" }
    "Stop" {
        if ($raw -and $raw.ToLowerInvariant() -match "rate_limit|quota|exhausted|429|token_limit") {
            $state = "limit"
        } else {
            $state = "complete"
        }
    }
}

if ($state) {
    $body = @{
        tool = $toolName
        state = $state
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

Write-Output "{}"
exit 0
