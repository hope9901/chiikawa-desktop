# Clicks the Claude character (through Probe) with the real Claude desktop app in each state.
# Every state must end with a visible Claude window and no new command prompt.
param([ValidateSet("exe", "msix")][string]$Installer, [string]$OldLauncher = "")
Add-Type -TypeDefinition (Get-Content "$PSScriptRoot\WindowList.cs" -Raw)

if ($Installer -eq "exe") {
  winget install --id Anthropic.Claude --exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity | Select-Object -Last 1
} else {
  $f = "$env:RUNNER_TEMP\Claude.msix"
  Invoke-WebRequest "https://claude.ai/api/desktop/win32/x64/msix/latest/redirect" -OutFile $f
  Add-AppxPackage $f
}
# The Start menu list is refreshed a little after the installer finishes.
for ($i = 0; $i -lt 60 -and -not $app; $i++) {
  $app = (New-Object -ComObject Shell.Application).NameSpace("shell:AppsFolder").Items() | Where-Object { $_.Name -eq "Claude" } | Select-Object -First 1
  if (-not $app) { Start-Sleep 1 }
}
if (-not $app) { throw "Claude is not installed" }
Write-Host "Installed ($Installer): $($app.Path)"

function ClaudeWindows {
  $ids = @(Get-Process claude -ErrorAction SilentlyContinue).Id
  @([W]::List($false) | Where-Object { $p = $_.Split('|'); $ids -contains [int]$p[0] -and $p[2] -eq "Chrome_WidgetWin_1" -and $p[3] })
}
function WaitFor([scriptblock]$test, [int]$seconds) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while (-not (& $test)) { if ($sw.Elapsed.TotalSeconds -gt $seconds) { return $false }; Start-Sleep -Milliseconds 300 }
  $true
}
function ToTray {
  # The app ignores a close request while it is still loading, so ask until it hides.
  WaitFor { ClaudeWindows | ForEach-Object { [void][W]::PostMessage([IntPtr][long]$_.Split('|')[-1], 0x10, [IntPtr]::Zero, [IntPtr]::Zero) }; Start-Sleep 1; (ClaudeWindows).Count -eq 0 } 40 | Out-Null
  if (-not (Get-Process claude -ErrorAction SilentlyContinue)) { throw "Claude quit instead of going to the tray" }
}
function Click([string]$state, [string]$probe, [bool]$mustPass) {
  $before = @(Get-Process cmd, wt -ErrorAction SilentlyContinue).Id
  & $probe claude | Out-Host
  $shown = WaitFor { (ClaudeWindows).Count -gt 0 } 30
  $cmd = @(Get-Process cmd, wt -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.Id -and $_.MainWindowHandle -ne 0 })
  $ok = $shown -and $cmd.Count -eq 0
  Write-Host ("{0}  {1}: Claude window={2}, new cmd={3}" -f ($(if ($ok) { "PASS" } else { "FAIL" })), $state, $shown, $cmd.Count)
  if ($mustPass -and -not $ok) { $script:failed = $true }
}
$new = "$PWD\probe-new\Probe.exe"; $failed = $false
Click "app not running" $new $true
Click "window open" $new $true
ToTray
if ($OldLauncher) { Click "in tray, BEFORE the fix" "$PWD\probe-old\Probe.exe" $false; ToTray }
Click "in tray" $new $true
if ($Installer -eq "exe") {
  # While Claude updates itself its Start menu entry can be missing for a moment.
  ToTray
  $links = Get-ChildItem "$env:APPDATA\Microsoft\Windows\Start Menu", "$env:ProgramData\Microsoft\Windows\Start Menu" -Recurse -Filter "Claude.lnk"
  $links | Remove-Item
  $gone = WaitFor { -not ((New-Object -ComObject Shell.Application).NameSpace("shell:AppsFolder").Items() | Where-Object { $_.Name -eq "Claude" }) } 60
  Write-Host "Start menu entry removed: $gone"
  Click "in tray, no Start menu entry" $new $true
}
if ($failed) { exit 1 }
