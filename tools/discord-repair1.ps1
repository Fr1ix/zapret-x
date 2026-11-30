# =====================================================================
#  Discord client repair step 1: move Chromium caches aside, restart,
#  then watch the gateway for 150 s and report every WS CLOSED.
# =====================================================================

$ErrorActionPreference = 'Continue'
$base = Join-Path $env:APPDATA 'discord'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$bak = Join-Path $env:APPDATA ('discord-cache-backup-' + $stamp)
$log = Join-Path (Split-Path -Parent $PSScriptRoot) 'logs\discord-client.log'

function Say { param([string]$T) $l = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $T); Write-Host $l; Add-Content -LiteralPath $log -Value $l -Encoding UTF8 }

Say '=== discord client repair: step 1 (caches) ==='

Get-Process discord -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 3
Say ('discord stopped, remaining: ' + @(Get-Process discord -ErrorAction SilentlyContinue).Count)

New-Item -ItemType Directory -Force -Path $bak | Out-Null
$caches = @('Cache', 'Code Cache', 'GPUCache', 'DawnGraphiteCache', 'DawnWebGPUCache',
            'GrShaderCache', 'ShaderCache', 'GPUPersistentCache', 'VideoDecodeStats',
            'Session Storage', 'blob_storage')
foreach ($c in $caches) {
    $src = Join-Path $base $c
    if (Test-Path -LiteralPath $src) {
        try {
            Move-Item -LiteralPath $src -Destination (Join-Path $bak $c) -Force -ErrorAction Stop
            Say ('moved: ' + $c)
        } catch {
            Say ('could not move ' + $c + ': ' + $_.Exception.Message)
        }
    }
}
Say ('backup at: ' + $bak)

$exe = Join-Path $env:LOCALAPPDATA 'Discord\Update.exe'
Start-Process -FilePath $exe -ArgumentList '--processStart', 'Discord.exe' -WindowStyle Normal
Say 'discord started'

$renderer = Join-Path $base 'logs\renderer_js.log'
Start-Sleep -Seconds 25
$startPos = 0
if (Test-Path -LiteralPath $renderer) { $startPos = (Get-Item -LiteralPath $renderer).Length }
Say ('watching gateway for 150 s (log offset ' + $startPos + ')')

$deadline = (Get-Date).AddSeconds(150)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 5
    if (Test-Path -LiteralPath $renderer) {
        $fs = [IO.File]::Open($renderer, 'Open', 'Read', 'ReadWrite')
        try {
            $fs.Position = $startPos
            $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
            $chunk = $sr.ReadToEnd()
            $startPos = $fs.Position
        } finally { $fs.Dispose() }
        if ($chunk) {
            foreach ($line in ($chunk -split "`r?`n")) {
                if ($line -match 'GatewaySocket|WS CLOSED|READY|AUTHENTICATED') { Say ('   ' + $line) }
            }
        }
    }
}
Say '=== step 1 done ==='
Say ('established 443 now: ' + @(Get-NetTCPConnection -State Established | Where-Object { (Get-Process discord -ErrorAction SilentlyContinue).Id -contains $_.OwningProcess -and $_.RemotePort -eq 443 }).Count)
