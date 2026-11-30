# =====================================================================
#  Zapret X - самопроверка сборки (запускать от администратора)
#  Проверяет конфиги всех стратегий через --dry-run и реально тестирует
#  одну из них. Результат пишется в logs\selftest.txt
# =====================================================================
param(
    [string]$TestStrategy = 'base',
    [switch]$SkipReal
)

$root = Split-Path -Parent $PSScriptRoot
$log  = Join-Path $root 'logs\selftest.txt'
function L { param([string]$m) ; Add-Content -LiteralPath $log -Value $m -Encoding UTF8 }
if (Test-Path -LiteralPath $log) { Remove-Item -LiteralPath $log -Force }

$ErrorActionPreference = 'Continue'
. (Join-Path $root 'lib\common.ps1')
. (Join-Path $root 'lib\strategies.ps1')
. (Join-Path $root 'lib\config.ps1')
. (Join-Path $root 'lib\probe.ps1')

L ("=== SELFTEST {0} admin={1} ===" -f (Get-Date -Format 's'), (Test-Admin))
L ("winws2: " + (Test-Path -LiteralPath $script:WinwsExe))

L '--- 1. dry-run конфигов ---'
$bad = 0
foreach ($s in (Get-Strategies)) {
    $cfg = Join-Path $script:ConfDir ('dry-' + $s.Id + '.conf')
    New-StrategyConfig -Strategy $s -OutPath $cfg -IncludeIpSet | Out-Null
    $v = Test-ConfigValid -ConfigPath $cfg
    if ($v.Ok) { L ("OK   {0,-14} {1}" -f $s.Id, '') }
    else { $bad++; L ("FAIL {0,-14} {1}" -f $s.Id, $v.Output) }
}
L ("провалов dry-run: " + $bad)

if (-not $SkipReal) {
    L '--- 2. реальный запуск ---'
    $s = Get-StrategyById $TestStrategy
    if (-not $s) { L "нет стратегии $TestStrategy" }
    else {
        $cfg = Join-Path $script:ConfDir 'selftest.conf'
        New-StrategyConfig -Strategy $s -OutPath $cfg -IncludeIpSet -DebugLog | Out-Null
        Stop-WinwsProcess -Quiet | Out-Null
        Start-Sleep -Milliseconds 400
        L ('запуск ' + $s.Id)
        $ok = Start-WinwsConfig -ConfigPath $cfg
        L ('старт: ' + $ok)
        if ($ok) {
            Start-Sleep -Seconds 1
            L ('процесс жив: ' + (Test-WinwsRunning))
            $suite = Invoke-ProbeSuite -NoAbort
            foreach ($r in $suite.Results) {
                L ("   {0} {1,-32} score={2} stage={3} ms={4} err={5}" -f $(if ($r.Ok) { 'OK ' } else { 'ERR' }), $r.Key, $r.Weight, $r.Stage, $r.Ms, $r.Error)
            }
            L ("ИТОГО: " + $suite.Score + '/' + $suite.MaxScore + ' ' + $suite.Percent + '%')
            Stop-WinwsProcess -Quiet | Out-Null
            L ('после остановки winws2 жив: ' + (Test-WinwsRunning))
        }
    }
}

L '--- 3. хвост debug-лога winws2 ---'
$dbg = Join-Path $script:LogsDir 'winws-debug.txt'
if (Test-Path -LiteralPath $dbg) {
    Get-Content -LiteralPath $dbg -Tail 40 | ForEach-Object { L ('DBG: ' + $_) }
} else { L 'debug-лог не создан' }

L '=== DONE ==='
