# =====================================================================
#   ZAPRET X  -  обход DPI для YouTube, Discord и Telegram
#   Движок: winws2 (zapret2) + WinDivert.  Интерфейс: этот скрипт.
# =====================================================================
param(
    [string]$Command = 'menu',
    [string]$Arg1 = '',
    [string]$Arg2 = '',
    [string]$Arg3 = ''
)

$ErrorActionPreference = 'Continue'
$script:MainScript = $PSCommandPath

. (Join-Path $PSScriptRoot 'lib\common.ps1')
. (Join-Path $PSScriptRoot 'lib\strategies.ps1')
. (Join-Path $PSScriptRoot 'lib\config.ps1')
. (Join-Path $PSScriptRoot 'lib\probe.ps1')
. (Join-Path $PSScriptRoot 'lib\tg.ps1')
. (Join-Path $PSScriptRoot 'lib\dns.ps1')
. (Join-Path $PSScriptRoot 'lib\doctor.ps1')
. (Join-Path $PSScriptRoot 'lib\vpn.ps1')
. (Join-Path $PSScriptRoot 'lib\tor.ps1')
. (Join-Path $PSScriptRoot 'lib\ytfix.ps1')

$AdminCommands = @('start','stop','restart','auto','try','install','uninstall','service','watchdog','clean','startall','stopall','startup','discordip')

# ------------------------------------------------------ состояние/стратегия
function Get-ActiveStrategy {
    $j = Read-Json $script:ActiveJson
    if ($j -and $j.Id) { return $j }
    if (Test-Path -LiteralPath $script:ActiveConf) {
        $t = Get-Content -LiteralPath $script:ActiveConf -Raw
        if ($t -match '--comment=(\S+)') {
            $s = Get-StrategyById $Matches[1]
            if ($s) { return [pscustomobject]@{ Id = $s.Id; Title = $s.Title; Updated = '' } }
        }
    }
    return $null
}

function Set-ActiveStrategy {
    param([string]$Id, [switch]$Start)
    $s = Get-StrategyById $Id
    if (-not $s) { Write-Err "Стратегия '$Id' не найдена"; return $false }
    New-StrategyConfig -Strategy $s -OutPath $script:ActiveConf -IncludeIpSet | Out-Null
    $obj = [pscustomobject]@{ Id = $s.Id; Title = $s.Title; Updated = (Get-Date).ToString('s') }
    Write-Json $obj $script:ActiveJson
    if ($Start) { return (Start-WinwsConfig -ConfigPath $script:ActiveConf) }
    return $true
}

function Clear-WinDivertLeftover {
    if (Test-WinwsRunning) { return }
    foreach ($n in @('WinDivert', 'WinDivert14')) {
        $s = Get-Service -Name $n -ErrorAction SilentlyContinue
        if ($s -and $s.Status -ne 'Stopped') {
            & sc.exe stop $n 2>&1 | Out-Null
            for ($i = 0; $i -lt 10; $i++) {
                Start-Sleep -Milliseconds 200
                $s2 = Get-Service -Name $n -ErrorAction SilentlyContinue
                if (-not $s2 -or $s2.Status -eq 'Stopped') { break }
            }
            & sc.exe delete $n 2>&1 | Out-Null
            Write-Info "почистил зависший драйвер $n"
        }
    }
}

# ------------------------------------------------------------------ статус
function Invoke-Status {
    Write-Banner ("ZAPRET X  {0}" -f $script:Version)
    $running = Test-WinwsRunning
    $svc = Get-ServiceState
    $active = Get-ActiveStrategy

    if ($running) {
        $pids = ((Get-WinwsProcess) | ForEach-Object { $_.Id }) -join ', '
        Write-Ok ("Обход РАБОТАЕТ (winws2, PID $pids)")
        if ($active) { Write-Info ("Стратегия: {0} - {1}" -f $active.Id, $active.Title) }
        else { Write-Warn 'Стратегия неизвестна (конфиг есть, но без комментария)' }
    } else {
        Write-Warn 'Обход выключен'
        if ($active) { Write-Info ("Выбрана стратегия: {0}" -f $active.Id) }
    }
    if ($svc -eq 'not-installed') { Write-Info 'Автозапуск: служба не установлена' }
    else { Write-Info ("Автозапуск: служба $($script:ServiceName) - $svc") }

    $tun = @(Get-VpnTunAdapters)
    if ($tun.Count -gt 0) {
        Write-Warn ('VPN активен: ' + (($tun | ForEach-Object { $_.Name }) -join ', '))
        Write-Info 'Пока VPN включён, обход DPI не нужен и может мешать'
    } else {
        Write-Info 'VPN: не активен'
    }

    $tg = Get-TgProxyInfo
    if ($tg.Running -and $tg.Port -gt 0 -and $tg.Relays -gt 0) {
        Write-Ok ("Telegram: прокси работает, 127.0.0.1:$($tg.Port), релеев $($tg.Relays)")
    } elseif ($tg.Running -and $tg.Port -gt 0) {
        Write-Warn ("Telegram: прокси слушает 127.0.0.1:$($tg.Port), но релеи Cloudflare не отвечают")
    } elseif ($tg.Running) {
        Write-Warn 'Telegram: процесс есть, порт не слушается'
    } else {
        Write-Info 'Telegram: прокси выключен'
    }

    $yt = Get-YtFixInfo
    if ($yt.Port) {
        Write-Ok ("YouTube: кэш-маршрут работает, 127.0.0.1:$($yt.PortNumber)")
    } elseif ($yt.Running) {
        Write-Warn 'YouTube: процесс есть, порт не слушается'
    } else {
        Write-Info 'YouTube: кэш-маршрут выключен'
    }
}

# ---------------------------------------------------------- запуск/остановка
function Invoke-StartCurrent {
    $active = Get-ActiveStrategy
    $id = 'base'
    if ($active) { $id = $active.Id }
    else { Write-Warn 'Стратегия не выбрана - запускаю базовую (base)' }

    Write-Step "Готовлю конфигурацию '$id'…"
    if (-not (Set-ActiveStrategy $id)) { return $false }
    Write-Step 'Запускаю winws2…'
    $ok = Start-WinwsConfig -ConfigPath $script:ActiveConf
    if (-not $ok) {
        Write-Warn 'Первая попытка не удалась - чищу драйвер и пробую ещё раз…'
        Clear-WinDivertLeftover
        Start-Sleep -Milliseconds 900
        $ok = Start-WinwsConfig -ConfigPath $script:ActiveConf
    }
    if (-not $ok) {
        Write-Err 'winws2 не запустился.'
        if ($script:LastWinwsError) { Write-Info $script:LastWinwsError }
        Write-Info ("Логи: " + $script:LogFile)
        return $false
    }
    Write-Ok 'Обход запущен'
    return $true
}

function Invoke-StopAll {
    $svc = Get-ServiceState
    if ($svc -eq 'Running') {
        Write-Step 'Останавливаю службу…'
        Stop-ZapretService | Out-Null
    }
    if (Test-WinwsRunning) {
        Write-Step 'Останавливаю winws2…'
        Stop-WinwsProcess | Out-Null
    } else {
        Write-Info 'winws2 не запущен'
    }
    Clear-WinDivertLeftover
    Write-Ok 'Обход остановлен'
}

# ------------------------------------------------ всё сразу: обход + Telegram
function Start-Everything {
    param([switch]$Quiet)
    if (-not $Quiet) { Write-Banner 'ЗАПУСК: обход DPI + Telegram' }

    $bypassOk = $false
    if (Test-WinwsRunning) {
        if (-not $Quiet) { Write-Info 'Обход DPI уже запущен' }
        $bypassOk = $true
    } else {
        $svc = Get-ServiceState
        if ($svc -ne 'not-installed') {
            if ($svc -ne 'Running') { Start-ZapretService | Out-Null }
            Start-Sleep -Milliseconds 800
            $bypassOk = (Test-WinwsRunning)
        }
        if (-not $bypassOk) { $bypassOk = (Invoke-StartCurrent) }
        if (-not $bypassOk) { Write-Err 'Обход DPI не запустился' }
    }

    $tgOk = $false
    $tgInfo = Get-TgProxyInfo
    if ($tgInfo.Running -and $tgInfo.Port -gt 0) {
        if (-not $Quiet) { Write-Info "Telegram-прокси уже запущен (127.0.0.1:$($tgInfo.Port))" }
        $tgOk = $true
    } else {
        $tgOk = (Start-TgProxy -Quiet:$Quiet)
    }

    $ytOk = Start-YtFix -Quiet:$Quiet

    if (-not $Quiet) {
        Write-Host ''
        if ($bypassOk) { Write-Ok 'YouTube и Discord - обход работает' } else { Write-Err 'Обход не поднялся' }
        if ($tgOk) { Write-Ok 'Telegram - прокси работает' } else { Write-Err 'Telegram-прокси не поднялся' }
        if ($ytOk) { Write-Ok 'YouTube - видео идёт через кэш провайдера' } else { Write-Warn 'YouTube-маршрут не поднялся - видео может не играть (меню 14)' }
        $i2 = Get-TgProxyInfo
        if ($tgOk -and $i2.Relays -eq 0 -and (Test-TgRelayProblem)) {
            Write-Host ''
            Write-Warn 'Telegram-прокси запущен, но релеи недоступны (список доменов устарел)'
            Write-Info 'Пока так: Telegram будет работать только через VPN'
        }
        Write-Host ''
        $suite = Invoke-ProbeSuite -Quick
        Write-ProbeTable $suite
    }
    return ($bypassOk -or $tgOk -or $ytOk)
}

function Stop-Everything {
    Invoke-StopAll
    Stop-TgProxy
    Write-Ok 'Всё остановлено'
}

function Invoke-Startup {
    # вызывается задачей при входе в систему
    Write-Log 'Автозапуск: старт'
    $svc = Get-ServiceState
    if ($svc -ne 'not-installed') {
        if ($svc -ne 'Running') { Start-ZapretService | Out-Null }
    } elseif (-not (Test-WinwsRunning)) {
        $a = Get-ActiveStrategy
        if ($a) { Set-ActiveStrategy $a.Id | Out-Null }
        Start-WinwsConfig -ConfigPath $script:ActiveConf | Out-Null
    }
    if (-not (Get-TgProxyInfo).Running) { Start-TgProxy -Quiet | Out-Null }
    if (-not (Get-YtFixInfo).Port) { Start-YtFix -Quiet | Out-Null }
    Write-Log 'Автозапуск: готово'
}

# ------------------------------------------------------------------- тесты
function Invoke-Test {
    param([switch]$Quick)
    Write-Banner 'ПРОВЕРКА ДОСТУПНОСТИ'
    if (-not (Test-WinwsRunning)) { Write-Warn 'Обход не запущен - проверяю "как есть"' }
    $suite = Invoke-ProbeSuite -Quick:$Quick
    Write-Host ''
    Write-ProbeTable $suite
    Write-Host ''
    $failedKeys = @($suite.Results | Where-Object { -not $_.Ok } | ForEach-Object { $_.Key })
    $onlyTelegram = ($failedKeys.Count -gt 0) -and (@($failedKeys | Where-Object { $_ -notin @('tgapi', 'tgweb') }).Count -eq 0)
    if ($onlyTelegram) {
        $tg = Get-TgProxyInfo
        Write-Warn 'Всё открывается, кроме Telegram напрямую.'
        if ($tg.Running -and $tg.Relays -gt 0) {
            Write-Info ("Telegram режется по IP, поэтому он идёт через встроенный прокси 127.0.0.1:$($tg.Port) - это нормально.")
        } else {
            Write-Info 'Telegram режется по IP. Встроенный прокси не поднят - меню 7.'
        }
    }
    elseif ($suite.Percent -ge 90) { Write-Ok 'Всё нужное открывается' }
    elseif ($suite.Percent -ge 60) { Write-Warn 'Работает частично - попробуй другую стратегию или автоподбор' }
    else { Write-Err 'Почти ничего не работает - нужен автоподбор или диагностика' }
    return $suite
}

function Test-OneStrategy {
    param($Strategy, [switch]$SkipStop)
    $cfg = Join-Path $script:ConfDir ('candidate-' + $Strategy.Id + '.conf')
    New-StrategyConfig -Strategy $Strategy -OutPath $cfg -IncludeIpSet | Out-Null
    Stop-WinwsProcess -Quiet | Out-Null
    Clear-WinDivertLeftover
    Start-Sleep -Milliseconds 1500
    if (-not (Start-WinwsConfig -ConfigPath $cfg)) {
        # первый запуск после kill/перезагрузки иногда упирается в ещё не выгруженный драйвер
        Clear-WinDivertLeftover
        Start-Sleep -Milliseconds 900
        if (-not (Start-WinwsConfig -ConfigPath $cfg)) {
            return [pscustomobject]@{ Id = $Strategy.Id; Title = $Strategy.Title; Score = 0; MaxScore = 0; Percent = 0; AvgMs = 0; Failed = ('не запускается: ' + $script:LastWinwsError); Suite = $null }
        }
    }
    Start-Sleep -Milliseconds 700
    $suite = Invoke-ProbeSuite -NoAbort
    $ms = 0; $cnt = 0
    foreach ($r in $suite.Results) { if ($r.Ok -and $r.Ms -gt 0) { $ms += $r.Ms; $cnt++ } }
    $avg = 0; if ($cnt -gt 0) { $avg = [int]($ms / $cnt) }
    $failed = @($suite.Results | Where-Object { -not $_.Ok } | ForEach-Object { $_.Key })
    if (-not $SkipStop) { Stop-WinwsProcess -Quiet | Out-Null }
    return [pscustomobject]@{
        Id = $Strategy.Id; Title = $Strategy.Title; Score = $suite.Score; MaxScore = $suite.MaxScore
        Percent = $suite.Percent; AvgMs = $avg; Failed = ($failed -join ','); Suite = $suite
    }
}

function Save-TestResults {
    param($Rows, $Baseline)
    $obj = [pscustomobject]@{
        Date     = (Get-Date).ToString('s')
        Baseline = $Baseline
        Rows     = $Rows
    }
    Write-Json $obj $script:ResultsJson
}

function Invoke-AutoSelect {
    Write-Banner 'АВТОПОДБОР СТРАТЕГИИ'
    if (-not (Test-Admin)) { Write-Err 'Нужны права администратора'; return $false }
    if (-not (Test-Path -LiteralPath $script:WinwsExe)) { Write-Err 'Нет winws2.exe - сборка повреждена'; return $false }

    Write-Step 'Останавливаю текущий обход…'
    $svcWas = Get-ServiceState
    if ($svcWas -ne 'not-installed') {
        Stop-ZapretService | Out-Null
        # на время замеров отключаем авто-перезапуск, иначе служба поднимет свой конфиг
        & sc.exe failure $script:ServiceName reset= 0 actions= '' 2>&1 | Out-Null
        Write-Info 'служба приостановлена на время замеров'
    }
    Stop-WinwsProcess -Quiet | Out-Null
    Start-Sleep -Milliseconds 400

    Write-Host ''
    Write-Host '  Базовый замер (без обхода):' -ForegroundColor White
    $baseSuite = Invoke-ProbeSuite -NoAbort
    $baseFailed = @($baseSuite.Results | Where-Object { -not $_.Ok } | ForEach-Object { $_.Key })
    Write-Host ("    {0}/{1} ({2}%)   не работает: {3}" -f $baseSuite.Score, $baseSuite.MaxScore, $baseSuite.Percent, $(if ($baseFailed.Count) { $baseFailed -join ', ' } else { 'ничего, всё открыто' })) -ForegroundColor Gray

    if ($baseSuite.Percent -ge 95) {
        Write-Warn 'Сейчас и так всё открывается (VPN включён или DPI не мешает).'
        Write-Info 'Автоподбор всё равно прогоню, но результат может быть "любая стратегия подходит".'
    }

    $dnsBad = Test-DnsBlockedHosts
    if ($dnsBad.Count -gt 0) {
        Write-Host ''
        Write-Warn ('DNS не находит: ' + ($dnsBad -join ', '))
        Write-Info 'Обход DPI не лечит DNS. Включи DoH (меню 8 -> 1), иначе эти сайты так и не откроются.'
    }

    $strategies = Get-Strategies
    $rows = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($s in $strategies) {
        $i++
        Write-Host ''
        Write-Host ("  [{0}/{1}] {2}" -f $i, $strategies.Count, $s.Title) -ForegroundColor White
        Write-Host ("        {0}" -f $s.Note) -ForegroundColor DarkGray
        $row = Test-OneStrategy -Strategy $s
        if ($row.MaxScore -gt 0) {
            Write-Host ("        результат: {0}/{1} ({2}%), средний отклик {3} мс" -f $row.Score, $row.MaxScore, $row.Percent, $row.AvgMs) -ForegroundColor Cyan
            if ($row.Failed) { Write-Host ("        не открылось: {0}" -f $row.Failed) -ForegroundColor DarkYellow }
        } else {
            Write-Host ("        {0}" -f $row.Failed) -ForegroundColor Red
        }
        [void]$rows.Add($row)
    }

    Write-Host ''
    Write-Banner 'ИТОГИ АВТОПОДБОРА'
    $ranked = @($rows | Where-Object { $_.MaxScore -gt 0 } | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'AvgMs'; Descending = $false })
    $place = 0
    foreach ($r in $ranked) {
        $place++
        $col = 'Gray'
        if ($place -eq 1) { $col = 'Green' } elseif ($r.Percent -ge 80) { $col = 'Cyan' } elseif ($r.Percent -lt 50) { $col = 'DarkGray' }
        Write-Host ("  {0,2}. {1,-14} {2,3}/{3,-3} {4,4}%   {5,5} мс   {6}" -f $place, $r.Id, $r.Score, $r.MaxScore, $r.Percent, $r.AvgMs, $r.Title) -ForegroundColor $col
    }
    if ($ranked.Count -eq 0) { Write-Err 'Ни одна стратегия не запустилась - запусти диагностику'; return $false }

    $best = $ranked[0]
    Save-TestResults -Rows $rows -Baseline ([pscustomobject]@{ Score = $baseSuite.Score; Max = $baseSuite.MaxScore; Percent = $baseSuite.Percent })

    Write-Host ''
    if ($best.Score -le $baseSuite.Score) {
        Write-Warn ("Лучшая стратегия ({0}) не лучше базового состояния - DPI сейчас не мешает." -f $best.Id)
        Write-Info 'Ставлю её всё равно: она не ухудшает, а когда DPI включится - заработает.'
    }
    Write-Ok ("Выбрана стратегия: {0} - {1}" -f $best.Id, $best.Title)
    Set-ActiveStrategy $best.Id | Out-Null
    if (-not (Start-WinwsConfig -ConfigPath $script:ActiveConf)) {
        Write-Err 'Не удалось запустить выбранную стратегию'
        return $false
    }
    Write-Step 'Контрольная проверка…'
    $verify = Invoke-ProbeSuite -Quick
    Write-ProbeTable $verify
    if ($verify.Percent -lt 60) { Write-Warn 'Контрольная проверка слабая - попробуй другой вариант или диагностику' }
    else { Write-Ok 'Обход работает' }

    $svc = Get-ServiceState
    Write-Host ''
    if ($svc -ne 'not-installed') {
        Write-Step 'Обновляю службу под новую стратегию…'
        if (Install-ZapretService -ConfigPath $script:ActiveConf) { Start-ZapretService | Out-Null }
    } else {
        Write-Info 'Автозапуск не установлен. Поставить? (меню -> Автозапуск)'
    }
    return $true
}

# ---------------------------------------------------------------- автозапуск
function Invoke-InstallService {
    param([string]$Id)
    if (-not (Test-Admin)) { Write-Err 'Нужны права администратора'; return $false }
    if ($Id) { Set-ActiveStrategy $Id | Out-Null }
    if (-not (Test-Path -LiteralPath $script:ActiveConf)) {
        $a = Get-ActiveStrategy
        if (-not $a) { Write-Warn 'Сначала выбери стратегию'; return $false }
        Set-ActiveStrategy $a.Id | Out-Null
    }
    if (Test-WinwsRunning) { Stop-WinwsProcess -Quiet | Out-Null }
    if (-not (Install-ZapretService -ConfigPath $script:ActiveConf)) { return $false }
    if (Start-ZapretService) { Write-Ok 'Служба запущена - обход включится сам при загрузке Windows' }
    else { Write-Warn 'Служба создана, но не стартовала. Проверь services.msc или перезагрузись.' }
    return $true
}

# -------------------------------------------------------------- меню выбора
function Show-StrategyMenu {
    Write-Banner 'ВЫБОР СТРАТЕГИИ'
    $strategies = Get-Strategies
    $active = Get-ActiveStrategy
    $n = 0
    foreach ($s in $strategies) {
        $n++
        $mark = '   '
        if ($active -and $active.Id -eq $s.Id) { $mark = ' * ' }
        Write-Host ("  {0}{1,2}. {2}" -f $mark, $n, $s.Title) -ForegroundColor White
        Write-Host ("        id: {0}   {1}" -f $s.Id, $s.Note) -ForegroundColor DarkGray
    }
    Write-Host ''
    Write-Host '  a. Автоподбор (прогнать все и выбрать лучшую)' -ForegroundColor Cyan
    Write-Host '  0. Назад' -ForegroundColor Gray
    $ch = Read-Host '  Номер стратегии'
    if ($ch -eq '0' -or $ch -eq '') { return }
    if ($ch -eq 'a' -or $ch -eq 'A') { Invoke-AutoSelect | Out-Null; return }
    $num = 0
    if (-not [int]::TryParse($ch, [ref]$num) -or $num -lt 1 -or $num -gt $strategies.Count) { Write-Err 'Нет такого номера'; return }
    $s = $strategies[$num - 1]
    Write-Step ("Выбрана {0}" -f $s.Id)
    if (-not (Set-ActiveStrategy $s.Id)) { return }
    if (-not (Start-WinwsConfig -ConfigPath $script:ActiveConf)) {
        Write-Err 'Не запустилась. Смотри лог.'
        return
    }
    Write-Ok 'Запущено. Проверяю…'
    $suite = Invoke-ProbeSuite -Quick
    Write-ProbeTable $suite
    if ($suite.Percent -ge 90) { Write-Ok 'Отлично, эта стратегия работает' }
    elseif ($suite.Percent -ge 60) { Write-Warn 'Частично. Попробуй другую или автоподбор' }
    else { Write-Err 'Плохо. Пробуй другую или автоподбор' }
    $svc = Get-ServiceState
    if ($svc -ne 'not-installed') {
        Write-Step 'Перезаписываю конфиг службы…'
        Install-ZapretService -ConfigPath $script:ActiveConf | Out-Null
        Start-ZapretService | Out-Null
    }
}

function Show-ServiceMenu {
    Write-Banner 'АВТОЗАПУСК'
    $svc = Get-ServiceState
    $active = Get-ActiveStrategy
    $tgAuto = Get-TgAutostart
    Write-Info ("Обход (служба ZapretX): {0}" -f $svc)
    Write-Info ("Telegram-прокси:         {0}" -f $tgAuto)
    if ($active) { Write-Info ("Стратегия: {0} - {1}" -f $active.Id, $active.Title) }
    Write-Host ''
    Write-Host '  1. Включить / обновить автозапуск (обход + Telegram)' -ForegroundColor Cyan
    Write-Host '  2. Выключить автозапуск' -ForegroundColor White
    Write-Host '  3. Запустить службу обхода сейчас' -ForegroundColor White
    Write-Host '  4. Остановить службу обхода' -ForegroundColor White
    Write-Host '  5. Сторож (перезапуск при падении)' -ForegroundColor White
    Write-Host '  0. Назад' -ForegroundColor Gray
    $ch = Read-Host '  Выбор'
    switch ($ch) {
        '1' { Install-Autostart }
        '2' { Remove-Autostart }
        '3' { if (Start-ZapretService) { Write-Ok 'Служба запущена' } else { Write-Err 'Не стартовала' } }
        '4' { if (Stop-ZapretService) { Write-Ok 'Служба остановлена' } else { Write-Err 'Не остановилась' } }
        '5' { Show-WatchdogMenu }
    }
}

function Install-Autostart {
    if (-not (Test-Admin)) { Write-Err 'Нужны права администратора'; return }
    if ($Arg1) { Set-ActiveStrategy $Arg1 | Out-Null }
    $active = Get-ActiveStrategy
    if (-not $active) { Write-Warn 'Сначала выбери стратегию (пункт 4 или 5)'; return }
    Invoke-InstallService -Id $active.Id | Out-Null
    Set-TgAutostart
    Write-Host ''
    Write-Ok 'Автозапуск включён: при входе в Windows поднимутся и обход, и Telegram-прокси'
    Write-Info 'Выключить: меню -> 6 -> 2'
}

function Remove-Autostart {
    if (-not (Test-Admin)) { Write-Err 'Нужны права администратора'; return }
    Uninstall-ZapretService | Out-Null
    Set-TgAutostart -Remove
    Disable-Watchdog
    Write-Ok 'Автозапуск выключен'
}

function Show-WatchdogMenu {
    Write-Banner 'СТОРОЖ'
    $task = Get-WatchdogTask
    Write-Info ("Задача сторожа: {0}" -f $task)
    Write-Host ''
    Write-Host '  1. Включить (проверка каждые 5 минут)' -ForegroundColor White
    Write-Host '  2. Выключить' -ForegroundColor White
    Write-Host '  0. Назад' -ForegroundColor Gray
    $ch = Read-Host '  Выбор'
    switch ($ch) {
        '1' { Enable-Watchdog }
        '2' { Disable-Watchdog }
    }
}

function Get-WatchdogTask {
    try { return [string](Get-ScheduledTask -TaskName 'ZapretXWatchdog' -ErrorAction Stop).State }
    catch { return 'not-installed' }
}

function Enable-Watchdog {
    if (-not (Test-Admin)) { Write-Err 'Нужны права администратора'; return }
    $ps = (Get-Process -Id $PID).Path
    $args = '-NoProfile -ExecutionPolicy Bypass -File "' + $script:MainScript + '" watchdog'
    $action = New-ScheduledTaskAction -Execute $ps -Argument $args
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(2) -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration ([TimeSpan]::MaxValue)
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName 'ZapretXWatchdog' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    Write-Ok 'Сторож включён: раз в 5 минут проверяет winws2 и поднимает службу'
}

function Disable-Watchdog {
    try { Unregister-ScheduledTask -TaskName 'ZapretXWatchdog' -Confirm:$false -ErrorAction Stop; Write-Ok 'Сторож выключен' }
    catch { Write-Warn 'Сторож не был включён' }
}

function Invoke-Watchdog {
    $svc = Get-ServiceState
    if ($svc -ne 'not-installed' -and -not (Test-WinwsRunning)) {
        Write-Log 'Сторож: winws2 не работает, поднимаю службу' 'WARN'
        Start-ZapretService | Out-Null
    }
    if ((Get-TgAutostart) -ne 'not-installed' -and -not (Get-TgProxyInfo).Running) {
        Write-Log 'Сторож: Telegram-прокси упал, поднимаю' 'WARN'
        Start-TgProxy -Quiet | Out-Null
    }
}

function Show-TgMenu {
    Write-Banner 'TELEGRAM'
    Show-TgStatus
    Write-Host ''
    Write-Host '  1. Запустить tg-ws-proxy' -ForegroundColor White
    Write-Host '  2. Остановить tg-ws-proxy' -ForegroundColor White
    Write-Host '  3. Автозапуск при входе: включить' -ForegroundColor White
    Write-Host '  4. Автозапуск: выключить' -ForegroundColor White
    Write-Host '  5. Указать путь к TgWsProxy_windows.exe' -ForegroundColor White
    Write-Host '  0. Назад' -ForegroundColor Gray
    $ch = Read-Host '  Выбор'
    switch ($ch) {
        '1' { Start-TgProxy | Out-Null }
        '2' { Stop-TgProxy | Out-Null }
        '3' { Set-TgAutostart }
        '4' { Set-TgAutostart -Remove }
        '5' {
            $p = Read-Host '  Полный путь к файлу'
            if ($p) { Set-TgProxyPath $p.Trim('"') | Out-Null }
        }
    }
}

function Show-DnsMenu {
    Write-Banner 'DNS / YOUTUBE'
    Show-DnsStatus
    Write-Host ''
    Write-Host '  1. Включить DoH (быстрый и защищённый DNS)' -ForegroundColor White
    Write-Host '  2. Вернуть DNS как было' -ForegroundColor White
    Write-Host '  0. Назад' -ForegroundColor Gray
    $ch = Read-Host '  Выбор'
    switch ($ch) {
        '1' { Enable-Doh | Out-Null }
        '2' { Disable-Doh | Out-Null }
    }
}

function Show-Logs {
    Write-Banner 'ЛОГИ'
    Write-Info $script:LogFile
    if (Test-Path -LiteralPath $script:LogFile) {
        $lines = Get-Content -LiteralPath $script:LogFile -Tail 30
        Write-Host ''
        foreach ($l in $lines) { Write-Host ('   ' + $l) -ForegroundColor DarkGray }
    } else {
        Write-Warn 'Лог пока пустой'
    }
    $dbg = Join-Path $script:LogsDir 'winws-debug.txt'
    if (Test-Path -LiteralPath $dbg) {
        Write-Host ''
        Write-Host '  Последние строки winws2:' -ForegroundColor White
        Get-Content -LiteralPath $dbg -Tail 15 | ForEach-Object { Write-Host ('   ' + $_) -ForegroundColor DarkGray }
    }
}

# --------------------------------------------------------- YouTube-маршрут
function Show-YtFixMenu {
    while ($true) {
        Show-YtFixStatus
        Write-Host ''
        Write-Host '  1. Включить маршрут и настроить браузер' -ForegroundColor Cyan
        Write-Host '  2. Выключить маршрут'
        Write-Host '  3. Проверить маршрут'
        Write-Host '  4. Убрать настройку прокси из браузера'
        Write-Host '  0. Назад' -ForegroundColor Gray
        Write-Host ''
        $ch = Read-Host '  Выбор'
        switch ($ch) {
            '1' { Start-YtFix | Out-Null }
            '2' { Stop-YtFix }
            '3' { if (Test-YtFixEndpoint) { Write-Ok 'Маршрут отвечает' } else { Write-Err 'Маршрут не отвечает - смотри лог' } }
            '4' { Remove-YtFixZenProxy }
            '0' { return }
        }
    }
}

# ------------------------------------------------------------------- меню
function Show-MainMenu {
    while ($true) {
        Write-Host ''
        Write-Banner ("ZAPRET X  {0}   YouTube + Discord + Telegram" -f $script:Version)
        $running = Test-WinwsRunning
        $svc = Get-ServiceState
        $active = Get-ActiveStrategy
        $tun = @(Get-VpnTunAdapters)
        $stateTxt = 'выключен'
        $stateCol = 'Yellow'
        if ($running) { $stateTxt = 'РАБОТАЕТ'; $stateCol = 'Green' }
        Write-Host ('   Обход: ' + $stateTxt) -ForegroundColor $stateCol -NoNewline
        if ($active) { Write-Host ("   ({0})" -f $active.Id) -ForegroundColor DarkGray } else { Write-Host '' }
        Write-Host ('   Служба: ' + $svc) -ForegroundColor DarkGray -NoNewline
        if ($tun.Count -gt 0) { Write-Host ('   |  VPN: ' + (($tun | ForEach-Object { $_.Name }) -join ',')) -ForegroundColor Yellow } else { Write-Host '   |  VPN: нет' -ForegroundColor DarkGray }
        Write-Host ''
        $tgInfo = Get-TgProxyInfo
        $tgTxt = 'Telegram: выключен'
        $tgCol = 'DarkGray'
        if ($tgInfo.Running -and $tgInfo.Relays -gt 0) { $tgTxt = 'Telegram: работает (релеи есть)'; $tgCol = 'Green' }
        elseif ($tgInfo.Running) { $tgTxt = 'Telegram: прокси есть, релеев нет'; $tgCol = 'Yellow' }
        Write-Host ('   ' + $tgTxt) -ForegroundColor $tgCol
        $ytInfo = Get-YtFixInfo
        if ($ytInfo.Port) { Write-Host '   YouTube: кэш-маршрут активен' -ForegroundColor Green }
        elseif ($ytInfo.Running) { Write-Host '   YouTube: маршрут запускается' -ForegroundColor Yellow }
        else { Write-Host '   YouTube: кэш-маршрут выключен' -ForegroundColor DarkGray }
        Write-Host ''
        Write-Host '    1. ЗАПУСТИТЬ ВСЁ (обход + Telegram)' -ForegroundColor Cyan
        Write-Host '    2. Остановить всё'
        Write-Host '    3. Проверить, что открывается'
        Write-Host '    4. Автоподбор стратегии'
        Write-Host '    5. Выбрать стратегию вручную'
        Write-Host '    6. Автозапуск'
        Write-Host '    7. Telegram отдельно'
        Write-Host '    8. DNS и серверы YouTube'
        Write-Host '    9. Диагностика'
        Write-Host '   10. Логи'
        Write-Host '   11. Discord: подобрать рабочий IP'
        Write-Host '   12. Happ (VPN): открыть'
        Write-Host '   13. Tor (Snowflake): маршрут для видео'
        Write-Host '   14. YouTube: кэш-маршрут (видео без тормозов)'
        Write-Host '    0. Выход' -ForegroundColor Gray
        Write-Host ''
        $ch = Read-Host '   Выбор'
        switch ($ch) {
            '1' { Start-Everything | Out-Null }
            '2' { Stop-Everything }
            '3' { Invoke-Test | Out-Null }
            '4' { Invoke-AutoSelect | Out-Null }
            '5' { Show-StrategyMenu }
            '6' { Show-ServiceMenu }
            '7' { Show-TgMenu }
            '8' { Show-DnsMenu }
            '9' {
                Invoke-Doctor | Out-Null
                Write-Host ''
                $a = Read-Host '  Добавить папку Zapret в исключения Defender? (y/n)'
                if ($a -eq 'y' -or $a -eq 'Y') { Add-DefenderExclusionForZapret }
            }
            '10' { Show-Logs }
            '11' { Invoke-DiscordPin }
            '12' { Open-Happ | Out-Null }
            '13' { Start-Tor | Out-Null }
            '14' { Show-YtFixMenu }
            '0' { return }
        }
        if ($Command -eq 'menu-once') { return }
    }
}

# ----------------------------------------------------- Discord: подбор IP
function Invoke-DiscordPin {
    <# Переподбирает рабочий адрес Cloudflare для Discord и обновляет hosts. #>
    $tool = Join-Path $script:Root 'tools\discord-ipfix.ps1'
    if (-not (Test-Path -LiteralPath $tool)) { Write-Err 'Нет файла tools\discord-ipfix.ps1'; return }
    Write-Step 'Подбираю рабочий адрес Cloudflare для Discord…'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $tool
    Write-Ok 'Готово. Лог: logs\discord-ipfix.log'
}

# --------------------------------------------------------------- диспетчер
if (-not (Test-Admin) -and ($AdminCommands -contains $Command)) {
    Write-Warn 'Запрашиваю права администратора…'
    $code = Invoke-Elevated -Arguments (@($Command, $Arg1, $Arg2) | Where-Object { $_ })
    exit $code
}

switch ($Command.ToLower()) {
    'menu'     { Show-MainMenu }
    'startall' { Start-Everything | Out-Null }
    'stopall'  { Stop-Everything }
    'startup'  { Invoke-Startup }
    'status'   { Invoke-Status }
    'start'    { Invoke-StartCurrent | Out-Null }
    'stop'     { Invoke-StopAll }
    'restart'  { Invoke-StopAll; Start-Sleep -Milliseconds 300; Invoke-StartCurrent | Out-Null }
    'test'     { Invoke-Test -Quick:($Arg1 -eq 'quick') | Out-Null }
    'auto'     { Invoke-AutoSelect | Out-Null }
    'try'      {
        $s = Get-StrategyById $Arg1
        if (-not $s) { Write-Err "Нет стратегии '$($Arg1)'. Список: zapret.cmd list"; exit 2 }
        $row = Test-OneStrategy -Strategy $s
        Write-Host ("  {0}: {1}/{2} ({3}%)" -f $row.Id, $row.Score, $row.MaxScore, $row.Percent)
        if ($row.Suite) { Write-ProbeTable $row.Suite }
    }
    'list'     {
        Write-Banner 'СТРАТЕГИИ'
        $n = 0
        foreach ($s in (Get-Strategies)) {
            $n++
            Write-Host ("  {0,2}. {1,-14} {2}" -f $n, $s.Id, $s.Title) -ForegroundColor White
            Write-Host ("      {0}" -f $s.Note) -ForegroundColor DarkGray
        }
    }
    'install'  { if ($Arg1) { Set-ActiveStrategy $Arg1 | Out-Null }; Install-Autostart }
    'uninstall'{ Uninstall-ZapretService | Out-Null; Stop-WinwsProcess -Quiet | Out-Null }
    'service'  {
        switch ($Arg1) {
            'start'  { if (Start-ZapretService) { Write-Ok 'запущена' } else { Write-Err 'не стартовала' } }
            'stop'   { if (Stop-ZapretService) { Write-Ok 'остановлена' } else { Write-Err 'не остановилась' } }
            'status' { Invoke-Status }
            default  { Write-Info ("служба: " + (Get-ServiceState)) }
        }
    }
    'doctor'   { Invoke-Doctor | Out-Null }
    'fix-av'   { Add-DefenderExclusionForZapret }
    'dns'      {
        switch ($Arg1) {
            'on'     { Enable-Doh | Out-Null }
            'off'    { Disable-Doh | Out-Null }
            'status' { Show-DnsStatus }
            default  { Show-DnsStatus }
        }
    }
    'tg'       {
        switch ($Arg1) {
            'status'   { Show-TgStatus }
            'start'    { Start-TgProxy | Out-Null }
            'stop'     { Stop-TgProxy | Out-Null }
            'autostart'{ Set-TgAutostart }
            'noautostart' { Set-TgAutostart -Remove }
            'setpath'  { if ($Arg2) { Set-TgProxyPath $Arg2 | Out-Null } else { Write-Err 'Укажи путь вторым аргументом' } }
            default    { Show-TgStatus }
        }
    }
    'logs'     { Show-Logs }
    'discordip'{ Invoke-DiscordPin }
    'happ'     {
        switch ($Arg1) {
            'open'   { Open-Happ | Out-Null }
            'stop'   { Stop-Happ }
            'status' { Show-HappStatus }
            default  { Show-HappStatus }
        }
    }
    'tor'      {
        switch ($Arg1) {
            'start'  { Start-Tor | Out-Null }
            'stop'   { Stop-Tor }
            'pac'    { New-TorPac }
            'status' { Show-TorStatus }
            default  { Show-TorStatus }
        }
    }
    'ytfix'    {
        switch ($Arg1) {
            'start'  { Start-YtFix | Out-Null }
            'stop'   { Stop-YtFix }
            'status' { Show-YtFixStatus }
            'test'   { if (Test-YtFixEndpoint) { Write-Ok 'Маршрут отвечает' } else { Write-Err 'Маршрут не отвечает - смотри лог' } }
            'zen'    { Set-YtFixZenProxy | Out-Null }
            'unzen'  { Remove-YtFixZenProxy }
            'untrust'{ Remove-YtFixTrust; Remove-YtFixZenProxy; Write-Ok 'CA убран, настройки браузера возвращены' }
            'pac'    { New-YtFixPac; Write-Ok ('PAC: ' + $script:YtFixPac) }
            default  { Show-YtFixStatus }
        }
    }
    'watchdog' { Invoke-Watchdog }
    'clean'    { Invoke-StopAll; Clear-WinDivertLeftover; Write-Ok 'Почищено' }
    default    { Show-MainMenu }
}
