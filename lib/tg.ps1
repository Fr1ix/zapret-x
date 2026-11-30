# =====================================================================
#  Zapret X - Telegram через tg-ws-proxy (встроен в сборку)
#  Одна папка, один запуск: обход DPI и Telegram-прокси живут вместе.
# =====================================================================

$script:TgTaskName = 'ZapretX'
$script:TgBundled  = Join-Path $script:Root 'tg\TgWsProxy_windows.exe'
$script:TgConfigDir = Join-Path $env:APPDATA 'TgWsProxy'

function Get-TgProxyPath {
    if (Test-Path -LiteralPath $script:TgBundled) { return $script:TgBundled }
    $st = Get-State
    if ($st.PSObject.Properties.Name -contains 'TgProxyPath' -and $st.TgProxyPath) {
        if (Test-Path -LiteralPath $st.TgProxyPath) { return $st.TgProxyPath }
    }
    $candidates = @(
        'C:\TgWsProxy_windows.exe',
        (Join-Path $env:USERPROFILE 'TgWsProxy_windows.exe'),
        (Join-Path $env:USERPROFILE 'Downloads\TgWsProxy_windows.exe'),
        (Join-Path $env:USERPROFILE 'Desktop\TgWsProxy_windows.exe')
    )
    foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
    return $null
}

function Set-TgProxyPath {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { Write-Err "Файл не найден: $Path"; return $false }
    $st = Get-State
    $st | Add-Member -NotePropertyName TgProxyPath -NotePropertyValue $Path -Force
    Write-Json $st $script:StateJson
    Write-Ok "Путь к tg-ws-proxy сохранён: $Path"
    return $true
}

function Get-TgProxyInfo {
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -match '^(TgWsProxy|tg-ws-proxy|tgwsproxy)' -or
        ($_.Path -and ($_.Path -match 'TgWsProxy|tg-ws-proxy'))
    })
    $info = [pscustomobject]@{
        Running = ($procs.Count -gt 0)
        Pid     = 0
        Path    = $null
        Port    = 0
        Ports   = @()
        Healthy = $false
        Relays  = 0
    }
    if ($procs.Count -gt 0) {
        try { $info.Path = $procs[0].Path } catch { }
        foreach ($p in $procs) {
            $ports = @(Get-ListeningPorts -ProcessId $p.Id)
            $cand = @($ports | Where-Object { $_ -gt 100 -and $_ -lt 65000 } | Sort-Object)
            $relay = @(Get-NetTCPConnection -OwningProcess $p.Id -ErrorAction SilentlyContinue |
                Where-Object { $_.State -eq 'Established' -and $_.RemoteAddress -notmatch '^(127\.|::1|0\.0\.0\.0)' })
            if ($relay.Count -gt $info.Relays) { $info.Relays = $relay.Count }
            if ($cand.Count -gt 0 -and $info.Port -eq 0) {
                $info.Pid = $p.Id
                $info.Ports = $ports
                $info.Port = $cand[0]
                $info.Healthy = (Test-TcpPort -TargetHost '127.0.0.1' -Port $cand[0] -TimeoutMs 1200)
            }
        }
        if ($info.Pid -eq 0) { $info.Pid = $procs[0].Id }
    } else {
        $info.Path = Get-TgProxyPath
    }
    return $info
}

function Get-TgLogTail {
    param([int]$Lines = 40)
    $log = Join-Path $script:TgConfigDir 'proxy.log'
    if (-not (Test-Path -LiteralPath $log)) { return @() }
    try { return @(Get-Content -LiteralPath $log -Tail $Lines -Encoding UTF8) } catch { return @() }
}

function Test-TgRelayProblem {
    <# Ищем в свежем логе признаки, что релеи Cloudflare не строятся. #>
    $tail = Get-TgLogTail -Lines 60
    if ($tail.Count -eq 0) { return $false }
    $recent = @($tail | Where-Object { $_ -match 'WS pool refill failed|CF proxy failed|pool.*failed' })
    return ($recent.Count -gt 0)
}

function Start-TgProxy {
    param([switch]$Quiet)
    $info = Get-TgProxyInfo
    if ($info.Running) {
        if (-not $Quiet) { Write-Info 'tg-ws-proxy уже запущен' }
        return $true
    }
    $path = Get-TgProxyPath
    if (-not $path) {
        Write-Err 'Не нашёл TgWsProxy_windows.exe — положи его в папку tg рядом с программой'
        return $false
    }
    try {
        Start-Process -FilePath $path -WorkingDirectory (Split-Path -Parent $path) -WindowStyle Minimized | Out-Null
        if (-not $Quiet) { Write-Step 'Запускаю Telegram-прокси…' }
        for ($i = 0; $i -lt 20; $i++) {
            Start-Sleep -Milliseconds 500
            $cur = Get-TgProxyInfo
            if ($cur.Running -and $cur.Port -gt 0) {
                if (-not $Quiet) { Write-Ok "Telegram-прокси слушает 127.0.0.1:$($cur.Port)" }
                return $true
            }
        }
        Write-Warn 'Процесс есть, но порт не слушается'
        return $false
    } catch {
        Write-Err "Не удалось запустить: $($_.Exception.Message)"
        return $false
    }
}

function Stop-TgProxy {
    param([switch]$Quiet)
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -match '^(TgWsProxy|tg-ws-proxy|tgwsproxy)'
    })
    if ($procs.Count -eq 0) {
        if (-not $Quiet) { Write-Info 'Telegram-прокси не запущен' }
        return $true
    }
    foreach ($p in $procs) { try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { } }
    Start-Sleep -Milliseconds 600
    if (-not $Quiet) { Write-Ok 'Telegram-прокси остановлен' }
    return $true
}

function Get-TgAutostart {
    try {
        $t = Get-ScheduledTask -TaskName $script:TgTaskName -ErrorAction Stop
        return [string]$t.State
    } catch { return 'not-installed' }
}

function Set-TgAutostart {
    <#
      Одна задача при входе в систему: поднимает и обход, и Telegram-прокси.
      Так у пользователя один автозапуск, а не два разных.
    #>
    param([switch]$Remove)
    if ($Remove) {
        try { Unregister-ScheduledTask -TaskName $script:TgTaskName -Confirm:$false -ErrorAction Stop; Write-Ok 'Автозапуск при входе удалён' }
        catch { Write-Warn 'Автозапуск не был установлен' }
        return
    }
    $ps = (Get-Process -Id $PID).Path
    if (-not $ps) { $ps = 'powershell.exe' }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script:MainScript + '" startup'
    $action = New-ScheduledTaskAction -Execute $ps -Argument $argLine
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $script:TgTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    Write-Ok 'Автозапуск при входе включён (обход + Telegram одной задачей)'
}

function Test-TelegramDirect {
    $r = Invoke-TlsProbe -Key 'tg' -Title 'api.telegram.org' -HostName 'api.telegram.org' -Path '/' -ExpectStatus 0 -Weight 1 -TimeoutMs 4000
    return $r
}

function Show-TgStatus {
    Write-Banner 'TELEGRAM / tg-ws-proxy'
    $info = Get-TgProxyInfo
    if ($info.Running) {
        Write-Ok "Прокси работает (PID $($info.Pid))"
        if ($info.Path) { Write-Info "Файл: $($info.Path)" }
        if ($info.Port -gt 0) {
            if ($info.Healthy) { Write-Ok "Слушает 127.0.0.1:$($info.Port) - в Telegram должно быть MTProto 127.0.0.1:$($info.Port)" }
            else { Write-Warn "Порт $($info.Port) открыт, но соединение не проходит" }
        } else {
            Write-Warn 'Порт не слушается - открой окно tg-ws-proxy'
        }
        if ($info.Relays -gt 0) { Write-Ok "Соединений с релеями: $($info.Relays) - канал до Telegram живой" }
        else { Write-Warn 'Нет соединений с релеями Telegram' }
    } else {
        Write-Warn 'Telegram-прокси не запущен'
        if ($info.Path) { Write-Info "Файл: $($info.Path)" } else { Write-Info 'Файл TgWsProxy_windows.exe не найден' }
    }

    $d = Test-TelegramDirect
    if ($d.Ok) { Write-Ok "api.telegram.org отвечает напрямую ($($d.Ms) мс)" }
    elseif ($d.Stage -eq 'tcp') { Write-Warn 'api.telegram.org: TCP-таймаут - провайдер блокирует Telegram по IP' }
    else { Write-Warn "api.telegram.org: $($d.Stage) $($d.Error)" }

    if ($info.Running -and $info.Relays -eq 0 -and (Test-TgRelayProblem)) {
        Write-Host ''
        Write-Warn 'Релеи Cloudflare недоступны: список доменов в tg-ws-proxy устарел.'
        Write-Info 'Telegram пойдёт только через VPN или через свой Cloudflare Worker.'
    }
    $auto = Get-TgAutostart
    if ($auto -eq 'not-installed') { Write-Info 'Автозапуск: выключен' } else { Write-Info "Автозапуск: $auto" }
}
