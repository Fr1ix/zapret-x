$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')
$log = Join-Path $script:LogsDir 'bypass-on.log'
function Say { param([string]$T) $l = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $T); Write-Host $l; Add-Content -LiteralPath $log -Value $l -Encoding UTF8 }
Say '=== bypass on ==='
Stop-WinwsProcess -Quiet | Out-Null
if (Install-ZapretService -ConfigPath $script:ActiveConf) { Start-ZapretService | Out-Null }
Start-Sleep -Milliseconds 1500
Say ('служба: ' + (Get-ServiceState) + '  winws2: ' + (Test-WinwsRunning))
Say '=== done ==='
