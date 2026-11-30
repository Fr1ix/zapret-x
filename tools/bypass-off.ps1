$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')
$log = Join-Path $script:LogsDir 'bypass-off.log'
function Say { param([string]$T) $l = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $T); Write-Host $l; Add-Content -LiteralPath $log -Value $l -Encoding UTF8 }
Say '=== bypass off ==='
Stop-ZapretService | Out-Null
Stop-WinwsProcess -Quiet | Out-Null
Start-Sleep -Milliseconds 800
Say ('служба: ' + (Get-ServiceState) + '  winws2: ' + (Test-WinwsRunning))
Say '=== done ==='
