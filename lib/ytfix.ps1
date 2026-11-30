# =====================================================================
#  Zapret X - YouTube: маршрут видео через кэш-узел провайдера
#
#  Зачем. Плеер YouTube получает видео с узлов 74.125.x / 173.194.x,
#  к которым провайдер режет TCP/443. Кэш-узел Google в сети провайдера
#  (109.195.169.x) отдаёт то же видео на полной скорости, но отвечает
#  только на "своё" имя вида rr1---sn-xguxaxjvh-g1oe.googlevideo.com.
#
#  Как чиним. YtFix - локальный прокси, который:
#    1) принимает TLS от браузера на *.googlevideo.com (свой локальный CA,
#       он прописывается в браузер - подмены чужих сертификатов нет);
#    2) переписывает HTTP-заголовок Host на имя кэш-узла и шлёт запрос
#       на сам кэш-узел по TLS (SNI = имя кэш-узла);
#    3) если плеер упёрся в чужой узел, который кэш не обслуживает,
#       такой запрос уходит через Tor - медленнее, но работает,
#       вместо вечной ошибки воспроизведения.
#
#    браузер -> PAC (только googlevideo) -> YtFix 127.0.0.1:8843
#             -> кэш-узел (быстро) или Tor (если кэш не умеет)
# =====================================================================

$script:YtFixDir  = Join-Path $script:Root 'tools\ytfix'
$script:YtFixExe  = Join-Path $script:YtFixDir 'YtFix.exe'
$script:YtFixConf = Join-Path $script:YtFixDir 'ytfix.conf'
$script:YtFixLog  = Join-Path $script:YtFixDir 'ytfix.log'
$script:YtFixPac  = Join-Path $script:ConfDir 'proxy.pac'
$script:YtFixCaFile = Join-Path $script:YtFixDir 'ca.cer'
$script:YtFixLeaf   = Join-Path $script:YtFixDir 'leaf.pfx'

function Get-YtFixConfig {
    $conf = [pscustomobject]@{
        Port = 8843
        Cache = @()
        Seed = @()
        CacheHost = 'rr1---sn-xguxaxjvh-g1oe.googlevideo.com'
        TorProxy = '127.0.0.1:9050'
        Pfx = 'leaf.pfx'
        PfxPass = 'ytfix'
    }
    if (-not (Test-Path -LiteralPath $script:YtFixConf)) { return $conf }
    foreach ($line in (Get-Content -LiteralPath $script:YtFixConf -Encoding UTF8)) {
        $t = $line.Trim()
        if ($t.Length -eq 0 -or $t.StartsWith('#')) { continue }
        $eq = $t.IndexOf('=')
        if ($eq -lt 0) { continue }
        $k = $t.Substring(0, $eq).Trim().ToLower()
        $v = $t.Substring($eq + 1).Trim()
        switch ($k) {
            'port'      { $n = 0; if ([int]::TryParse($v, [ref]$n) -and $n -gt 0) { $conf.Port = $n } }
            'cache'     { $conf.Cache = @($v.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
            'seed'      { $conf.Seed = @($v.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
            'cachehost' { $conf.CacheHost = $v }
            'tor'       { $conf.TorProxy = $v }
            'pfx'       { $conf.Pfx = $v }
            'pfxpass'   { $conf.PfxPass = $v }
        }
    }
    return $conf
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
    <# Профили браузеров на движке Firefox (Zen и Firefox). #>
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

function Get-YtFixBrowsers {
    <# Пути к exe браузеров на движке Firefox: сначала запущенные, потом стандартные места. #>
    $exes = @()
    foreach ($p in (Get-Process -Name 'zen','firefox' -ErrorAction SilentlyContinue)) {
        try { if ($p.Path -and (Test-Path -LiteralPath $p.Path)) { $exes += $p.Path } } catch { }
    }
    if ($env:ProgramFiles) {
        $exes += (Join-Path $env:ProgramFiles 'Mozilla Firefox\firefox.exe')
    }
    if (${env:ProgramFiles(x86)}) {
        $exes += (Join-Path ${env:ProgramFiles(x86)} 'Mozilla Firefox\firefox.exe')
    }
    if (Test-Path -LiteralPath 'F:\zen\zen.exe') { $exes += 'F:\zen\zen.exe' }
    return @($exes | Select-Object -Unique | Where-Object { Test-Path -LiteralPath $_ })
}

function Write-YtFixPolicy {
    <# Дописывает CA в distribution\policies.json браузера (Firefox читает при старте). #>
    param([string]$ExePath, [string]$CaPath)
    try {
        $installDir = Split-Path -Parent $ExePath
        $dist = Join-Path $installDir 'distribution'
        if (-not (Test-Path -LiteralPath $dist)) { New-Item -ItemType Directory -Force -Path $dist | Out-Null }
        $file = Join-Path $dist 'policies.json'
        $obj = $null
        if (Test-Path -LiteralPath $file) {
            try { $obj = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $obj = $null }
        }
        if (-not $obj) { $obj = [pscustomobject]@{} }
        if (-not $obj.policies) { $obj | Add-Member -NotePropertyName policies -NotePropertyValue ([pscustomobject]@{}) -Force }
        $cert = $obj.policies.Certificates
        if (-not $cert) {
            $cert = [pscustomobject]@{ Install = @(); ImportEnterpriseRoots = $true }
            $obj.policies | Add-Member -NotePropertyName Certificates -NotePropertyValue $cert -Force
        }
        $list = @()
        if ($cert.Install) { $list = @($cert.Install) }
        if (-not ($list | Where-Object { $_ -eq $CaPath })) { $list += $CaPath }
        $cert | Add-Member -NotePropertyName Install -NotePropertyValue $list -Force
        if (-not ($cert.PSObject.Properties.Name -contains 'ImportEnterpriseRoots')) {
            $cert | Add-Member -NotePropertyName ImportEnterpriseRoots -NotePropertyValue $true -Force
        }
        $json = $obj | ConvertTo-Json -Depth 8
        [IO.File]::WriteAllText($file, $json, (New-Object Text.UTF8Encoding($false)))
        return $true
    } catch { return $false }
}

function Install-YtFixCert {
    <# Создаёт локальный CA + сертификат на *.googlevideo.com и учит ему браузер. #>
    param([switch]$Quiet)
    if (-not (Get-Command New-SelfSignedCertificate -ErrorAction SilentlyContinue)) {
        if (-not $Quiet) { Write-Err 'Нет командлета New-SelfSignedCertificate' }
        return $false
    }
    $dir = $script:YtFixDir
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }

    $ca = Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq 'CN=ZAPRET X Local CA' } | Select-Object -First 1
    if (-not $ca) {
        $ca = New-SelfSignedCertificate -Subject 'CN=ZAPRET X Local CA' -KeyUsage CertSign,CRLSign `
            -KeyExportPolicy Exportable -KeyLength 2048 -NotAfter (Get-Date).AddYears(5) `
            -TextExtension @('2.5.29.19={critical}{text}ca=1') -CertStoreLocation Cert:\CurrentUser\My
        Write-Log 'YtFix: создан локальный CA'
    }
    if (-not (Test-Path -LiteralPath $script:YtFixCaFile)) {
        Export-Certificate -Cert $ca -FilePath $script:YtFixCaFile -Type CERT | Out-Null
    }

    $leaf = Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq 'CN=*.googlevideo.com' } | Select-Object -First 1
    if (-not $leaf) {
        $leaf = New-SelfSignedCertificate -Subject 'CN=*.googlevideo.com' -DnsName '*.googlevideo.com','googlevideo.com' `
            -Signer $ca -KeyExportPolicy Exportable -KeyLength 2048 -NotAfter (Get-Date).AddYears(3) `
            -TextExtension @('2.5.29.19={text}ca=0') -CertStoreLocation Cert:\CurrentUser\My
        Write-Log 'YtFix: создан сертификат *.googlevideo.com'
    }
    $conf = Get-YtFixConfig
    if (-not (Test-Path -LiteralPath $script:YtFixLeaf)) {
        $pwd = ConvertTo-SecureString -String $conf.PfxPass -AsPlainText -Force
        Export-PfxCertificate -Cert $leaf -FilePath $script:YtFixLeaf -Password $pwd | Out-Null
    }

    $trusted = Get-ChildItem Cert:\CurrentUser\Root -ErrorAction SilentlyContinue | Where-Object { $_.Thumbprint -eq $ca.Thumbprint }
    if (-not $trusted) {
        try {
            $store = New-Object System.Security.Cryptography.X509Certificates.X509Store('Root', 'CurrentUser')
            $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
            $store.Add($ca)
            $store.Close()
            Write-Log 'YtFix: CA добавлен в доверенные (CurrentUser)'
        } catch { Write-Log ('YtFix: не смог добавить CA: ' + $_.Exception.Message) 'WARN' }
    }
    $written = 0
    foreach ($exe in (Get-YtFixBrowsers)) {
        if (Write-YtFixPolicy -ExePath $exe -CaPath $script:YtFixCaFile) { $written++ }
    }
    if (-not $Quiet) {
        if ($written -gt 0) { Write-Info ('CA прописан в policies.json браузеров: ' + $written) }
        else { Write-Warn 'Браузер не найден - открой Zen один раз и повтори' }
    }
    return $true
}

function Remove-YtFixTrust {
    <# Убирает CA из доверенных и из policies.json браузеров. #>
    $ca = Get-ChildItem Cert:\CurrentUser\My -ErrorAction SilentlyContinue | Where-Object { $_.Subject -eq 'CN=ZAPRET X Local CA' } | Select-Object -First 1
    if ($ca) {
        try {
            $store = New-Object System.Security.Cryptography.X509Certificates.X509Store('Root', 'CurrentUser')
            $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
            $store.Remove($ca)
            $store.Close()
            Write-Ok 'CA убран из доверенных'
        } catch { Write-Warn 'Не смог убрать CA из доверенных' }
    }
    foreach ($exe in (Get-YtFixBrowsers)) {
        try {
            $file = Join-Path (Split-Path -Parent $exe) 'distribution\policies.json'
            if (-not (Test-Path -LiteralPath $file)) { continue }
            $obj = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($obj.policies -and $obj.policies.Certificates -and $obj.policies.Certificates.Install) {
                $obj.policies.Certificates.Install = @($obj.policies.Certificates.Install | Where-Object { $_ -ne $script:YtFixCaFile })
                [IO.File]::WriteAllText($file, ($obj | ConvertTo-Json -Depth 8), (New-Object Text.UTF8Encoding($false)))
            }
        } catch { }
    }
}

function New-YtFixPac {
    <# PAC: через локальный прокси идёт только видео (googlevideo), остальное напрямую. #>
    $conf = Get-YtFixConfig
    $pac = @'
// ZAPRET X: видео YouTube идёт через локальный прокси, который направляет
// соединения на рабочий кэш-узел провайдера (или через Tor, если кэш не умеет).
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
    <# Прописывает PAC и enterprise roots в профили Zen/Firefox. Возвращает число профилей. #>
    param([switch]$Quiet)
    $pacUrl = 'file:///' + ($script:YtFixPac -replace '\\', '/')
    $block = @(
        '// === ZAPRET X: видео YouTube через кэш-узел провайдера (не удалять) ==='
        'user_pref("network.proxy.type", 2);'
        ('user_pref("network.proxy.autoconfig_url", "' + $pacUrl + '");')
        'user_pref("network.http.http3.enable", false);'
        'user_pref("security.enterprise_roots.enabled", true);'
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
                ($_ -notmatch '^\s*user_pref\("security\.enterprise_roots\.enabled"') -and
                ($_ -notmatch 'ZAPRET X: видео YouTube')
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
        'user_pref("security.enterprise_roots.enabled", true);'
    ) -join "`r`n"
    $n = 0
    foreach ($dir in (Get-YtFixProfiles)) {
        $uj = Join-Path $dir 'user.js'
        if (-not (Test-Path -LiteralPath $uj)) { continue }
        $text = [IO.File]::ReadAllText($uj, [Text.Encoding]::UTF8)
        $kept = @($text -split "`r?`n" | Where-Object {
            ($_ -notmatch '^\s*user_pref\("network\.proxy\.') -and
            ($_ -notmatch '^\s*user_pref\("network\.http\.http3\.enable"') -and
            ($_ -notmatch '^\s*user_pref\("security\.enterprise_roots\.enabled"') -and
            ($_ -notmatch 'ZAPRET X: видео YouTube')
        })
        $body = ((($kept -join "`r`n").TrimEnd()) + "`r`n`r`n" + $block + "`r`n")
        [IO.File]::WriteAllText($uj, $body, (New-Object Text.UTF8Encoding($false)))
        $n++
    }
    Write-Ok ("Настройка браузера убрана (профилей: $n). Перезапусти браузер.")
}

function Get-YtFixInfo {
    $conf = Get-YtFixConfig
    $proc = @(Get-Process -Name 'YtFix' -ErrorAction SilentlyContinue)
    $listen = @(Get-NetTCPConnection -State Listen -LocalPort $conf.Port -ErrorAction SilentlyContinue)
    $alive = 0
    foreach ($ip in $conf.Cache) {
        if (Test-YtFixTcp $ip 443 1200) { $alive++ }
    }
    $torHost = '127.0.0.1'
    $torPort = 9050
    if ($conf.TorProxy -match '^(.+):(\d+)$') { $torHost = $Matches[1]; $torPort = [int]$Matches[2] }
    $ca = Get-ChildItem Cert:\CurrentUser\My -ErrorAction SilentlyContinue | Where-Object { $_.Subject -eq 'CN=ZAPRET X Local CA' } | Select-Object -First 1
    $trusted = $false
    if ($ca) {
        $trusted = [bool](Get-ChildItem Cert:\CurrentUser\Root -ErrorAction SilentlyContinue | Where-Object { $_.Thumbprint -eq $ca.Thumbprint })
    }
    return [pscustomobject]@{
        Installed  = (Test-Path -LiteralPath $script:YtFixExe)
        Running    = ($proc.Count -gt 0)
        Port       = ($listen.Count -gt 0)
        PortNumber = $conf.Port
        Cache      = $conf.Cache
        CacheAlive = $alive
        Pac        = (Test-Path -LiteralPath $script:YtFixPac)
        Profiles   = @(Get-YtFixProfiles).Count
        CertReady  = ((Test-Path -LiteralPath $script:YtFixLeaf) -and $trusted)
        TorUp      = (Test-YtFixTcp $torHost $torPort 800)
    }
}

function Start-YtFix {
    param([switch]$Quiet)
    if (-not (Test-Path -LiteralPath $script:YtFixExe)) {
        if (-not $Quiet) { Write-Err ('Нет файла ' + $script:YtFixExe) }
        return $false
    }
    $conf = Get-YtFixConfig
    if (-not (Test-Path -LiteralPath $script:YtFixLeaf)) { Install-YtFixCert -Quiet | Out-Null }

    # Tor нужен как запасной путь для тех видео, которые кэш не обслуживает
    if (Get-Command Start-TorBackground -ErrorAction SilentlyContinue) {
        Start-TorBackground | Out-Null
    }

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
    try {
        $c = New-Object Net.Sockets.TcpClient
        $ar = $c.BeginConnect('127.0.0.1', $conf.Port, $null, $null)
        if (-not $ar.AsyncWaitHandle.WaitOne(2000)) { $c.Close(); return $false }
        $c.EndConnect($ar)
        $s = $c.GetStream()
        $s.ReadTimeout = 5000
        $req = "CONNECT $($conf.CacheHost):443 HTTP/1.1`r`nHost: $($conf.CacheHost):443`r`n`r`n"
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
        $col = 'Red'
        if ($i.CacheAlive -eq $i.Cache.Count) { $col = 'Green' } elseif ($i.CacheAlive -gt 0) { $col = 'Yellow' }
        Write-Host ('      Кэш-узлы: ' + ($i.Cache -join ', ') + '  (доступно ' + $i.CacheAlive + ' из ' + $i.Cache.Count + ')') -ForegroundColor $col
    } else {
        Write-Warn 'В ytfix.conf не заданы адреса кэша (cache=...)'
    }
    Write-Info ('Локальный CA: ' + $(if ($i.CertReady) { 'создан и доверен' } else { 'не настроен (включи: ytfix start)' }))
    Write-Info ('Tor для запасного пути: ' + $(if ($i.TorUp) { 'работает' } else { 'не запущен (включи: zapret.cmd tor start)' }))
    if ($i.Pac) { Write-Info ('PAC: ' + $script:YtFixPac) } else { Write-Info 'PAC ещё не создан (создастся при включении)' }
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
