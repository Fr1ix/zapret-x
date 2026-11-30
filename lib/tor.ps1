# =====================================================================
#  Zapret X - Tor со Snowflake: маршрут для того, что обход DPI не лечит
#  (блокировка по IP: видео YouTube с отдельных узлов).
#  Мосты работают поверх WebRTC, аккаунт не нужен.
# =====================================================================

$script:TorDir    = Join-Path $script:Root 'tools\tor'
$script:TorExe    = Join-Path $script:TorDir 'tor\tor.exe'
$script:TorConf   = '..\torrc-snowflake.txt'
$script:TorPac    = Join-Path $script:ConfDir 'proxy-tor.pac'
$script:TorPort   = 9050

function Get-TorInfo {
    $proc = Get-Process tor -ErrorAction SilentlyContinue
    $listen = Get-NetTCPConnection -State Listen -LocalPort $script:TorPort -ErrorAction SilentlyContinue
    $boot = $null
    $log = Join-Path $script:TorDir 'notice.log'
    if (Test-Path -LiteralPath $log) {
        $m = Select-String -LiteralPath $log -Pattern 'Bootstrapped (\d+)%' | Select-Object -Last 1
        if ($m) { $boot = [int]$m.Matches[0].Groups[1].Value }
    }
    return [pscustomobject]@{
        Installed = (Test-Path -LiteralPath $script:TorExe)
        Running   = [bool]$proc
        Port      = [bool]$listen
        Bootstrap = $boot
        Pac       = (Test-Path -LiteralPath $script:TorPac)
    }
}

function New-TorPac {
    <# PAC: через Tor идёт только YouTube/Discord, остальное напрямую. #>
    $pac = @'
function FindProxyForURL(url, host) {
    var tor = "SOCKS5 127.0.0.1:9050; SOCKS 127.0.0.1:9050; DIRECT";
    var viaTor = [
        "youtube.com", "googlevideo.com", "ytimg.com", "ggpht.com",
        "youtu.be", "yt.be", "youtube-nocookie.com", "youtubekids.com",
        "discord.com", "discord.gg", "discordapp.com", "discordapp.net",
        "discord.media", "discordcdn.com"
    ];
    for (var i = 0; i < viaTor.length; i++) {
        var d = viaTor[i];
        if (host === d || dnsDomainIs(host, "." + d)) { return tor; }
    }
    return "DIRECT";
}
'@
    $dir = Split-Path -Parent $script:TorPac
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($script:TorPac, $pac, (New-Object Text.UTF8Encoding($false)))
    Write-Ok ('PAC создан: ' + $script:TorPac)
    $pacUrl = 'file:///' + ($script:TorPac -replace '\\', '/')
    Write-Info ('В браузере: Настройки -> Сеть -> Автоматическая настройка прокси -> ' + $pacUrl)
}

function Start-TorBackground {
    <# Запускает Tor, не дожидаясь bootstrap (нужен как запасной путь для YouTube). #>
    $i = Get-TorInfo
    if (-not $i.Installed) { return $false }
    if ($i.Running) { return $true }
    Start-Process -FilePath $script:TorExe -ArgumentList '-f', $script:TorConf `
        -WorkingDirectory (Join-Path $script:TorDir 'tor') -WindowStyle Hidden | Out-Null
    return $true
}

function Start-Tor {
    param([int]$WaitSeconds = 90)
    $i = Get-TorInfo
    if (-not $i.Installed) {
        Write-Err ('Нет Tor в ' + $script:TorDir)
        Write-Info 'Скачать: https://github.com/Chara-Freedom/Tor-Portable/releases -> AntiTor_win8+_current.zip'
        return $false
    }
    if ($i.Port -and $i.Bootstrap -eq 100) { Write-Ok 'Tor уже подключён'; return $true }
    if ($i.Running) { Stop-Process -Name tor -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 800 }

    Write-Step 'Запускаю Tor со Snowflake…'
    Start-Process -FilePath $script:TorExe -ArgumentList '-f', $script:TorConf `
        -WorkingDirectory (Join-Path $script:TorDir 'tor') -WindowStyle Hidden | Out-Null

    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    $announced = $false
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 3
        $now = Get-TorInfo
        if ($now.Bootstrap -eq 100 -and $now.Port) {
            Write-Ok ('Tor подключён, SOCKS5 127.0.0.1:' + $script:TorPort)
            if (-not $now.Pac) { New-TorPac }
            return $true
        }
        if (-not $announced -and $now.Bootstrap -ge 50) { Write-Step ('мосты найдены, загрузка ' + $now.Bootstrap + '%'); $announced = $true }
    }
    Write-Warn ('Tor не успел подключиться за ' + $WaitSeconds + ' с (мосты бывают заняты). Попробуй ещё раз.')
    return $false
}

function Stop-Tor {
    Get-Process tor -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Milliseconds 700
    Write-Ok 'Tor остановлен'
}

function Show-TorStatus {
    $i = Get-TorInfo
    Write-Banner 'TOR (Snowflake)'
    if (-not $i.Installed) { Write-Warn ('Нет Tor в ' + $script:TorDir); return }
    Write-Info ('Процесс: ' + $(if ($i.Running) { 'запущен' } else { 'нет' }))
    Write-Info ('Загрузка: ' + $(if ($null -ne $i.Bootstrap) { $i.Bootstrap.ToString() + '%' } else { 'нет данных' }))
    if ($i.Bootstrap -eq 100 -and $i.Port) { Write-Ok ('SOCKS5 127.0.0.1:' + $script:TorPort + ' работает') }
    elseif ($i.Running) { Write-Warn 'Мосты ищут выход, подожди' }
    else { Write-Info 'Запустить: zapret.cmd tor start' }
    if ($i.Pac) { Write-Info ('PAC: ' + $script:TorPac) } else { Write-Info 'PAC не создан: zapret.cmd tor pac' }
}
