# =====================================================================
#  Применить фикс YouTube: перегенерировать конфиг с оверрайдом и
#  перезапустить службу. Запускать от администратора.
# =====================================================================
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')
. (Join-Path $root 'lib\strategies.ps1')
. (Join-Path $root 'lib\config.ps1')

$log = Join-Path $script:LogsDir 'apply-youtube.log'
function Say { param([string]$T) $l = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $T); Write-Host $l; Add-Content -LiteralPath $log -Value $l -Encoding UTF8 }

Say '=== apply youtube fix ==='
if (-not (Test-Admin)) { Say 'ERROR: нужен админ'; exit 2 }

$sid = 'alt2'
try {
    $m = Select-String -LiteralPath $script:ActiveConf -Pattern '^--comment=(.+)$'
    if ($m) { $sid = $m.Matches[0].Groups[1].Value.Trim() }
} catch { }
$s = Get-StrategyById $sid
if (-not $s) { Say ('нет стратегии ' + $sid); exit 3 }
Say ('стратегия: ' + $sid)

$null = New-StrategyConfig -Strategy $s -OutPath $script:ActiveConf -IncludeIpSet
$yt = Select-String -LiteralPath $script:ActiveConf -Pattern '^--name=YouTube_TLS$' -Context 0,6
Say '--- профиль YouTube в новом конфиге ---'
$yt.Context.PostContext | ForEach-Object { Say ('   ' + $_) }

Stop-ZapretService | Out-Null
Stop-WinwsProcess -Quiet | Out-Null
Start-Sleep -Milliseconds 500
if (Install-ZapretService -ConfigPath $script:ActiveConf) { Start-ZapretService | Out-Null }
Start-Sleep -Milliseconds 1500
Say ('служба: ' + (Get-ServiceState) + '  winws2: ' + (Test-WinwsRunning))
Say '=== done ==='
