# =====================================================================
#  Zapret X - проверки доступности (TLS / HTTP / STUN / QUIC)
#  Проверки идут "сырым" TLS через сокет, чтобы DPI реагировал так же,
#  как на браузер, но без кэшей, прокси и Service Worker.
# =====================================================================

function New-ProbeResult {
    param([string]$Key, [string]$Title, [int]$Weight)
    return [pscustomobject]@{
        Key     = $Key
        Title   = $Title
        Weight  = $Weight
        Ok      = $false
        Stage   = 'none'     # dns | tcp | tls | http | udp | ok
        Status  = 0
        Bytes   = 0
        Ms      = 0
        Error   = ''
    }
}

function Resolve-ProbeHost {
    param([string]$HostName, [int]$TimeoutMs = 2500)
    try {
        $task = [System.Net.Dns]::GetHostAddressesAsync($HostName)
        if (-not $task.Wait($TimeoutMs)) { return $null }
        $addrs = @($task.Result)
        if ($addrs.Count -eq 0) { return $null }
        $v4 = @($addrs | Where-Object { $_.AddressFamily -eq 'InterNetwork' })
        if ($v4.Count -gt 0) { return [string]$v4[0].IPAddressToString }
        return [string]$addrs[0].IPAddressToString
    } catch { return $null }
}

function Test-DnsBlockedHosts {
    param([string[]]$Names = @('www.youtube.com','youtube.com','discord.com','api.telegram.org'))
    $bad = @()
    foreach ($n in $Names) { if (-not (Resolve-ProbeHost $n -TimeoutMs 2500)) { $bad += $n } }
    return $bad
}

function Invoke-TlsProbe {
    param(
        [string]$Key,
        [string]$Title,
        [string]$HostName,
        [int]$Port = 443,
        [string]$Path = '/',
        [int]$ExpectStatus = 0,
        [int]$Weight = 1,
        [int]$TimeoutMs = 4000
    )
    $r = New-ProbeResult -Key $Key -Title $Title -Weight $Weight
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $tcp = $null; $ssl = $null

    $ip = Resolve-ProbeHost $HostName
    if (-not $ip) {
        $r.Stage = 'dns'; $r.Error = 'DNS'; $sw.Stop(); $r.Ms = [int]$sw.ElapsedMilliseconds
        return $r
    }

    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $tcp.NoDelay = $true
        $iar = $tcp.BeginConnect($ip, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) {
            $r.Stage = 'tcp'; $r.Error = 'таймаут TCP'; $sw.Stop(); $r.Ms = [int]$sw.ElapsedMilliseconds
            return $r
        }
        try { $tcp.EndConnect($iar) } catch {
            $r.Stage = 'tcp'; $r.Error = 'TCP отклонён'; $sw.Stop(); $r.Ms = [int]$sw.ElapsedMilliseconds
            return $r
        }
        if (-not $tcp.Connected) {
            $r.Stage = 'tcp'; $r.Error = 'нет соединения'; $sw.Stop(); $r.Ms = [int]$sw.ElapsedMilliseconds
            return $r
        }
        $tcp.ReceiveTimeout = $TimeoutMs
        $tcp.SendTimeout = $TimeoutMs

        $cb = [System.Net.Security.RemoteCertificateValidationCallback] { param($snd, $cert, $chain, $errs) return $true }
        $ssl = New-Object System.Net.Security.SslStream($tcp.GetStream(), $false, $cb)
        $ssl.ReadTimeout = $TimeoutMs
        $ssl.WriteTimeout = $TimeoutMs
        try {
            $ssl.AuthenticateAsClient($HostName)
        } catch {
            $r.Stage = 'tls'; $r.Error = 'обрыв на TLS (DPI)'; $sw.Stop(); $r.Ms = [int]$sw.ElapsedMilliseconds
            return $r
        }

        $req = "GET $Path HTTP/1.1`r`nHost: $HostName`r`nUser-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64) ZapretX/1.0`r`nAccept: */*`r`nConnection: close`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($req)
        try {
            $ssl.Write($bytes, 0, $bytes.Length)
            $ssl.Flush()
        } catch {
            $r.Stage = 'tls'; $r.Error = 'обрыв при отправке'; $sw.Stop(); $r.Ms = [int]$sw.ElapsedMilliseconds
            return $r
        }

        $buf = New-Object byte[] 4096
        $total = 0
        $head = New-Object System.Text.StringBuilder
        $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
        while ([DateTime]::UtcNow -lt $deadline) {
            $n = 0
            try { $n = $ssl.Read($buf, 0, $buf.Length) } catch { break }
            if ($n -le 0) { break }
            $total += $n
            [void]$head.Append([Text.Encoding]::ASCII.GetString($buf, 0, [Math]::Min($n, 400)))
            if ($total -ge 256) { break }
        }
        $sw.Stop()
        $r.Bytes = $total
        $r.Ms = [int]$sw.ElapsedMilliseconds

        $text = $head.ToString()
        if ($text -match '^HTTP/\d\.\d\s+(\d{3})') {
            $r.Status = [int]$Matches[1]
            if ($ExpectStatus -le 0 -or $r.Status -eq $ExpectStatus) {
                $r.Ok = $true; $r.Stage = 'ok'
            } else {
                $r.Stage = 'http'; $r.Error = "код $($r.Status)"
            }
        } else {
            $r.Stage = 'http'; $r.Error = 'нет ответа HTTP'
        }
        return $r
    } catch {
        $r.Stage = 'tcp'; $r.Error = $_.Exception.Message
        $sw.Stop(); $r.Ms = [int]$sw.ElapsedMilliseconds
        return $r
    } finally {
        if ($ssl) { try { $ssl.Dispose() } catch { } }
        if ($tcp) { try { $tcp.Close() } catch { } }
    }
}

function Invoke-StunProbe {
    param(
        [string]$Key = 'stun',
        [string]$Title = 'Discord voice / STUN',
        [string]$HostName = 'stun.l.google.com',
        [int]$Port = 19302,
        [int]$Weight = 4,
        [int]$TimeoutMs = 3500
    )
    $r = New-ProbeResult -Key $Key -Title $Title -Weight $Weight
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $udp = $null
    try {
        $ip = Resolve-ProbeHost $HostName
        if (-not $ip) { $r.Stage = 'dns'; $r.Error = 'DNS'; $sw.Stop(); $r.Ms = [int]$sw.ElapsedMilliseconds; return $r }
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.ReceiveTimeout = $TimeoutMs
        $udp.Connect($ip, $Port)
        $msg = New-Object byte[] 20
        $msg[0] = 0x00; $msg[1] = 0x01          # binding request
        $msg[2] = 0x00; $msg[3] = 0x00          # length
        $msg[4] = 0x21; $msg[5] = 0x12; $msg[6] = 0xA4; $msg[7] = 0x42   # magic cookie
        $rnd = New-Object byte[] 12
        (New-Object Random).NextBytes($rnd)
        [Array]::Copy($rnd, 0, $msg, 8, 12)
        [void]$udp.Send($msg, $msg.Length)
        $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        try {
            $resp = $udp.Receive([ref]$ep)
            $sw.Stop()
            $r.Bytes = $resp.Length
            $r.Ms = [int]$sw.ElapsedMilliseconds
            if ($resp.Length -ge 20 -and $resp[0] -eq 0x01 -and $resp[1] -eq 0x01) {
                $r.Ok = $true; $r.Stage = 'ok'; $r.Status = 200
            } else {
                $r.Stage = 'udp'; $r.Error = 'не STUN-ответ'
            }
        } catch {
            $sw.Stop(); $r.Stage = 'udp'; $r.Error = 'нет UDP-ответа'; $r.Ms = [int]$sw.ElapsedMilliseconds
        }
        return $r
    } catch {
        $sw.Stop(); $r.Stage = 'udp'; $r.Error = $_.Exception.Message; $r.Ms = [int]$sw.ElapsedMilliseconds
        return $r
    } finally {
        if ($udp) { try { $udp.Close() } catch { } }
    }
}

function Invoke-QuicProbe {
    <#
      Отправляем QUIC-пакет с несуществующей версией.
      Живой QUIC-сервер обязан ответить Version Negotiation (>=5 байт).
      Не ответил - значит UDP 443 режут или QUIC молчит.
    #>
    param(
        [string]$Key = 'quic',
        [string]$Title = 'YouTube QUIC (UDP 443)',
        [string]$HostName = 'www.google.com',
        [int]$Port = 443,
        [int]$Weight = 2,
        [int]$TimeoutMs = 3000
    )
    $r = New-ProbeResult -Key $Key -Title $Title -Weight $Weight
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $udp = $null
    try {
        $ip = Resolve-ProbeHost $HostName
        if (-not $ip) { $r.Stage = 'dns'; $r.Error = 'DNS'; $sw.Stop(); return $r }

        $pkt = New-Object byte[] 1200
        $pkt[0] = 0xC0                              # long header, fixed bit
        $pkt[1] = 0x0A; $pkt[2] = 0x0A; $pkt[3] = 0x0A; $pkt[4] = 0x0A   # заведомо неизвестная версия
        $pkt[5] = 8                                  # dcid len
        $rnd = New-Object byte[] 8
        (New-Object Random).NextBytes($rnd)
        [Array]::Copy($rnd, 0, $pkt, 6, 8)
        $pkt[14] = 8                                 # scid len
        $rnd2 = New-Object byte[] 8
        (New-Object Random).NextBytes($rnd2)
        [Array]::Copy($rnd2, 0, $pkt, 15, 8)
        $pkt[23] = 0                                 # token len
        $payloadLen = 1200 - 26                      # заголовок 26 байт, дальше полезная нагрузка
        $pkt[24] = [byte](0x40 -bor ($payloadLen -shr 8))
        $pkt[25] = [byte]($payloadLen -band 0xFF)

        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.ReceiveTimeout = $TimeoutMs
        $udp.Connect($ip, $Port)
        [void]$udp.Send($pkt, $pkt.Length)
        $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        try {
            $resp = $udp.Receive([ref]$ep)
            $sw.Stop()
            $r.Bytes = $resp.Length
            $r.Ms = [int]$sw.ElapsedMilliseconds
            if ($resp.Length -ge 5) { $r.Ok = $true; $r.Stage = 'ok'; $r.Status = 200 }
            else { $r.Stage = 'udp'; $r.Error = 'короткий ответ' }
        } catch {
            $sw.Stop(); $r.Stage = 'udp'; $r.Error = 'QUIC не отвечает'; $r.Ms = [int]$sw.ElapsedMilliseconds
        }
        return $r
    } catch {
        $sw.Stop(); $r.Stage = 'udp'; $r.Error = $_.Exception.Message; $r.Ms = [int]$sw.ElapsedMilliseconds
        return $r
    } finally {
        if ($udp) { try { $udp.Close() } catch { } }
    }
}

function Get-ProbeTargets {
    return @(
        [pscustomobject]@{ Kind='tls'; Key='sanity';  Title='Интернет (Google 204)';     Host='connectivitycheck.gstatic.com'; Path='/generate_204'; Expect=204; Weight=2 }
        [pscustomobject]@{ Kind='tls'; Key='sanityru';Title='Яндекс (не должно ломать)'; Host='ya.ru';     Path='/';        Expect=0; Weight=1 }
        [pscustomobject]@{ Kind='tls'; Key='ytweb';   Title='YouTube сайт';                Host='www.youtube.com'; Path='/robots.txt'; Expect=200; Weight=3 }
        [pscustomobject]@{ Kind='tls'; Key='ytcdn';   Title='YouTube превью (ytimg)';      Host='i.ytimg.com'; Path='/vi/dQw4w9WgXcQ/hqdefault.jpg'; Expect=200; Weight=3 }
        [pscustomobject]@{ Kind='tls'; Key='ytvid';   Title='YouTube видео (googlevideo)'; Host='redirector.googlevideo.com'; Path='/'; Expect=0; Weight=3 }
        [pscustomobject]@{ Kind='tls'; Key='dcapi';   Title='Discord API';                 Host='discord.com'; Path='/api/v9/gateway'; Expect=200; Weight=4 }
        [pscustomobject]@{ Kind='tls'; Key='dccdn';   Title='Discord CDN';                 Host='cdn.discordapp.com'; Path='/'; Expect=0; Weight=1 }
        [pscustomobject]@{ Kind='tls'; Key='dcgw';    Title='Discord Gateway (WS)';        Host='gateway.discord.gg'; Path='/?v=10&encoding=json'; Expect=0; Weight=2 }
        [pscustomobject]@{ Kind='tls'; Key='tgapi';   Title='Telegram API';                Host='api.telegram.org'; Path='/'; Expect=0; Weight=2 }
        [pscustomobject]@{ Kind='tls'; Key='tgweb';   Title='Telegram Web';                Host='web.telegram.org'; Path='/'; Expect=200; Weight=2 }
        [pscustomobject]@{ Kind='stun';Key='stun';    Title='Discord голос (STUN/UDP)';    Host='stun.cloudflare.com'; Port=3478; Weight=4 }
        [pscustomobject]@{ Kind='quic';Key='quic';    Title='QUIC / UDP 443';              Host='www.google.com'; Port=443; Weight=2 }
    )
}

function Invoke-ProbeSuite {
    param(
        [switch]$Quick,
        [switch]$NoAbort,
        [scriptblock]$OnProbe = $null
    )
    $targets = Get-ProbeTargets
    if ($Quick) { $targets = $targets | Where-Object { $_.Key -in @('sanity','ytweb','ytvid','dcapi','stun') } }

    $results = New-Object System.Collections.ArrayList
    $maxW = 0; $got = 0; $fails = 0; $aborted = $false
    foreach ($t in $targets) {
        $maxW += $t.Weight
        $r = $null
        switch ($t.Kind) {
            'tls'  { $r = Invoke-TlsProbe  -Key $t.Key -Title $t.Title -HostName $t.Host -Path $t.Path -ExpectStatus $t.Expect -Weight $t.Weight }
            'stun' { $r = Invoke-StunProbe -Key $t.Key -Title $t.Title -HostName $t.Host -Port $t.Port -Weight $t.Weight }
            'quic' { $r = Invoke-QuicProbe -Key $t.Key -Title $t.Title -HostName $t.Host -Port $t.Port -Weight $t.Weight }
        }
        [void]$results.Add($r)
        if ($r.Ok) { $got += $t.Weight; $fails = 0 } else { $fails++ }
        if ($OnProbe) { & $OnProbe $r }
        if (-not $NoAbort -and $fails -ge 4) { $aborted = $true; break }
    }

    $pct = 0
    if ($maxW -gt 0) { $pct = [int](100 * $got / $maxW) }
    $sanity = $results | Where-Object { $_.Key -eq 'sanity' }
    $sanityOk = ($sanity -ne $null) -and ($sanity.Ok)

    return [pscustomobject]@{
        Score    = $got
        MaxScore = $maxW
        Percent  = $pct
        Results  = $results
        Aborted  = $aborted
        Internet = $sanityOk
    }
}

function Write-ProbeTable {
    param($Suite, [switch]$Compact)
    foreach ($r in $Suite.Results) {
        $mark = if ($r.Ok) { '[+]' } else { '[ ]' }
        $color = if ($r.Ok) { 'Green' } else { 'Red' }
        $tail = ''
        if (-not $r.Ok) { $tail = '  ' + $r.Stage + ' ' + $r.Error }
        elseif (-not $Compact) { $tail = '  ' + $r.Status + ' ' + $r.Ms + 'мс' }
        Write-Host ("    {0} {1,-32} {2}" -f $mark, $r.Title, $tail) -ForegroundColor $color
    }
    Write-Host ("    Итого: {0}/{1} ({2}%)" -f $Suite.Score, $Suite.MaxScore, $Suite.Percent) -ForegroundColor Cyan
}
