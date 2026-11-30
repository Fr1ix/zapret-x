# =====================================================================
#  Zapret X - диагностика
# =====================================================================

function New-Check {
    param([string]$Name, [string]$Status, [string]$Detail = '', [string]$Advice = '')
    return [pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail; Advice = $Advice }
}

function Get-RuCacheHint {
    param([string]$Ip)
    if (-not $Ip) { return $false }
    $ru = @('178.66.', '95.108.', '5.255.', '213.180.', '87.250.', '37.9.', '94.190.', '217.20.', '185.32.', '194.186.')
    foreach ($p in $ru) { if ($Ip.StartsWith($p)) { return $true } }
    return $false
}

function Invoke-Doctor {
    param([switch]$Deep)
    Write-Banner 'ДИАГНОСТИКА ZAPRET X'
    $checks = New-Object System.Collections.ArrayList

    # --- 1. права
    if (Test-Admin) { [void]$checks.Add((New-Check 'Права администратора' 'ok' 'есть')) }
    else { [void]$checks.Add((New-Check 'Права администратора' 'na' 'нет (запущено без повышения)' 'Для запуска/установки нужен администратор. Запусти zapret.cmd')) }

    # --- 2. файлы
    $need = @('winws2.exe', 'WinDivert.dll', 'WinDivert64.sys', 'cygwin1.dll')
    $missing = @()
    foreach ($f in $need) { if (-not (Test-Path -LiteralPath (Join-Path $script:Root $f))) { $missing += $f } }
    if ($missing.Count -eq 0) { [void]$checks.Add((New-Check 'Файлы winws2/WinDivert' 'ok' 'все на месте')) }
    else { [void]$checks.Add((New-Check 'Файлы winws2/WinDivert' 'fail' ('нет: ' + ($missing -join ', ')) 'Распакуй сборку заново')) }
    $luaOk = (Test-Path (Join-Path $script:LuaDir 'zapret-lib.lua')) -and (Test-Path (Join-Path $script:LuaDir 'zapret-antidpi.lua'))
    if ($luaOk) { [void]$checks.Add((New-Check 'Lua-библиотеки' 'ok' 'zapret-lib + zapret-antidpi')) }
    else { [void]$checks.Add((New-Check 'Lua-библиотеки' 'fail' 'не найдены' 'Восстанови папку lua')) }

    # --- 3. служба и процесс
    $svc = Get-ServiceState
    if ($svc -eq 'Running') { [void]$checks.Add((New-Check 'Служба ZapretX' 'ok' 'работает')) }
    elseif ($svc -eq 'not-installed') { [void]$checks.Add((New-Check 'Служба ZapretX' 'warn' 'не установлена' 'Меню -> Установить автозапуск')) }
    else { [void]$checks.Add((New-Check 'Служба ZapretX' 'warn' $svc 'Перезапусти службу')) }

    if (Test-WinwsRunning) {
        $procs = Get-WinwsProcess
        [void]$checks.Add((New-Check 'Процесс winws2' 'ok' ("PID " + (($procs | ForEach-Object { $_.Id }) -join ', '))))
    } else {
        [void]$checks.Add((New-Check 'Процесс winws2' 'warn' 'не запущен' 'Меню -> Запустить обход'))
    }

    # --- 4. драйвер WinDivert
    $drv = Get-Service -Name 'WinDivert' -ErrorAction SilentlyContinue
    if ($drv) {
        if ($drv.Status -eq 'Running' -and -not (Test-WinwsRunning)) {
            [void]$checks.Add((New-Check 'Драйвер WinDivert' 'warn' 'служба висит, а winws2 нет' 'Меню -> Остановить обход (чистит драйвер)'))
        } elseif ($drv.Status -eq 'Stopped') {
            [void]$checks.Add((New-Check 'Драйвер WinDivert' 'ok' 'остановлен (норма, когда обход выключен)'))
        } else {
            [void]$checks.Add((New-Check 'Драйвер WinDivert' 'ok' 'работает'))
        }
    } else {
        [void]$checks.Add((New-Check 'Драйвер WinDivert' 'ok' 'не загружен'))
    }

    # --- 5. конфликты
    $conf = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^(goodbyedpi|GoodbyeDPI|byedpi|ciadpi|nfqws|spoofdpi|zapret|winws)$' -and $_.Id -ne $PID })
    if ($conf.Count -gt 0) {
        [void]$checks.Add((New-Check 'Другие обходы DPI' 'warn' (($conf | ForEach-Object { "$($_.ProcessName) (PID $($_.Id))" }) -join ', ') 'Закрой их - два обхода одновременно конфликтуют'))
    } else {
        [void]$checks.Add((New-Check 'Другие обходы DPI' 'ok' 'не найдены'))
    }

    # --- 6. VPN / TUN
    $tun = @(Get-VpnTunAdapters)
    if ($tun.Count -gt 0) {
        [void]$checks.Add((New-Check 'VPN / TUN адаптер' 'warn' (($tun | ForEach-Object { "$($_.Name) [$($_.InterfaceDescription)]" }) -join '; ') 'Пока VPN включён, обход DPI бесполезен, а иногда и вреден. Выключи VPN и перепроверь.'))
    } else {
        [void]$checks.Add((New-Check 'VPN / TUN адаптер' 'ok' 'не активен'))
    }

    # --- 7. защитник / антивирус
    try {
        $pref = Get-MpPreference -ErrorAction Stop
        $excl = @($pref.ExclusionPath)
        if ($excl -contains $script:Root -or ($excl | Where-Object { $_ -eq $script:Root })) {
            [void]$checks.Add((New-Check 'Исключение в Defender' 'ok' $script:Root))
        } else {
            [void]$checks.Add((New-Check 'Исключение в Defender' 'warn' 'папка не исключена' 'Меню -> Доктор -> добавить исключение (WinDivert часто ловят антивирусы)'))
        }
    } catch {
        [void]$checks.Add((New-Check 'Исключение в Defender' 'na' 'Defender недоступен'))
    }

    # --- 8. DNS
    $dnsSrv = @()
    try {
        $act = Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $_.IPv4DefaultGateway -ne $null }
        foreach ($a in $act) { $dnsSrv += @($a.DNSServer | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses }) }
    } catch { }
    $dnsSrv = @($dnsSrv | Where-Object { $_ } | Select-Object -Unique)
    $doh = Get-DohActiveInfo
    if ($doh.Active.Count -gt 0) {
        [void]$checks.Add((New-Check 'DNS over HTTPS' 'ok' ('включён для ' + ($doh.Active -join ', '))))
    } else {
        $dnsTxt = if ($doh.Servers.Count) { $doh.Servers -join ', ' } else { 'DHCP' }
        [void]$checks.Add((New-Check 'DNS over HTTPS' 'warn' ('не настроен, DNS: ' + $dnsTxt) 'Для YouTube полезно: меню -> 8 -> 1'))
    }

    # --- 9. кэш Google (российские серверы YouTube)
    $gvHost = 'rr1---sn-gvnuxaxjvh-o8ge.googlevideo.com'
    $gvIp = Resolve-ProbeHost $gvHost -TimeoutMs 2500
    if ($gvIp) {
        if (Get-RuCacheHint $gvIp) {
            [void]$checks.Add((New-Check 'Серверы видео YouTube' 'warn' "$gvHost -> $gvIp (похоже на российский кэш)" 'Видео может тормозить даже с обходом. Помогает DoH или VPN.'))
        } else {
            [void]$checks.Add((New-Check 'Серверы видео YouTube' 'ok' "$gvHost -> $gvIp"))
        }
    } else {
        [void]$checks.Add((New-Check 'Серверы видео YouTube' 'warn' 'имя не разрешается' 'Проверь DNS'))
    }

    # --- 10. IPv6
    $v6 = Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object { $_.PrefixOrigin -ne 'WellKnown' -and $_.IPAddress -notmatch '^fe80|^::1' }
    if ($v6) { [void]$checks.Add((New-Check 'IPv6' 'warn' (($v6 | ForEach-Object { $_.IPAddress }) -join ', ') 'Обход работает по IPv4. Если IPv6 рабочий - часть трафика идёт мимо обхода.')) }
    else { [void]$checks.Add((New-Check 'IPv6' 'ok' 'глобального IPv6 нет')) }

    # --- 11. hosts (Telegram Web)
    $hosts = Join-Path $env:windir 'System32\drivers\etc\hosts'
    $hasTg = $false
    if (Test-Path $hosts) {
        $hasTg = [bool]((Get-Content $hosts -ErrorAction SilentlyContinue) | Where-Object { $_ -match 'telegram' })
    }
    if ($hasTg) { [void]$checks.Add((New-Check 'hosts для Telegram' 'ok' 'записи есть')) }
    else { [void]$checks.Add((New-Check 'hosts для Telegram' 'na' 'записей нет (для Desktop не нужно, для Web может помочь)')) }

    # --- 12. конфиг
    if (-not (Test-Path -LiteralPath $script:ActiveConf)) {
        [void]$checks.Add((New-Check 'Конфигурация winws2' 'warn' 'ещё не создавалась' 'Меню -> 2. Запустить обход'))
    } elseif (-not (Test-Admin)) {
        [void]$checks.Add((New-Check 'Конфигурация winws2' 'na' 'проверка только с правами администратора'))
    } else {
        $v = Test-ConfigValid -ConfigPath $script:ActiveConf
        if ($v.Ok) { [void]$checks.Add((New-Check 'Конфигурация winws2' 'ok' 'синтаксис в порядке')) }
        else { [void]$checks.Add((New-Check 'Конфигурация winws2' 'fail' $v.Output 'Перегенерируй конфиг (меню -> Запустить стратегию)')) }
    }

    # --- 13. интернет
    $sanity = Invoke-TlsProbe -Key 'sanity' -Title 'интернет' -HostName 'connectivitycheck.gstatic.com' -Path '/generate_204' -ExpectStatus 204 -Weight 1 -TimeoutMs 4000
    if ($sanity.Ok) { [void]$checks.Add((New-Check 'Интернет' 'ok' "$($sanity.Ms) мс")) }
    else { [void]$checks.Add((New-Check 'Интернет' 'fail' "$($sanity.Stage) $($sanity.Error)" 'Сначала починить интернет, потом обход')) }

    # --- вывод
    $okC = 0; $warnC = 0; $failC = 0
    Write-Host ''
    foreach ($c in $checks) {
        $mark = '  -  '; $col = 'Gray'
        switch ($c.Status) {
            'ok'   { $mark = ' [+] '; $col = 'Green';  $okC++ }
            'warn' { $mark = ' [!] '; $col = 'Yellow'; $warnC++ }
            'fail' { $mark = ' [x] '; $col = 'Red';    $failC++ }
            default { $mark = ' [.] '; $col = 'DarkGray' }
        }
        Write-Host ($mark + $c.Name.PadRight(30) + ' ' + $c.Detail) -ForegroundColor $col
        if ($c.Advice) { Write-Host ('        -> ' + $c.Advice) -ForegroundColor DarkGray }
    }
    Write-Host ''
    Write-Host ("  Итог: ок {0}, предупреждений {1}, ошибок {2}" -f $okC, $warnC, $failC) -ForegroundColor Cyan
    if ($failC -gt 0) { Write-Warn 'Есть критические проблемы - обход не заработает, пока их не исправить' }
    return $checks
}

function Add-DefenderExclusionForZapret {
    if (-not (Test-Admin)) { Write-Err 'Нужны права администратора'; return }
    try {
        Add-MpPreference -ExclusionPath $script:Root -ErrorAction Stop
        Write-Ok "Папка $($script:Root) добавлена в исключения Defender"
        Write-Info 'WinDivert.dll и WinDivert64.sys больше не будут удаляться антивирусом'
    } catch {
        Write-Warn "Не получилось добавить исключение: $($_.Exception.Message)"
        Write-Info 'Если стоит сторонний антивирус - добавь папку вручную'
    }
}
