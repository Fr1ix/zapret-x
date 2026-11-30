# =====================================================================
#  Discord IP pin
#  Problem: the ISP DPI throttles the (Cloudflare IP + Discord SNI) pairs
#  it knows, killing the flow after ~17 KB. Some Cloudflare edges are not
#  on that list and work at full speed.
#  This script finds a working edge and pins the Discord hostnames to it
#  through the Windows hosts file, then restarts Discord and reports.
#  Run as Administrator.
# =====================================================================

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')

$log = Join-Path $script:LogsDir 'discord-ipfix.log'
function Say {
    param([string]$Text)
    $line = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $Text)
    Write-Host $line
    Add-Content -LiteralPath $log -Value $line -Encoding UTF8
}

if (-not (Test-Admin)) { Say 'ERROR: must be elevated'; exit 2 }

$HOSTS = 'C:\Windows\System32\drivers\etc\hosts'
$BEGIN = '# === ZAPRET X discord ip pin begin ==='
$END   = '# === ZAPRET X discord ip pin end ==='

# hostnames the Discord client actually resolves
$namesFile = Join-Path $script:ConfDir 'discord-pin-names.txt'
$pinNames = @()
if (Test-Path -LiteralPath $namesFile) {
    $pinNames = @(Get-Content -LiteralPath $namesFile -Encoding UTF8 |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and -not $_.StartsWith('#') })
}
if ($pinNames.Count -eq 0) {
    $pinNames = @(
        'discord.com',
        'discord.gg',
        'gateway.discord.gg',
        'gateway-us-east1-d.discord.gg',
        'cdn.discordapp.com',
        'discordapp.com',
        'discordapp.net',
        'media.discordapp.net',
        'images-ext-1.discordapp.net',
        'images-ext-2.discordapp.net',
        'images.discordapp.net',
        'discord.media',
        'discordstatus.com'
    )
}

function Get-IPv4 {
    param([string]$Name)
    return @([System.Net.Dns]::GetHostAddresses($Name) |
        Where-Object { $_.AddressFamily -eq 'InterNetwork' } |
        ForEach-Object { $_.IPAddressToString } | Sort-Object -Unique)
}

function Test-Edge {
    param([string]$Ip)
    # A throttled edge stops the flow after ~17 KB, a healthy one delivers all 13 MB.
    $big = & curl.exe -s -o NUL --max-time 14 --resolve ("discord.com:443:" + $Ip) -w '%{size_download}' 'https://discord.com/api/v9/applications/detectable' 2>$null
    $n = 0
    if ($big -and [int]::TryParse(([string]$big).Trim(), [ref]$n)) { } else { $n = 0 }
    Say ('      bytes=' + $n)
    return ($n -ge 12000000)
}

Say '=== discord ip pin: start ==='

# -------- step 0: known-good desync for Discord --------
# Sweep 1 winner. Must be active before edges are probed, otherwise a bad
# desync makes every Cloudflare edge look throttled.
. (Join-Path $root 'lib\strategies.ps1')
. (Join-Path $root 'lib\config.ps1')
$goodLines = @(
    'fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=2',
    'multisplit:pos=host,midsld:seqovl=1'
)
$overrideFile = Join-Path $script:ConfDir 'discord-tls-desync.txt'
Set-Content -LiteralPath $overrideFile -Value ($goodLines -join "`r`n") -Encoding ASCII
Say ('desync override set: ' + ($goodLines -join ' + '))
$sid = 'alt2'
try {
    $m = Select-String -LiteralPath $script:ActiveConf -Pattern '^--comment=(.+)$'
    if ($m) { $sid = $m.Matches[0].Groups[1].Value.Trim() }
} catch { }
$strategy = Get-StrategyById $sid
if ($strategy) {
    New-StrategyConfig -Strategy $strategy -OutPath $script:ActiveConf -IncludeIpSet | Out-Null
    Stop-WinwsProcess -Quiet | Out-Null
    if (Install-ZapretService -ConfigPath $script:ActiveConf) { Start-ZapretService | Out-Null }
    Start-Sleep -Milliseconds 2000
    Say ('service ' + (Get-ServiceState) + ', winws2 ' + (Test-WinwsRunning) + ', strategy ' + $sid)
}

$cands = @('162.159.134.234', '162.159.136.232')
$rest = @()
foreach ($n in 'discord.com', 'gateway.discord.gg', 'cdn.discordapp.com') { $rest += Get-IPv4 $n }
$cands = ($cands + ($rest | Sort-Object -Unique)) | Select-Object -Unique
Say ('candidates: ' + ($cands -join ' '))

$best = $null
foreach ($ip in $cands) {
    $ok = Test-Edge $ip
    Say ('  ' + $ip + ' -> ' + $ok)
    if ($ok) { $best = $ip; break }
}

if (-not $best) {
    Say 'ERROR: no working Cloudflare edge found, hosts file left untouched'
    exit 3
}
Say ('working edge: ' + $best)

# -------- hosts file --------
$raw = [IO.File]::ReadAllText($HOSTS, [Text.Encoding]::Default)
$backup = Join-Path $script:ConfDir 'hosts.backup.txt'
[IO.File]::WriteAllText($backup, $raw, [Text.Encoding]::Default)
Say ('hosts backed up to ' + $backup)

$lines = $raw -split "`r?`n"
$out = New-Object System.Collections.Generic.List[string]
$skip = $false
foreach ($l in $lines) {
    if ($l.Trim() -eq $BEGIN) { $skip = $true; continue }
    if ($l.Trim() -eq $END) { $skip = $false; continue }
    if (-not $skip) { $out.Add($l) }
}
while ($out.Count -gt 0 -and $out[$out.Count - 1].Trim() -eq '') { $out.RemoveAt($out.Count - 1) }
$out.Add('')
$out.Add($BEGIN)
foreach ($n in $pinNames) { $out.Add($best + ' ' + $n) }
$out.Add($END)
[IO.File]::WriteAllText($HOSTS, (($out -join "`r`n") + "`r`n"), [Text.Encoding]::Default)
Say ('hosts updated: ' + $pinNames.Count + ' entries -> ' + $best)

& ipconfig.exe /flushdns | Out-Null
Say 'dns cache flushed'

# -------- restart discord and watch --------
$crashLog = Get-ChildItem (Join-Path $env:APPDATA 'discord\module_data\crashlogs') -Filter '*events.log' |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
$offset = 0
if ($crashLog) { $offset = $crashLog.Length }
$renderer = Join-Path $env:APPDATA 'discord\logs\renderer_js.log'
$rOffset = 0
if (Test-Path $renderer) { $rOffset = (Get-Item $renderer).Length }

Get-Process discord -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 3
Start-Process -FilePath (Join-Path $env:LOCALAPPDATA 'Discord\Update.exe') -ArgumentList '--processStart', 'Discord.exe'
Say 'discord restarted, watching 180 s'

$deadline = (Get-Date).AddSeconds(180)
$failCount = 0
$resetCount = 0
$gwEvents = 0
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 10
    if ($crashLog -and (Test-Path $crashLog.FullName)) {
        $fs = [IO.File]::Open($crashLog.FullName, 'Open', 'Read', 'ReadWrite')
        try {
            $fs.Position = $offset
            $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::Default)
            $chunk = $sr.ReadToEnd()
            $offset = $fs.Position
        } finally { $fs.Dispose() }
        if ($chunk) {
            $failCount += ([regex]::Matches($chunk, 'did-fail-load')).Count
            $resetCount += ([regex]::Matches($chunk, 'ERR_CONNECTION_RESET')).Count
        }
    }
    if (Test-Path $renderer) {
        $fs = [IO.File]::Open($renderer, 'Open', 'Read', 'ReadWrite')
        try {
            $fs.Position = $rOffset
            $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
            $chunk2 = $sr.ReadToEnd()
            $rOffset = $fs.Position
        } finally { $fs.Dispose() }
        if ($chunk2) { $gwEvents += ([regex]::Matches($chunk2, 'GatewaySocket|Starting plugins \(stage Init\)')).Count }
    }
}

Say ('=== result after 180 s with pinned edge ' + $best + ' ===')
Say ('  did-fail-load events : ' + $failCount)
Say ('  ERR_CONNECTION_RESET : ' + $resetCount)
Say ('  gateway/reload events: ' + $gwEvents)
$p = Get-Process discord -ErrorAction SilentlyContinue
if ($p) {
    $c = @(Get-NetTCPConnection -State Established | Where-Object { $p.Id -contains $_.OwningProcess -and $_.RemotePort -eq 443 })
    Say ('  discord procs: ' + @($p).Count + ', established 443: ' + $c.Count)
    foreach ($x in $c) { Say ('    -> ' + $x.RemoteAddress) }
}
Say '=== discord ip pin: done ==='
