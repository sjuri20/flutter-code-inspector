param(
  [switch]$AutoReload,
  [string]$Device = "chrome",
  [int]$Port = 3030,
  [string]$WebPort = "5555",
  [string]$ProjectRoot = ""
)

$ErrorActionPreference = "Stop"
$ToolRoot = Split-Path -Parent $PSScriptRoot
$ServerScript = Join-Path $PSScriptRoot "visual_inspector_server.mjs"
$TargetRoot = if ($ProjectRoot -and $ProjectRoot.Trim().Length -gt 0) {
  (Resolve-Path $ProjectRoot).Path
} else {
  $ToolRoot
}

if (-not $env:INSPECTOR_BACKUP_FILE) {
  $env:INSPECTOR_BACKUP_FILE = Join-Path $env:TEMP "ff_inspector_last_backup.json"
}

$nodeArgs = @(
  $ServerScript,
  "--with-flutter",
  "--port=$Port",
  "--device=$Device",
  "--project-root=$TargetRoot"
)
if ($Device -eq "chrome" -or $Device -eq "edge") {
  $nodeArgs += "--web-port=$WebPort"
}
if ($AutoReload) {
  $nodeArgs += "--auto-reload"
}

Write-Host "[Inspector] Starting Bridge Server + Flutter ($Device) for: $TargetRoot" -ForegroundColor Cyan
Set-Location $TargetRoot
& node @nodeArgs
