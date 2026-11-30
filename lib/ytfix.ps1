# =====================================================================
#  Zapret X - YouTube: маршрут видео через кэш-узел провайдера
#
#  Зачем. Обход DPI (winws2) лечит подмену TLS/SNI. Но у YouTube есть
#  вторая, отдельная проблема: браузер начинает сессию на кэш-узле
#  Google внутри сети провайдера, а по ходу сессии плеер уводится на
#  зарубежный узел (74.125.x, 173.194.x), и TCP/443 туда провайдер
#  режет полностью - любое TLS-соединение просто виснет.
#  Стратегии обхода тут не помогают: режется не TLS, а сам адрес.
#
#  Решение. Кэш-узел Google в сети провайдера (109.195.169.x) отдаёт
#  то же видео и не заблокирован. Локальный прокси принимает CONNECT
#  к *.googlevideo.com и открывает TCP не на зарубежный адрес, а на
#  кэш-узел. TLS при этом сквозной: браузер видит обычный сертификат
#  Google, SNI и Host не меняются.
#
#    браузер -> PAC (только googlevideo) -> YtFix 127.0.0.1:8843
#             -> IP кэша:443 -> видео на скорости кэша
# =====================================================================

$script:YtFixDir  = Join-Path $script:Root 'tools\ytfix'
$script:YtFixExe  = Join-Path $script:YtFixDir 'YtFix.exe'
$script:YtFixConf = Join-Path $script:YtFixDir 'ytfix.conf'
$script:YtFixLog  = Join-Path $script:YtFixDir 'ytfix.log'
$script:YtFixPac  = Join-Path $script:ConfDir 'proxy.pac'

function Get-YtFixConfig {
    $port = 8843
    $cache = @()
    $seed = @()
    if (Test-Path -LiteralPath $script:YtFixConf) {
        foreach ($line in (Get-Content -LiteralPath $script:YtFixConf -Encoding UTF8)) {
            $t = $line.Trim()
            if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }
            $eq = $t.IndexOf('=')
            if ($eq -lt 0) { continue }
            $k = $t.Substring(0, $eq).Trim().ToLower()
            $v = $t.Substring($eq + 1).Trim()
            if ($k -eq 'port') {
                $n = 0
                if ([int]::TryParse($v, [ref]$n) -and $n -gt 0) { $port = $n }
            } elseif ($k -eq 'cache') {
                $cache = @($v.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            } elseif ($k -eq 'seed') {
                $seed = @($v.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            }
        }
    }
    return [pscustomobject]@{ Port = $port; Cache = $cache; Seed = $seed }
}

function Test-YtFixTcp {
    param([string]$Name, [int]$Port, [int]$TimeoutMs = 1500)
    $c = New-Object Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Name, $Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $c.EndConnect($ar)
        return $true
    } catch {
        return $false
    } finally {
        try { $c.Close() } catch { }
    }
}

function Get-YtFixProfiles {
    <# Профили браузеров на движке Firefox (Zen и Firefox), где можно включить PAC. #>
    $roots = @(
        (Join-Path $env:APPDATA 'zen\Profiles'),
        (Join-Path $env:APPDATA 'Mozilla\Firefox\Profiles')
    )
    $list = @()
    foreach ($r in $roots) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        foreach ($d in (Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue)) {
            if (Test-Path -LiteralPath (Join-Path $d.FullName 'prefs.js')) { $list += $d.FullName }
        }
    }
    return $list
}

function Get-YtFixInfo {
    $conf = Get-YtFixConfig
    $proc = @(Get-Process -Name 'YtFix' -ErrorAction SilentlyContinue)
    $listen = @(Get-NetTCPConnection -State Listen -LocalPort $conf.Port -ErrorAction SilentlyContinue)
    $alive = 0
    foreach ($ip in $conf.Cache) {
        if (Test-YtFixTcp $ip 443 1200) { $alive++ }
    }
    return [pscustomobject]@{
        Installed   = (Test-Path -LiteralPath $script:YtFixExe)
        Running     = ($proc.Count -gt 0)
        Port        = ($listen.Count -gt 0)
        PortNumber  = $conf.Port
        Cache       = $conf.Cache
        CacheAlive  = $alive
        Pac         = (Test-Path -LiteralPath $script:YtFixPac)
        Profiles    = @(Get-YtFixProfiles).Count
    }
}

function New-YtFixPac {
    <# PAC: через локальный прокси идёт только видео (googlevideo), остальное напрямую. #>
    $conf = Get-YtFixConfig
    $pac = @'
// ZAPRET X: видео YouTube идёт через локальный прокси, который
// направляет соединения на рабочий кэш-узел провайдера.
// Остальной трафик - напрямую.
function FindProxyForURL(url, host) {
    if (host === "googlevideo.com" || shExpMatch(host, "*.googlevideo.com")) {
        return "PROXY 127.0.0.1:__PORT__; DIRECT";
    }
    return "DIRECT";
}
'@
    $pac = $pac.Replace('__PORT__', [string]$conf.Port)
    $dir = Split-Path -Parent $script:YtFixPac
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($script:YtFixPac, $pac, (New-Object Text.UTF8Encoding($false)))
}

function Set-YtFixZenProxy {
    <# Прописывает PAC в профили Zen/Firefox. Возвращает число профилей. #>
    param([switch]$Quiet)
    $pacUrl = 'file:///' + ($script:YtFixPac -replace '\\', '/')
    $block = @(
        '// === ZAPRET X: видео YouTube через кэш-узел провайдера (не удалять) ==='
        'user_pref("network.proxy.type", 2);'
        ('user_pref("network.proxy.autoconfig_url", "' + $pacUrl + '");')
        'user_pref("network.http.http3.enable", false);'
        '// === ZAPRET X: видео YouTube через кэш-узел провайдера end ==='
    ) -join "`r`n"
    $n = 0
    foreach ($dir in (Get-YtFixProfiles)) {
        $uj = Join-Path $dir 'user.js'
        $text = ''
        if (Test-Path -LiteralPath $uj) { $text = [IO.File]::ReadAllText($uj, [Text.Encoding]::UTF8) }
        $kept = @()
        if ($text.Length -gt 0) {
            $kept = @($text -split "`r?`n" | Where-Object {
                ($_ -notmatch '^\s*user_pref\("network\.proxy\.') -and
                ($_ -notmatch '^\s*user_pref\("network\.http\.http3\.enable"') -and
                ($_ -notmatch 'ZAPRET X: видео YouTube') -and
                ($_ -notmatch 'ZAPRET X: YouTube video nodes') -and
                ($_ -notmatch 'youtube cache begin')
            })
        }
        $body = ((($kept -join "`r`n").TrimEnd()) + "`r`n`r`n" + $block + "`r`n")
        [IO.File]::WriteAllText($uj, $body, (New-Object Text.UTF8Encoding($false)))
        $n++
    }
    if (-not $Quiet) {
        if ($n -gt 0) { Write-Ok ("Браузер настроен: профилей $n") }
        else { Write-Warn 'Профили Zen/Firefox не найдены - настрой PAC в браузере вручную' }
    }
    return $n
}

function Remove-YtFixZenProxy {
    <# Возвращает браузер на системные настройки прокси. #>
    $block = @(
        'user_pref("network.proxy.type", 5);'
        'user_pref("network.proxy.autoconfig_url", "");'
        'user_pref("network.http.http3.enable", true);'
    ) -join "`r`n"
    $n = 0
    foreach ($dir in (Get-YtFixProfiles)) {
        $uj = Join-Path $dir 'user.js'
        if (-not (Test-Path -LiteralPath $uj)) { continue }
        $text = [IO.File]::ReadAllText($uj, [Text.Encoding]::UTF8)
        $kept = @($text -split "`r?`n" | Where-Object {
            ($_ -notmatch '^\s*user_pref\("network\.proxy\.') -and
            ($_ -notmatch '^\s*user_pref\("network\.http\.http3\.enable"') -and
            ($_ -notmatch 'ZAPRET X: видео YouTube') -and
            ($_ -notmatch 'ZAPRET X: YouTube video nodes')
        })
        $body = ((($kept -join "`r`n").TrimEnd()) + "`r`n`r`n" + $block + "`r`n")
        [IO.File]::WriteAllText($uj, $body, (New-Object Text.UTF8Encoding($false)))
        $n++
    }
    Write-Ok ("Настройка браузера убрана (профилей: $n). Перезапусти браузер.")
}

function Start-YtFix {
    param([switch]$Quiet)
    if (-not (Test-Path -LiteralPath $script:YtFixExe)) {
        if (-not $Quiet) { Write-Err ('Нет файла ' + $script:YtFixExe) }
        return $false
    }
    $conf = Get-YtFixConfig
    $alive = (Test-YtFixTcp '127.0.0.1' $conf.Port 800)
    if (-not $alive) {
        $old = @(Get-Process -Name 'YtFix' -ErrorAction SilentlyContinue)
        if ($old.Count -gt 0) {
            $old | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 400
        }
        if (-not $Quiet) { Write-Step 'Запускаю локальный маршрут для видео YouTube…' }
        Start-Process -FilePath $script:YtFixExe -WorkingDirectory $script:YtFixDir -WindowStyle Hidden | Out-Null
        $deadline = (Get-Date).AddSeconds(10)
        while ((Get-Date) -lt $deadline) {
            Start-Sleep -Milliseconds 250
            if (Test-YtFixTcp '127.0.0.1' $conf.Port 800) { $alive = $true; break }
        }
    }
    New-YtFixPac
    $profiles = Set-YtFixZenProxy -Quiet:$Quiet
    if (-not $alive) {
        if (-not $Quiet) {
            Write-Err 'YtFix не поднялся'
            Write-Info ('Лог: ' + $script:YtFixLog)
        }
        return $false
    }
    if (-not $Quiet) {
        Write-Ok ('YouTube-маршрут работает: 127.0.0.1:' + $conf.Port)
        Write-Info ('PAC: ' + $script:YtFixPac)
        if ($profiles -gt 0) {
            Write-Warn 'Если браузер уже открыт - перезапусти его, чтобы он взял новые настройки прокси'
        }
    }
    return $true
}

function Stop-YtFix {
    $procs = @(Get-Process -Name 'YtFix' -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { Write-Info 'YouTube-маршрут уже выключен'; return }
    $procs | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 400
    Write-Ok 'YouTube-маршрут остановлен (видео YouTube снова пойдёт напрямую)'
}

function Test-YtFixEndpoint {
    <# Проверяет прокси по-настоящему: CONNECT к видео-хосту. #>
    $conf = Get-YtFixConfig
    $probeHost = 'rr1---sn-xguxaxjvh-g1oe.googlevideo.com'
    if ($conf.Seed.Count -gt 0) { $probeHost = $conf.Seed[0] }
    try {
        $c = New-Object Net.Sockets.TcpClient
        $ar = $c.BeginConnect('127.0.0.1', $conf.Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(2000)) { $c.Close(); return $false }
        $c.EndConnect($ar)
        $s = $c.GetStream()
        $s.ReadTimeout = 5000
        $req = "CONNECT $probeHost`:443 HTTP/1.1`r`nHost: $probeHost`:443`r`n`r`n"
        $b = [Text.Encoding]::ASCII.GetBytes($req)
        $s.Write($b, 0, $b.Length)
        $s.Flush()
        $buf = New-Object byte[] 128
        $n = $s.Read($buf, 0, $buf.Length)
        try { $c.Close() } catch { }
        if ($n -le 0) { return $false }
        $resp = [Text.Encoding]::ASCII.GetString($buf, 0, $n)
        return ($resp -match '^HTTP/1\.[01] 200')
    } catch {
        return $false
    }
}

function Show-YtFixStatus {
    Write-Banner 'YOUTUBE: МАРШРУТ ЧЕРЕЗ КЭШ ПРОВАЙДЕРА'
    $i = Get-YtFixInfo
    if (-not $i.Installed) {
        Write-Warn ('Нет файла ' + $script:YtFixExe)
        return
    }
    Write-Info ('Процесс: ' + $(if ($i.Running) { 'запущен' } else { 'нет' }))
    Write-Info ('Порт 127.0.0.1:' + $i.PortNumber + ': ' + $(if ($i.Port) { 'слушает' } else { 'закрыт' }))
    if ($i.Cache.Count -gt 0) {
        $col = 'Yellow'
        if ($i.CacheAlive -eq $i.Cache.Count) { $col = 'Green' } elseif ($i.CacheAlive -gt 0) { $col = 'Yellow' } else { $col = 'Red' }
        Write-Host ('      Кэш-узлы: ' + ($i.Cache -join ', ') + '  (доступно ' + $i.CacheAlive + ' из ' + $i.Cache.Count + ')') -ForegroundColor $col
    } else {
        Write-Warn 'В ytfix.conf не заданы адреса кэша (cache=...)'
    }
    if ($i.Pac) { Write-Info ('PAC: ' + $script:YtFixPac) }
    else { Write-Info 'PAC ещё не создан (создастся при включении)' }
    Write-Info ('Профилей браузера найдено: ' + $i.Profiles)
    if ($i.Port) {
        if (Test-YtFixEndpoint) { Write-Ok 'Маршрут отвечает: видео пойдёт через кэш' }
        else { Write-Warn 'Порт открыт, но проверочный запрос не прошёл - смотри лог' }
    } else {
        Write-Info 'Включить: zapret.cmd ytfix start  (или меню 14 -> 1)'
    }
    if (Test-Path -LiteralPath $script:YtFixLog) {
        $tail = @(Get-Content -LiteralPath $script:YtFixLog -Tail 3 -ErrorAction SilentlyContinue)
        if ($tail.Count -gt 0) {
            Write-Host ''
            Write-Host '  Последние записи лога:' -ForegroundColor White
            foreach ($l in $tail) { Write-Host ('   ' + $l) -ForegroundColor DarkGray }
        }
    }
}
