# =====================================================================
#  Discord / YouTube post-fix verification (read-only, no admin needed)
# =====================================================================

$ErrorActionPreference = 'SilentlyContinue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')

function Out-Line { param([string]$Text) Write-Host $Text }

Out-Line '=== state ==='
Out-Line ('service      : ' + (Get-ServiceState))
Out-Line ('winws2       : ' + (Test-WinwsRunning))
$sid = '?'
try {
    $m = Select-String -LiteralPath $script:ActiveConf -Pattern '^--comment=(.+)$'
    if ($m) { $sid = $m.Matches[0].Groups[1].Value.Trim() }
} catch { }
Out-Line ('strategy     : ' + $sid)
$ov = Join-Path $script:ConfDir 'discord-tls-desync.txt'
if (Test-Path -LiteralPath $ov) {
    Out-Line ('discord ovr  : ' + ((Get-Content -LiteralPath $ov) -join ' + '))
} else {
    Out-Line 'discord ovr  : (none)'
}
$dcExcl = 0
$excFile = Join-Path $script:ListsDir 'list-exclude.txt'
if (Test-Path -LiteralPath $excFile) {
    $dcExcl = @(Get-Content -LiteralPath $excFile | Where-Object { $_ -match '^discord' }).Count
}
Out-Line ('discord excl : ' + $dcExcl + ' lines in list-exclude.txt')

Out-Line ''
Out-Line '=== measurements ==='
function Get-Bytes {
    param([string]$Url, [int]$TimeoutSec = 15)
    $out = & curl.exe -s -o NUL --max-time $TimeoutSec -w '%{size_download} %{time_total}' $Url 2>$null
    return ([string]$out).Trim()
}
Out-Line ('discord api (13 MB)  : ' + (Get-Bytes 'https://discord.com/api/v9/applications/detectable' 20))
Out-Line ('discord gateway(api) : ' + (Get-Bytes 'https://discord.com/api/v10/gateway' 10))
Out-Line ('youtube html         : ' + (Get-Bytes 'https://www.youtube.com/' 15))
Out-Line ('ytimg thumb          : ' + (Get-Bytes 'https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg' 10))
Out-Line ('cloudflare npm       : ' + (Get-Bytes 'https://registry.npmjs.org/-/v1/search?text=react&size=200' 15))

Out-Line ''
Out-Line '=== gateway websocket handshake x3 ==='
$ok = 0
for ($i = 0; $i -lt 3; $i++) {
    $c = New-Object System.Net.Sockets.TcpClient
    $c.NoDelay = $true
    try {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        if (-not $c.ConnectAsync('gateway.discord.gg', 443).Wait(6000)) { Out-Line ('  #' + ($i + 1) + ' connect timeout'); continue }
        $cb = { param($s, $cert, $ch, $err) $true }
        $ssl = New-Object System.Net.Security.SslStream($c.GetStream(), $false, $cb)
        $ssl.AuthenticateAsClient('gateway.discord.gg')
        $req = "GET /?encoding=json&v=9 HTTP/1.1`r`nHost: gateway.discord.gg`r`nUpgrade: websocket`r`nConnection: Upgrade`r`nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==`r`nSec-WebSocket-Version: 13`r`n`r`n"
        $b = [Text.Encoding]::ASCII.GetBytes($req)
        $ssl.Write($b, 0, $b.Length)
        $ssl.Flush()
        $ssl.ReadTimeout = 5000
        $buf = New-Object byte[] 512
        $n = $ssl.Read($buf, 0, 512)
        $sw.Stop()
        $txt = [Text.Encoding]::ASCII.GetString($buf, 0, $n)
        $first = ($txt -split "`r?`n")[0]
        if ($first -match '101') { $ok++ }
        Out-Line ('  #' + ($i + 1) + ' ' + $sw.ElapsedMilliseconds + 'ms  ' + $first)
        $ssl.Dispose()
    } catch {
        Out-Line ('  #' + ($i + 1) + ' FAIL ' + $_.Exception.GetBaseException().Message)
    } finally { $c.Close() }
    Start-Sleep -Milliseconds 250
}
Out-Line ('gateway ok: ' + $ok + '/3')

Out-Line ''
Out-Line '=== discord client ==='
$p = Get-Process discord
if (-not $p) {
    Out-Line 'discord: not running'
} else {
    $main = $p | Sort-Object StartTime | Select-Object -First 1
    Out-Line ('discord: pid ' + $main.Id + ' since ' + $main.StartTime.ToString('HH:mm:ss') + ', ' + $p.Count + ' procs')
    $conns = Get-NetTCPConnection -State Established | Where-Object { $p.Id -contains $_.OwningProcess -and $_.RemotePort -eq 443 }
    Out-Line ('established 443: ' + @($conns).Count)
    foreach ($cn in @($conns)) { Out-Line ('   ' + $cn.RemoteAddress) }
}
