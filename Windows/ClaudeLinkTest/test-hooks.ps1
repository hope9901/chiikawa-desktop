# Runs the newest Claude Code (against a mock API) with the hook commands the app installs,
# and checks that the bridge hears "working" and "complete" and no console window appears.
Add-Type -TypeDefinition (Get-Content "$PSScriptRoot\WindowList.cs" -Raw)
claude --version
$env:LOG = "$PWD\events.log"
$mock = Start-Process node "`"$PSScriptRoot\mock.js`"" -PassThru -WindowStyle Hidden
$hook = (Resolve-Path "$PSScriptRoot\..\..\integrations\claude-code\hook.ps1").Path
$hooks = @{}
foreach ($ev in "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop") {
  $hooks[$ev] = @(@{ hooks = @(@{ type = "command"; command = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$hook`" $ev" }) })
}
New-Item -ItemType Directory -Force "$env:USERPROFILE\.claude" | Out-Null
@{ hooks = $hooks } | ConvertTo-Json -Depth 8 | Set-Content "$env:USERPROFILE\.claude\settings.json" -Encoding utf8NoBOM
$env:ANTHROPIC_BASE_URL = "http://127.0.0.1:48001"; $env:ANTHROPIC_API_KEY = "dummy-key"; $env:CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1"
$exe = (Get-ChildItem "$(npm root -g)\@anthropic-ai" -Recurse -Filter claude.exe | Select-Object -First 1).FullName
# Detached = no console of its own, as when the desktop app starts it.
Set-Content run.js "const c=require('child_process').spawn(process.argv[2],['-p','hi','--allowedTools','Bash,PowerShell'],{detached:true,stdio:'ignore'});c.on('exit',x=>require('fs').writeFileSync('exit.txt',String(x)));"
$before = [W]::List($false); $seen = @{}
$n = Start-Process node "run.js `"$exe`"" -PassThru -WindowStyle Hidden
$sw = [Diagnostics.Stopwatch]::StartNew()
while (-not (Test-Path exit.txt) -and $sw.Elapsed.TotalSeconds -lt 60) {
  [W]::List($false) | Where-Object { $before -notcontains $_ } | ForEach-Object { $seen[$_] = 1 }
  Start-Sleep -Milliseconds 15
}
Stop-Process $mock.Id -Force
$log = Get-Content events.log -Raw; Write-Host $log
Write-Host "New visible windows: $($seen.Count)"; $seen.Keys | Out-Host
if ($log -notmatch '"state":"working"' -or $log -notmatch '"state":"complete"') { throw "Claude Code events did not reach the bridge." }
if ($seen.Count) { throw "A window appeared while Claude Code was working." }
