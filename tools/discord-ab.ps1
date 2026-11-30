# =====================================================================
#  Discord desync A/B sweep
#  Tests several desync variants for Discord profiles only, measures real
#  throughput to discord.com, gateway handshake and a YouTube regression.
#  Run as Administrator. Log: logs\discord-ab.log
# =====================================================================

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')
. (Join-Path $root 'lib\strategies.ps1')
. (Join-Path $root 'lib\config.ps1')

$logPath = Join-Path $script:LogsDir 'discord-ab.log'
function Say {
    param([string]$Text)
    $line = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Text)
    Write-Host $line
    Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8
}

$DC_URL  = 'https://discord.com/api/v9/applications/detectable'
$YT_URL  = 'https://www.youtube.com/'

function Get-Bytes {
    param([string]$Url, [int]$TimeoutSec = 12)
    $out = & curl.exe -s -o NUL --max-time $TimeoutSec -w '%{size_download}' $Url 2>$null
    $n = 0
    if ($out -and [int]::TryParse(([string]$out).Trim(), [ref]$n)) { return $n }
    return 0
}

function Get-GatewayOk {
    param([int]$Count = 3)
    $ok = 0
    for ($i = 0; $i -lt $Count; $i++) {
        $c = New-Object System.Net.Sockets.TcpClient
        $c.NoDelay = $true
        try {
            if (-not $c.ConnectAsync('gateway.discord.gg', 443).Wait(6000)) { continue }
            $cb = { param($s, $cert, $ch, $err) $true }
            $ssl = New-Object System.Net.Security.SslStream($c.GetStream(), $false, $cb)
            $ssl.AuthenticateAsClient('gateway.discord.gg')
            $req = "GET /?encoding=json&v=9 HTTP/1.1`r`nHost: gateway.discord.gg`r`nUpgrade: websocket`r`nConnection: Upgrade`r`nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==`r`nSec-WebSocket-Version: 13`r`n`r`n"
            $b = [Text.Encoding]::ASCII.GetBytes($req)
            $ssl.Write($b, 0, $b.Length)
            $ssl.Flush()
            $ssl.ReadTimeout = 5000
            $buf = New-Object byte[] 256
            $n = $ssl.Read($buf, 0, 256)
            $txt = [Text.Encoding]::ASCII.GetString($buf, 0, $n)
            if ($txt -match '101') { $ok++ }
            $ssl.Dispose()
        } catch { }
        finally { $c.Close() }
        Start-Sleep -Milliseconds 200
    }
    return $ok
}

$variants = @(
    @{ Id = 'C0_nofilter';    Lines = $null; Start = $false },
    @{ Id = 'V1_msplit_host'; Lines = @('multisplit:pos=host,midsld:seqovl=1'); Start = $true },
    @{ Id = 'V2_reorder';     Lines = @('multidisorder:pos=host,midsld'); Start = $true },
    @{ Id = 'V4_fake_msplit'; Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2', 'multisplit:pos=host,midsld:seqovl=1'); Start = $true },
    @{ Id = 'V3_fake_only';   Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2'); Start = $true },
    @{ Id = 'V5_msplit_plain'; Lines = @('multisplit:pos=host,midsld'); Start = $true },
    @{ Id = 'V0_current';     Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=6', 'multidisorder:pos=1,midsld'); Start = $true }
)

Say '=== discord desync sweep: start ==='
if (-not (Test-Admin)) { Say 'ERROR: script must run elevated'; exit 2 }

$sid = 'msplit_host'
try {
    $m = Select-String -LiteralPath $script:ActiveConf -Pattern '^--comment=(.+)$'
    if ($m) { $sid = $m.Matches[0].Groups[1].Value.Trim() }
} catch { }
Say ('active strategy: ' + $sid)
$strategy = Get-StrategyById $sid
if (-not $strategy) { Say ('ERROR: unknown strategy ' + $sid); exit 3 }

$overrideFile = Join-Path $script:ConfDir 'discord-tls-desync.txt'
$candidate    = Join-Path $script:ConfDir 'sweep.conf'

Stop-ZapretService | Out-Null
Stop-WinwsProcess -Quiet | Out-Null
Start-Sleep -Milliseconds 800

$results = @()
foreach ($v in $variants) {
    Say ('--- ' + $v.Id + ' ---')
    if ($v.Lines) {
        Set-Content -LiteralPath $overrideFile -Value ($v.Lines -join "`r`n") -Encoding ASCII
    } elseif (Test-Path -LiteralPath $overrideFile) {
        Remove-Item -LiteralPath $overrideFile -Force
    }

    Stop-WinwsProcess -Quiet | Out-Null
    if ($v.Start) {
        $null = New-StrategyConfig -Strategy $strategy -OutPath $candidate -IncludeIpSet
        $started = Start-WinwsConfig -ConfigPath $candidate
        if (-not $started) {
            Say ('    winws2 failed to start: ' + $script:LastWinwsError)
            $results += [pscustomobject]@{ Id = $v.Id; Dc = 0; Yt = 0; Gw = 0; Ok = $false }
            continue
        }
        Start-Sleep -Milliseconds 1500
    } else {
        Start-Sleep -Milliseconds 500
    }

    $dc = Get-Bytes $DC_URL 12
    $yt = Get-Bytes $YT_URL 10
    $gw = Get-GatewayOk 3
    $good = ($dc -ge 12000000) -and ($yt -ge 800000) -and ($gw -ge 2)
    Say ('    discord=' + $dc + ' bytes, youtube=' + $yt + ' bytes, gateway=' + $gw + '/3, ok=' + $good)
    $results += [pscustomobject]@{ Id = $v.Id; Dc = $dc; Yt = $yt; Gw = $gw; Ok = $good }
    Stop-WinwsProcess -Quiet | Out-Null
}

$priority = @('C0_nofilter', 'V1_msplit_host', 'V4_fake_msplit', 'V2_reorder', 'V3_fake_only', 'V5_msplit_plain', 'V0_current')
$winner = $null
foreach ($p in $priority) {
    $r = $results | Where-Object { $_.Id -eq $p } | Select-Object -First 1
    if ($r -and $r.Ok) { $winner = $r; break }
}
if (-not $winner) {
    $winner = $results | Sort-Object Dc -Descending | Select-Object -First 1
    Say 'WARNING: no variant passed fully; falling back to max bytes'
}
Say ('WINNER: ' + $winner.Id)

if ($winner.Id -eq 'C0_nofilter') {
    if (Test-Path -LiteralPath $overrideFile) { Remove-Item -LiteralPath $overrideFile -Force }
    $excFile = Join-Path $script:ListsDir 'list-exclude.txt'
    $have = @()
    if (Test-Path -LiteralPath $excFile) { $have = @(Get-Content -LiteralPath $excFile) }
    $domains = @('discord.com', 'discord.gg', 'discord.media', 'discord.dev', 'discord.new', 'discord.co', 'discordstatus.com', 'discordapp.com', 'discordapp.net', 'discordcdn.com')
    $new = @()
    foreach ($d in $domains) { if (-not ($have -contains $d)) { $new += $d } }
    if ($new.Count -gt 0) {
        Add-Content -LiteralPath $excFile -Value ($new -join "`r`n") -Encoding ASCII
        Say ('discord added to exclude list: ' + ($new -join ', '))
    }
    Say 'mode: discord goes direct, no desync'
} else {
    $lines = ($variants | Where-Object { $_.Id -eq $winner.Id }).Lines
    Set-Content -LiteralPath $overrideFile -Value ($lines -join "`r`n") -Encoding ASCII
    Say ('discord override saved: ' + ($lines -join ' + '))
}

New-StrategyConfig -Strategy $strategy -OutPath $script:ActiveConf -IncludeIpSet | Out-Null
Say ('active.conf rebuilt for strategy ' + $strategy.Id)

Stop-WinwsProcess -Quiet | Out-Null
if (Install-ZapretService -ConfigPath $script:ActiveConf) {
    Start-ZapretService | Out-Null
    Start-Sleep -Milliseconds 1500
}
Say ('service state: ' + (Get-ServiceState))
Say ('winws2 running: ' + (Test-WinwsRunning))
Say '=== discord desync sweep: done ==='
