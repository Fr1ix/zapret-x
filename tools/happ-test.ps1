# =====================================================================
#  Проверка: даёт ли Happ рабочий маршрут до заблокированного узла
#  googlevideo, который не лечится обходом DPI. Запуск от администратора.
# =====================================================================
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\common.ps1')
$log = Join-Path $script:LogsDir 'happ-test.log'
function Say { param([string]$T) $l = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $T); Write-Host $l; Add-Content -LiteralPath $log -Value $l -Encoding UTF8 }

function Test-Tls {
    param([string]$Ip, [string]$Sni, [int]$TimeoutMs = 8000)
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        if (-not $c.ConnectAsync($Ip, 443).Wait($TimeoutMs)) { return 'tcp-timeout' }
        $cb = { param($s, $cert, $ch, $err) $true }
        $ssl = New-Object System.Net.Security.SslStream($c.GetStream(), $false, $cb)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $ssl.AuthenticateAsClient($Sni)
        $sw.Stop(); $ssl.Dispose()
        return ('ok ' + $sw.ElapsedMilliseconds + 'ms')
    } catch { return 'FAIL' } finally { $c.Close() }
}

Say '=== happ test ==='
if (-not (Test-Admin)) { Say 'ERROR: нужен админ'; exit 2 }

Say ('до: HappService=' + (Get-Service HappService -ErrorAction SilentlyContinue).Status)
Say ('  заблокированный узел: ' + (Test-Tls '74.125.111.133' 'rr5---sn-aj5goc-5x.googlevideo.com' 6000))

try { Start-Service HappService -ErrorAction Stop; Say 'служба Happ запущена' } catch { Say ('не удалось запустить: ' + $_.Exception.Message) }

$ok = $false
for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Seconds 2
    $tun = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'happ' -and $_.Status -eq 'Up' }
    if ($tun) { $ok = $true; Say ('интерфейс: ' + $tun.Name + ' Up'); break }
}
if (-not $ok) { Say 'интерфейс happ-tun не поднялся' }

Start-Sleep -Seconds 3
Say ('после: HappService=' + (Get-Service HappService -ErrorAction SilentlyContinue).Status)
Say ('  заблокированный узел: ' + (Test-Tls '74.125.111.133' 'rr5---sn-aj5goc-5x.googlevideo.com' 10000))
Say ('  рабочий узел:         ' + (Test-Tls '109.195.169.76' 'rr1---sn-xguxaxjvh-g1oe.googlevideo.com' 10000))
$yt = & curl.exe -s -o NUL --max-time 20 -w '%{http_code} %{size_download} %{time_total}' 'https://www.youtube.com/' 2>&1
Say ('  youtube.com: ' + ([string]$yt).Trim())
Say '=== done ==='
