# =====================================================================
#  OOB sweep: пробуем приём Out-Of-Band (URG) в движке zapret2.
#  Метрика: проходит ли TLS до ЗАБЛОКИРОВАННОГО адреса googlevideo,
#  не ломается ли YouTube-страница и Discord.
#  Запуск от администратора. Лог: logs\oob-sweep.log
# =====================================================================
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')
. (Join-Path $root 'lib\strategies.ps1')
. (Join-Path $root 'lib\config.ps1')

$log = Join-Path $script:LogsDir 'oob-sweep.log'
function Say { param([string]$T) $l = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $T); Write-Host $l; Add-Content -LiteralPath $log -Value $l -Encoding UTF8 }

$BAD_IP  = '74.125.111.133'
$BAD_SNI = 'rr5---sn-aj5goc-5x.googlevideo.com'
$GOOD_IP = '109.195.169.76'
$GOOD_SNI = 'rr1---sn-xguxaxjvh-g1oe.googlevideo.com'

function Test-Tls {
    param([string]$Ip, [string]$Sni, [int]$TimeoutMs = 6000)
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        if (-not $c.ConnectAsync($Ip, 443).Wait($TimeoutMs)) { return 'tcp-timeout' }
        $cb = { param($s, $cert, $ch, $err) $true }
        $ssl = New-Object System.Net.Security.SslStream($c.GetStream(), $false, $cb)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $ssl.AuthenticateAsClient($Sni)
        $sw.Stop()
        $ssl.Dispose()
        return ('ok ' + $sw.ElapsedMilliseconds + 'ms')
    } catch {
        return 'FAIL'
    } finally { $c.Close() }
}

function Get-Bytes {
    param([string]$Url, [int]$T = 15)
    $out = & curl.exe -s -o NUL --max-time $T -w '%{size_download}' $Url 2>$null
    $n = 0
    if ($out -and [int]::TryParse(([string]$out).Trim(), [ref]$n)) { return $n }
    return 0
}

$variants = @(
    @{ Id = 'V0_current';   Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=6', 'multidisorder:pos=1,midsld') },
    @{ Id = 'V1_oob';       Lines = @('oob:char=x:urp=b', 'fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=6', 'multidisorder:pos=1,midsld') },
    @{ Id = 'V2_oob_last';  Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=6', 'multidisorder:pos=1,midsld', 'oob:char=x:urp=b') },
    @{ Id = 'V3_oob_ttl';   Lines = @('oob:char=x:urp=b', 'fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=6:ip_ttl=1', 'multisplit:pos=host,midsld:seqovl=1') },
    @{ Id = 'V4_oob_only';  Lines = @('oob:char=x:urp=b') }
)

Say '=== oob sweep start ==='
if (-not (Test-Admin)) { Say 'ERROR: нужен админ'; exit 2 }

$sid = 'alt2'
try {
    $m = Select-String -LiteralPath $script:ActiveConf -Pattern '^--comment=(.+)$'
    if ($m) { $sid = $m.Matches[0].Groups[1].Value.Trim() }
} catch { }
$s = Get-StrategyById $sid
Say ('стратегия: ' + $sid)

$overrideFile = Join-Path $script:ConfDir 'youtube-tls-desync.txt'
$candidate = Join-Path $script:ConfDir 'oob.conf'

Stop-ZapretService | Out-Null
Stop-WinwsProcess -Quiet | Out-Null
Start-Sleep -Milliseconds 700

$rows = @()
foreach ($v in $variants) {
    Say ('--- ' + $v.Id + ' ---')
    Set-Content -LiteralPath $overrideFile -Value ($v.Lines -join "`r`n") -Encoding ASCII
    $null = New-StrategyConfig -Strategy $s -OutPath $candidate -IncludeIpSet
    if (-not (Start-WinwsConfig -ConfigPath $candidate)) {
        Say ('    winws2 не стартовал: ' + $script:LastWinwsError)
        $rows += [pscustomobject]@{ Id = $v.Id; Bad = 'start-fail'; Good = ''; Yt = 0; Dc = 0 }
        continue
    }
    Start-Sleep -Milliseconds 1200
    $bad  = Test-Tls $BAD_IP  $BAD_SNI
    $good = Test-Tls $GOOD_IP $GOOD_SNI
    $yt = Get-Bytes 'https://www.youtube.com/' 12
    $dc = Get-Bytes 'https://discord.com/api/v9/applications/detectable' 16
    Say ('    заблокированный узел=' + $bad + '  рабочий узел=' + $good + '  youtube=' + $yt + '  discord=' + $dc)
    $rows += [pscustomobject]@{ Id = $v.Id; Bad = $bad; Good = $good; Yt = $yt; Dc = $dc }
    Stop-WinwsProcess -Quiet | Out-Null
}

Say ''
Say '=== ИТОГ ==='
foreach ($r in $rows) { Say ('  {0,-12} заблок={1,-10} рабочий={2,-8} yt={3,-8} dc={4}' -f $r.Id, $r.Bad, $r.Good, $r.Yt, $r.Dc) }

# вернуть штатную конфигурацию
Remove-Item -LiteralPath $overrideFile -Force -ErrorAction SilentlyContinue
$null = New-StrategyConfig -Strategy $s -OutPath $script:ActiveConf -IncludeIpSet
Stop-WinwsProcess -Quiet | Out-Null
if (Install-ZapretService -ConfigPath $script:ActiveConf) { Start-ZapretService | Out-Null }
Start-Sleep -Milliseconds 1500
Say ('служба: ' + (Get-ServiceState) + '  winws2: ' + (Test-WinwsRunning))
Say '=== oob sweep done ==='
