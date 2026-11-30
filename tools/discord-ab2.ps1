# =====================================================================
#  Discord desync sweep #2
#  Goal: make discord.com work even through the Cloudflare IPs that the
#  DPI throttles after ~17 KB. Test URL is pinned to a throttled IP with
#  --resolve, so the result is deterministic and fast.
#  Run as Administrator. Log: logs\discord-ab2.log
# =====================================================================

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')
. (Join-Path $root 'lib\strategies.ps1')
. (Join-Path $root 'lib\config.ps1')

$logPath = Join-Path $script:LogsDir 'discord-ab2.log'
function Say {
    param([string]$Text)
    $line = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Text)
    Write-Host $line
    Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8
}

$THROTTLED = '162.159.137.232'
$GOODIP    = '162.159.136.232'
$BIG       = 'https://discord.com/api/v9/applications/detectable'

function Get-PinnedBytes {
    param([string]$Ip, [int]$TimeoutSec = 14)
    $out = & curl.exe -s -o NUL --max-time $TimeoutSec --resolve "discord.com:443:$Ip" -w '%{size_download}' $BIG 2>$null
    $n = 0
    if ($out -and [int]::TryParse(([string]$out).Trim(), [ref]$n)) { return $n }
    return 0
}

function Get-PlainBytes {
    param([string]$Url, [int]$TimeoutSec = 12)
    $out = & curl.exe -s -o NUL --max-time $TimeoutSec -w '%{size_download}' $Url 2>$null
    $n = 0
    if ($out -and [int]::TryParse(([string]$out).Trim(), [ref]$n)) { return $n }
    return 0
}

$variants = @(
    @{ Id = 'A_fake2_seq664';  Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2', 'multisplit:pos=host,midsld:seqovl=664') },
    @{ Id = 'B_fake2_seq681';  Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2', 'multisplit:pos=host,midsld:seqovl=681') },
    @{ Id = 'C_fake6_seq664';  Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=6', 'multisplit:pos=host,midsld:seqovl=664') },
    @{ Id = 'D_fake2_seq1400'; Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2', 'multisplit:pos=host,midsld:seqovl=1400') },
    @{ Id = 'E_fake2_seq664_p1'; Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2', 'multisplit:pos=1,midsld:seqovl=664') },
    @{ Id = 'F_fake10_seq664'; Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=10', 'multisplit:pos=host,midsld:seqovl=664') },
    @{ Id = 'G_current';       Lines = @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2', 'multisplit:pos=host,midsld:seqovl=1') }
)

Say '=== discord sweep #2: start ==='
if (-not (Test-Admin)) { Say 'ERROR: must be elevated'; exit 2 }

$sid = 'msplit_host'
try {
    $m = Select-String -LiteralPath $script:ActiveConf -Pattern '^--comment=(.+)$'
    if ($m) { $sid = $m.Matches[0].Groups[1].Value.Trim() }
} catch { }
$strategy = Get-StrategyById $sid
Say ('strategy: ' + $sid + '  throttled IP: ' + $THROTTLED)

$overrideFile = Join-Path $script:ConfDir 'discord-tls-desync.txt'
$candidate = Join-Path $script:ConfDir 'sweep.conf'

Stop-ZapretService | Out-Null
Stop-WinwsProcess -Quiet | Out-Null
Start-Sleep -Milliseconds 800

Say ('control without any filter: throttled=' + (Get-PinnedBytes $THROTTLED) + ' good=' + (Get-PinnedBytes $GOODIP))

$results = @()
foreach ($v in $variants) {
    Say ('--- ' + $v.Id + ' ---')
    Set-Content -LiteralPath $overrideFile -Value ($v.Lines -join "`r`n") -Encoding ASCII
    Stop-WinwsProcess -Quiet | Out-Null
    $null = New-StrategyConfig -Strategy $strategy -OutPath $candidate -IncludeIpSet
    if (-not (Start-WinwsConfig -ConfigPath $candidate)) {
        Say ('    winws2 failed: ' + $script:LastWinwsError)
        $results += [pscustomobject]@{ Id = $v.Id; Bad = 0; Good = 0; Yt = 0; Ok = $false }
        continue
    }
    Start-Sleep -Milliseconds 1500
    $bad  = Get-PinnedBytes $THROTTLED
    $good = Get-PinnedBytes $GOODIP
    $yt   = Get-PlainBytes 'https://www.youtube.com/'
    $ok = ($bad -ge 12000000) -and ($yt -ge 800000)
    Say ('    throttled=' + $bad + '  good=' + $good + '  youtube=' + $yt + '  ok=' + $ok)
    $results += [pscustomobject]@{ Id = $v.Id; Bad = $bad; Good = $good; Yt = $yt; Ok = $ok }
    Stop-WinwsProcess -Quiet | Out-Null
}

$winner = $results | Where-Object { $_.Ok } | Sort-Object Bad -Descending | Select-Object -First 1
if (-not $winner) {
    $winner = $results | Sort-Object Bad -Descending | Select-Object -First 1
    Say 'WARNING: nothing passed; keeping best by throttled bytes'
}
Say ('WINNER: ' + $winner.Id)

$lines = ($variants | Where-Object { $_.Id -eq $winner.Id }).Lines
Set-Content -LiteralPath $overrideFile -Value ($lines -join "`r`n") -Encoding ASCII
Say ('override saved: ' + ($lines -join ' + '))

New-StrategyConfig -Strategy $strategy -OutPath $script:ActiveConf -IncludeIpSet | Out-Null
Stop-WinwsProcess -Quiet | Out-Null
if (Install-ZapretService -ConfigPath $script:ActiveConf) {
    Start-ZapretService | Out-Null
    Start-Sleep -Milliseconds 1500
}
Say ('service: ' + (Get-ServiceState) + '  winws2: ' + (Test-WinwsRunning))
Say ('final check: throttled=' + (Get-PinnedBytes $THROTTLED) + ' youtube=' + (Get-PlainBytes 'https://www.youtube.com/'))
Say '=== discord sweep #2: done ==='
