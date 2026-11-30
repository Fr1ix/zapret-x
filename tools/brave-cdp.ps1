# Проверка ролика в чистом Chromium (Brave, отдельный профиль) через CDP.
param([string]$VideoId = 'lz9pqKAx1ss')

$ErrorActionPreference = 'Continue'
$brave = 'C:\Program Files\BraveSoftware\Brave-Browser\Application\brave.exe'
$tmp = Join-Path $env:TEMP ('bravecdp-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
$url = "https://www.youtube.com/watch?v=$VideoId"
Start-Process -FilePath $brave -ArgumentList "--headless=new", '--remote-debugging-port=9333', "--user-data-dir=$tmp", '--no-first-run', '--no-default-browser-check', '--mute-audio', '--autoplay-policy=no-user-gesture-required', $url
Write-Host "Brave headless запущен, url=$url"

$targets = $null
for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Seconds 1
    try { $targets = Invoke-RestMethod 'http://127.0.0.1:9333/json' -TimeoutSec 3; if ($targets) { break } } catch { }
}
if (-not $targets) { Write-Host 'CDP не поднялся'; exit 1 }
$page = $targets | Where-Object { $_.type -eq 'page' } | Select-Object -First 1
Write-Host ("target: " + $page.url)

$ws = [System.Net.WebSockets.ClientWebSocket]::new()
$ws.ConnectAsync([Uri]$page.webSocketDebuggerUrl, [Threading.CancellationToken]::None).Wait(8000)

function Invoke-Cdp {
    param([int]$Id, [string]$Expression)
    $msg = @{ id = $Id; method = 'Runtime.evaluate'; params = @{ expression = $Expression; returnByValue = $true; awaitPromise = $true } } | ConvertTo-Json -Compress -Depth 6
    $bytes = [Text.Encoding]::UTF8.GetBytes($msg)
    $ws.SendAsync([ArraySegment[byte]]::new($bytes), 'Text', $true, [Threading.CancellationToken]::None).Wait(8000)
    for ($k = 0; $k -lt 12; $k++) {
        $buf = New-Object byte[] 65536
        $r = $ws.ReceiveAsync([ArraySegment[byte]]::new($buf), [Threading.CancellationToken]::None).Result
        $s = [Text.Encoding]::UTF8.GetString($buf, 0, $r.Count)
        if ($s -match ('"id":' + $Id)) { return $s }
    }
    return 'no-response'
}

Write-Host '=== старт воспроизведения ==='
Invoke-Cdp -Id 1 -Expression "(()=>{const v=document.querySelector('video');if(!v)return 'no video';v.muted=true;v.play();return 'play';})()" | Out-Null
Start-Sleep -Seconds 12
Write-Host '=== состояние ==='
$r = Invoke-Cdp -Id 2 -Expression "(()=>{const v=document.querySelector('video');if(!v)return JSON.stringify({video:false});return JSON.stringify({t:Math.round(v.currentTime),rs:v.readyState,buf:v.buffered.length?Math.round(v.buffered.end(0)):0,err:v.error?v.error.code:null,src:(v.currentSrc||'').slice(0,60)});})()"
Write-Host $r

Get-Process brave -ErrorAction SilentlyContinue | Stop-Process -Force
Write-Host 'Brave закрыт'
