# =====================================================================
#  Zapret2 extra-feature sweep
#  Tries the parts of the zapret2 engine we never enabled:
#    - zapret-auto.lua orchestrator (circular: auto rotate strategy on fails)
#    - wssize (TCP window clamp)
#    - tcpseg (tiny segments)
#    - fake with tls_mod=rndsni (random SNI inside the fake packet)
#  Compares every variant against the current config on the same
#  probe suite (12 probes, 29 points) plus real Discord/YouTube bytes.
#  Run as Administrator. Log: logs\zapret2-new.log
# =====================================================================

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')
. (Join-Path $root 'lib\strategies.ps1')
. (Join-Path $root 'lib\config.ps1')
. (Join-Path $root 'lib\probe.ps1')

$logPath = Join-Path $script:LogsDir 'zapret2-new.log'
function Say {
    param([string]$Text)
    $line = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Text)
    Write-Host $line
    Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8
}

function Write-Lines {
    param([System.Collections.Generic.List[string]]$Lines, [string]$Path)
    [IO.File]::WriteAllText($Path, (($Lines -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($false)))
}

function Add-ProfileDesync {
    param([System.Collections.Generic.List[string]]$Lines, [string]$Name, [string[]]$Extra)
    $start = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -eq ('--name=' + $Name)) { $start = $i; break } }
    if ($start -lt 0) { return $false }
    $end = $Lines.Count
    for ($j = $start + 1; $j -lt $Lines.Count; $j++) { if ($Lines[$j] -eq '--new') { $end = $j; break } }
    $at = $end
    for ($k = $end - 1; $k -gt $start; $k--) { if ($Lines[$k].StartsWith('--lua-desync=')) { $at = $k + 1; break } }
    for ($e = $Extra.Count - 1; $e -ge 0; $e--) { $Lines.Insert($at, '--lua-desync=' + $Extra[$e]) }
    return $true
}

function Replace-ProfileDesync {
    param([System.Collections.Generic.List[string]]$Lines, [string]$Name, [string[]]$NewLines)
    $start = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -eq ('--name=' + $Name)) { $start = $i; break } }
    if ($start -lt 0) { return $false }
    $end = $Lines.Count
    for ($j = $start + 1; $j -lt $Lines.Count; $j++) { if ($Lines[$j] -eq '--new') { $end = $j; break } }
    for ($k = $end - 1; $k -gt $start; $k--) {
        if ($Lines[$k].StartsWith('--lua-desync=')) { $Lines.RemoveAt($k) }
    }
    $end2 = $Lines.Count
    for ($j = $start + 1; $j -lt $Lines.Count; $j++) { if ($Lines[$j] -eq '--new') { $end2 = $j; break } }
    for ($e = 0; $e -lt $NewLines.Count; $e++) {
        $Lines.Insert($end2 + $e, '--lua-desync=' + $NewLines[$e])
    }
    return $true
}

function Get-Bytes {
    param([string]$Url, [int]$TimeoutSec = 15)
    $out = & curl.exe -s -o NUL --max-time $TimeoutSec -w '%{size_download}' $Url 2>$null
    $n = 0
    if ($out -and [int]::TryParse(([string]$out).Trim(), [ref]$n)) { return $n }
    return 0
}

$DISCORD = 'https://discord.com/api/v9/applications/detectable'
$YOUTUBE = 'https://www.youtube.com/'

$variants = @(
    @{ Id = 'O0_baseline'; Patch = { param($L) return $true } },
    @{ Id = 'O1_wssize';   Patch = { param($L)
            [void](Add-ProfileDesync $L 'Discord_TLS' @('wssize:wsize=1024:scale=0'))
            [void](Add-ProfileDesync $L 'Common_TLS'  @('wssize:wsize=1024:scale=0'))
            return $true } },
    @{ Id = 'O2_tcpseg';   Patch = { param($L)
            [void](Add-ProfileDesync $L 'Discord_TLS' @('tcpseg:pos=host,endhost'))
            [void](Add-ProfileDesync $L 'Common_TLS'  @('tcpseg:pos=host,endhost'))
            return $true } },
    @{ Id = 'O3_rndsni';   Patch = { param($L)
            [void](Replace-ProfileDesync $L 'Discord_TLS' @(
                'fake:tls_mod=rndsni:tcp_seq=-10000:tcp_ack=-66000:repeats=2',
                'multisplit:pos=host,midsld:seqovl=1'))
            return $true } },
    @{ Id = 'O4_circular'; Patch = { param($L)
            $idx = 0
            for ($i = 0; $i -lt $L.Count; $i++) { if ($L[$i].StartsWith('--lua-init=')) { $idx = $i + 1 } }
            $L.Insert($idx, '--lua-init=@' + (Join-Path $script:LuaDir 'zapret-auto.lua'))
            $L.Insert(0, '--wf-tcp-in=80,443')
            [void](Replace-ProfileDesync $L 'Discord_TLS' @(
                'circular:fails=2',
                'fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2:strategy=1',
                'multisplit:pos=host,midsld:seqovl=1:strategy=1',
                'fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=6:strategy=2:final',
                'multidisorder:pos=1,midsld:strategy=2'))
            return $true } }
)

Say '=== zapret2 extra features sweep: start ==='
if (-not (Test-Admin)) { Say 'ERROR: must be elevated'; exit 2 }

$sid = 'msplit_host'
try {
    $m = Select-String -LiteralPath $script:ActiveConf -Pattern '^--comment=(.+)$'
    if ($m) { $sid = $m.Matches[0].Groups[1].Value.Trim() }
} catch { }
$strategy = Get-StrategyById $sid
if (-not $strategy) { Say ('ERROR: unknown strategy ' + $sid); exit 3 }
Say ('strategy: ' + $sid)

$candidate = Join-Path $script:ConfDir 'sweep2.conf'
Stop-ZapretService | Out-Null
Stop-WinwsProcess -Quiet | Out-Null
Start-Sleep -Milliseconds 800

$rows = @()
foreach ($v in $variants) {
    Say ('--- ' + $v.Id + ' ---')
    $lines = New-StrategyConfig -Strategy $strategy -OutPath $candidate -IncludeIpSet
    $patched = & $v.Patch $lines
    if (-not $patched) { Say '    patch failed'; continue }
    Write-Lines -Lines $lines -Path $candidate

    Stop-WinwsProcess -Quiet | Out-Null
    if (-not (Start-WinwsConfig -ConfigPath $candidate)) {
        Say ('    winws2 refused the config: ' + $script:LastWinwsError)
        $rows += [pscustomobject]@{ Id = $v.Id; Score = -1; Dc = 0; Yt = 0; Note = 'start failed' }
        continue
    }
    Start-Sleep -Milliseconds 1200

    $suite = Invoke-ProbeSuite
    $failed = ($suite.Results | Where-Object { -not $_.Ok } | ForEach-Object { $_.Key }) -join ','
    $dc = Get-Bytes $DISCORD 16
    $yt = Get-Bytes $YOUTUBE 12
    Say ('    score=' + $suite.Score + '/' + $suite.MaxScore + '  discord=' + $dc + '  youtube=' + $yt + '  failed=' + $failed)
    $rows += [pscustomobject]@{ Id = $v.Id; Score = $suite.Score; Dc = $dc; Yt = $yt; Note = $failed }
    Stop-WinwsProcess -Quiet | Out-Null
}

Say ''
Say '=== summary ==='
foreach ($r in $rows) { Say ('  {0,-14} score={1,3}  discord={2,-9} youtube={3,-8} {4}' -f $r.Id, $r.Score, $r.Dc, $r.Yt, $r.Note) }

$best = $rows | Where-Object { $_.Score -ge 0 } | Sort-Object Score -Descending | Select-Object -First 1
if ($best) { Say ('best: ' + $best.Id + ' (' + $best.Score + ')') } else { Say 'no variant produced a score' }

# restore the normal configuration
New-StrategyConfig -Strategy $strategy -OutPath $script:ActiveConf -IncludeIpSet | Out-Null
Stop-WinwsProcess -Quiet | Out-Null
if (Install-ZapretService -ConfigPath $script:ActiveConf) { Start-ZapretService | Out-Null }
Start-Sleep -Milliseconds 1500
Say ('service: ' + (Get-ServiceState) + '  winws2: ' + (Test-WinwsRunning))
Say ('restored: discord=' + (Get-Bytes $DISCORD 16) + '  youtube=' + (Get-Bytes $YOUTUBE 12))
Say '=== zapret2 extra features sweep: done ==='
