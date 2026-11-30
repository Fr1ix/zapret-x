# =====================================================================
#  Hold a Discord gateway WebSocket open for N seconds.
#  Proper HTTP header parse + frame reader, sends masked heartbeats.
# =====================================================================

$ErrorActionPreference = 'Continue'

function Read-Exact {
    param($Ssl, [int]$Count)
    $buf = New-Object byte[] $Count
    $got = 0
    while ($got -lt $Count) {
        $n = $Ssl.Read($buf, $got, $Count - $got)
        if ($n -le 0) { return $null }
        $got += $n
    }
    return $buf
}

function Send-Text {
    param($Ssl, [string]$Text)
    $payload = [Text.Encoding]::UTF8.GetBytes($Text)
    $len = $payload.Length
    $hdr = @(0x81)
    if ($len -lt 126) { $hdr += (0x80 -bor $len) }
    else { $hdr += (0x80 -bor 126); $hdr += [byte]([math]::Floor($len / 256)); $hdr += [byte]($len % 256) }
    $mask = [byte[]](1, 2, 3, 4)
    $frame = New-Object System.Collections.Generic.List[byte]
    foreach ($b in $hdr) { $frame.Add([byte]$b) }
    foreach ($m in $mask) { $frame.Add($m) }
    for ($i = 0; $i -lt $len; $i++) { $frame.Add([byte]($payload[$i] -bxor $mask[$i % 4])) }
    $Ssl.Write($frame.ToArray(), 0, $frame.Count)
    $Ssl.Flush()
}

function Test-Hold {
    param([int]$Seconds = 90)
    $c = New-Object System.Net.Sockets.TcpClient
    $c.NoDelay = $true
    $ssl = $null
    try {
        if (-not $c.ConnectAsync('gateway.discord.gg', 443).Wait(8000)) { return 'connect timeout' }
        $cb = { param($s, $cert, $ch, $err) $true }
        $ssl = New-Object System.Net.Security.SslStream($c.GetStream(), $false, $cb)
        $ssl.AuthenticateAsClient('gateway.discord.gg')
        $ssl.ReadTimeout = 8000
        $req = "GET /?encoding=json&v=9 HTTP/1.1`r`nHost: gateway.discord.gg`r`nUpgrade: websocket`r`nConnection: Upgrade`r`nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==`r`nSec-WebSocket-Version: 13`r`n`r`n"
        $b = [Text.Encoding]::ASCII.GetBytes($req)
        $ssl.Write($b, 0, $b.Length)
        $ssl.Flush()

        # HTTP headers, byte by byte, until CRLFCRLF
        $hdr = New-Object System.Collections.Generic.List[byte]
        while ($true) {
            $one = Read-Exact $ssl 1
            if (-not $one) { return 'EOF inside HTTP headers' }
            $hdr.Add($one[0])
            $k = $hdr.Count
            if ($k -ge 4 -and $hdr[$k-4] -eq 13 -and $hdr[$k-3] -eq 10 -and $hdr[$k-2] -eq 13 -and $hdr[$k-1] -eq 10) { break }
        }
        $status = [Text.Encoding]::ASCII.GetString($hdr.ToArray()).Split("`r`n")[0]
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $frames = 0
        $lastBeat = 0
        while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
            if ($sw.Elapsed.TotalSeconds - $lastBeat -ge 20) {
                try { Send-Text -Ssl $ssl -Text '{"op":1,"d":null}'; $lastBeat = $sw.Elapsed.TotalSeconds }
                catch { return ('WRITE failed at {0:N1}s: {1}' -f $sw.Elapsed.TotalSeconds, $_.Exception.GetBaseException().Message) }
            }
            $h = $null
            try { $h = Read-Exact $ssl 2 } catch { $h = $null }
            if (-not $h) {
                if ($sw.Elapsed.TotalSeconds -ge $Seconds) { break }
                continue
            }
            $op = $h[0] -band 0x0F
            $len = $h[1] -band 0x7F
            if ($len -eq 126) { $e = Read-Exact $ssl 2; if (-not $e) { return ('EOF in len at {0:N1}s' -f $sw.Elapsed.TotalSeconds) }; $len = ([int]$e[0] -shl 8) -bor $e[1] }
            elseif ($len -eq 127) { $e = Read-Exact $ssl 8; if (-not $e) { return ('EOF in len64 at {0:N1}s' -f $sw.Elapsed.TotalSeconds) }; $len = 0 }
            if ($len -gt 0) { $pl = Read-Exact $ssl $len; if (-not $pl) { return ('EOF in payload at {0:N1}s' -f $sw.Elapsed.TotalSeconds) } }
            $frames++
            if ($op -eq 8 -and $pl -and $len -ge 2) {
                $code = ([int]$pl[0] -shl 8) -bor $pl[1]
                $reason = ''
                if ($len -gt 2) { $reason = [Text.Encoding]::UTF8.GetString($pl, 2, $len - 2) }
                return ('CLOSE by server at {0:N1}s: code={1} reason={2}' -f $sw.Elapsed.TotalSeconds, $code, $reason)
            }
            if ($op -eq 7 -and $frames -eq 1) { }
        }
        return ('ALIVE full {0}s, frames={1}' -f $Seconds, $frames)
    } catch {
        $m = $_.Exception.GetBaseException().Message
        return ('ERROR: ' + $m)
    } finally {
        if ($ssl) { try { $ssl.Dispose() } catch { } }
        $c.Close()
    }
}

Write-Host ('hold test start ' + (Get-Date -Format 'HH:mm:ss') + ' (' + (Get-Content -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\active.conf') | Select-String '^--comment=').Line + ')')
Write-Host (Test-Hold -Seconds 90)
Write-Host ('hold test end ' + (Get-Date -Format 'HH:mm:ss'))
