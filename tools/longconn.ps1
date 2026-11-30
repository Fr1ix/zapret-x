# =====================================================================
#  Long-lived TLS connection test: does the DPI keep a connection alive,
#  or does it kill it after N seconds? Compares discord.com vs youtube.com
# =====================================================================

$ErrorActionPreference = 'Continue'

function Test-LongConn {
    param(
        [string]$HostName,
        [string]$Path = '/',
        [int]$Seconds = 120,
        [int]$IntervalMs = 5000
    )
    $c = New-Object System.Net.Sockets.TcpClient
    $c.NoDelay = $true
    $ssl = $null
    try {
        if (-not $c.ConnectAsync($HostName, 443).Wait(8000)) { return ('{0}: connect timeout' -f $HostName) }
        $cb = { param($s, $cert, $ch, $err) $true }
        $ssl = New-Object System.Net.Security.SslStream($c.GetStream(), $false, $cb)
        $ssl.AuthenticateAsClient($HostName)
        $ssl.ReadTimeout = 6000
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $n = 0
        while ($sw.Elapsed.TotalSeconds -lt $Seconds) {
            $n++
            $req = "HEAD {0} HTTP/1.1`r`nHost: {1}`r`nUser-Agent: Mozilla/5.0`r`nConnection: keep-alive`r`n`r`n" -f $Path, $HostName
            $b = [Text.Encoding]::ASCII.GetBytes($req)
            try {
                $ssl.Write($b, 0, $b.Length)
                $ssl.Flush()
            } catch {
                return ('{0}: WRITE failed at {1:N0}s after {2} reqs: {3}' -f $HostName, $sw.Elapsed.TotalSeconds, $n, $_.Exception.GetBaseException().Message)
            }
            $buf = New-Object byte[] 4096
            try {
                $r = $ssl.Read($buf, 0, 4096)
                if ($r -eq 0) {
                    return ('{0}: EOF (server closed) at {1:N0}s after {2} reqs' -f $HostName, $sw.Elapsed.TotalSeconds, $n)
                }
            } catch {
                return ('{0}: READ failed at {1:N0}s after {2} reqs: {3}' -f $HostName, $sw.Elapsed.TotalSeconds, $n, $_.Exception.GetBaseException().Message)
            }
            $wait = [Math]::Min($IntervalMs, [int](($Seconds - $sw.Elapsed.TotalSeconds) * 1000))
            if ($wait -gt 0) { Start-Sleep -Milliseconds $wait }
        }
        return ('{0}: ALIVE full {1}s ({2} reqs)' -f $HostName, $Seconds, $n)
    } catch {
        return ('{0}: FATAL {1}' -f $HostName, $_.Exception.GetBaseException().Message)
    } finally {
        if ($ssl) { try { $ssl.Dispose() } catch { } }
        $c.Close()
    }
}

Write-Host ('=== long connection test, start ' + (Get-Date -Format 'HH:mm:ss') + ' ===')
Write-Host (Test-LongConn -HostName 'discord.com' -Path '/api/v10/gateway' -Seconds 120 -IntervalMs 5000)
Write-Host (Test-LongConn -HostName 'www.youtube.com' -Path '/generate_204' -Seconds 120 -IntervalMs 5000)
Write-Host ('=== done ' + (Get-Date -Format 'HH:mm:ss') + ' ===')
