# =====================================================================
#  Zapret X - общие функции (пути, логи, процессы, служба)
# =====================================================================

$script:AppName   = 'ZAPRET X'
$script:Version   = '1.0'
$script:Root      = Split-Path -Parent $PSScriptRoot
$script:LibDir    = $PSScriptRoot
$script:Bindir    = $script:Root
$script:ListsDir  = Join-Path $script:Root 'lists'
$script:LuaDir    = Join-Path $script:Root 'lua'
$script:FakeDir   = Join-Path $script:Root 'fake'
$script:ConfDir   = Join-Path $script:Root 'config'
$script:LogsDir   = Join-Path $script:Root 'logs'
$script:WinwsExe  = Join-Path $script:Root 'winws2.exe'
$script:ActiveConf= Join-Path $script:ConfDir 'active.conf'
$script:ActiveJson= Join-Path $script:ConfDir 'active.json'
$script:ResultsJson = Join-Path $script:ConfDir 'results.json'
$script:StateJson = Join-Path $script:ConfDir 'state.json'
$script:ServiceName = 'ZapretX'
$script:LogFile   = Join-Path $script:LogsDir ('zapret-' + (Get-Date -Format 'yyyy-MM-dd') + '.log')

foreach ($d in $script:ListsDir, $script:ConfDir, $script:LogsDir) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
}

# ---------------------------------------------------------------- вывод
function Write-Banner {
    param([string]$Text)
    Write-Host ''
    Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
    Write-Host ('   ' + $Text) -ForegroundColor Cyan
    Write-Host ('  ' + ('=' * 62)) -ForegroundColor DarkCyan
}

function Write-Step  { param([string]$Text) Write-Host "  [*] $Text" -ForegroundColor Gray }
function Write-Ok    { param([string]$Text) Write-Host "  [+] $Text" -ForegroundColor Green }
function Write-Warn  { param([string]$Text) Write-Host "  [!] $Text" -ForegroundColor Yellow }
function Write-Err   { param([string]$Text) Write-Host "  [x] $Text" -ForegroundColor Red }
function Write-Info  { param([string]$Text) Write-Host "      $Text" -ForegroundColor DarkGray }

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    try {
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
        Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    } catch { }
}

# --------------------------------------------------------------- утилиты
function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-Elevated {
    <# Перезапускает текущий скрипт от администратора и ждёт завершения. #>
    param([string[]]$Arguments)
    $exe = (Get-Process -Id $PID).Path
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $script:MainScript + '"')) + $Arguments
    $p = Start-Process -FilePath $exe -ArgumentList $argList -Verb RunAs -Wait -PassThru
    return $p.ExitCode
}

function Read-Json {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Write-Json {
    param($Object, [string]$Path)
    try {
        $Object | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Path -Encoding UTF8
    } catch { Write-Log "Не смог записать $Path : $($_.Exception.Message)" 'ERR' }
}

function Get-State {
    $s = Read-Json $script:StateJson
    if (-not $s) { $s = [pscustomobject]@{} }
    return $s
}

function Format-Ms {
    param([int]$Ms)
    if ($Ms -lt 0) { return '  -  ' }
    return ("{0,4} мс" -f $Ms)
}

# ------------------------------------------------------------- процессы
function Get-WinwsProcess {
    return @(Get-Process -Name 'winws2' -ErrorAction SilentlyContinue)
}

function Test-WinwsRunning {
    return ((Get-WinwsProcess).Count -gt 0)
}

function Stop-WinwsProcess {
    param([switch]$Quiet)
    $procs = Get-WinwsProcess
    if ($procs.Count -eq 0) {
        if (-not $Quiet) { Write-Info 'winws2 не запущен' }
        return $true
    }
    foreach ($p in $procs) {
        try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { }
    }
    # ждём, пока процесс реально завершится, иначе WinDivert остаётся занятым
    for ($i = 0; $i -lt 20; $i++) {
        Start-Sleep -Milliseconds 150
        if (-not (Test-WinwsRunning)) { break }
    }
    $left = Get-WinwsProcess
    if ($left.Count -gt 0) {
        foreach ($p in $left) { try { & taskkill.exe /F /PID $p.Id 2>$null | Out-Null } catch { } }
        Start-Sleep -Milliseconds 500
        $left = Get-WinwsProcess
    }
    if (-not $Quiet) {
        if ($left.Count -eq 0) { Write-Ok 'Обход остановлен' } else { Write-Err 'Не удалось остановить winws2' }
    }
    Write-Log 'winws2 остановлен'
    return ($left.Count -eq 0)
}

function Start-WinwsConfig {
    <# Запускает winws2 с конфигом. Возвращает $true если процесс жив. #>
    param([string]$ConfigPath, [switch]$DebugLog)
    if (-not (Test-Path -LiteralPath $ConfigPath)) { Write-Err "Нет файла конфигурации: $ConfigPath"; return $false }
    if (Test-WinwsRunning) { Stop-WinwsProcess -Quiet | Out-Null }

    $script:LastWinwsError = ''
    $argLine = '@"' + $ConfigPath + '"'
    $errFile = Join-Path $script:LogsDir 'winws-stderr.txt'
    $outFile = Join-Path $script:LogsDir 'winws-stdout.txt'
    try {
        # Вывод направляем в файлы, а не в пайп: иначе переполнение буфера
        # подвешивает winws2 посреди работы.
        $p = Start-Process -FilePath $script:WinwsExe -ArgumentList $argLine `
            -WorkingDirectory $script:Root -PassThru -WindowStyle Hidden `
            -RedirectStandardError $errFile -RedirectStandardOutput $outFile -ErrorAction Stop
        Start-Sleep -Milliseconds 1300
        if ($p.HasExited) {
            $err = ''
            try { $err = [IO.File]::ReadAllText($errFile) } catch { }
            try { $err += ' ' + [IO.File]::ReadAllText($outFile) } catch { }
            $err = ($err -replace '\s+', ' ').Trim()
            $script:LastWinwsError = $err
            Write-Log "winws2 завершился с кодом $($p.ExitCode): $err" 'ERR'
            return $false
        }
        Write-Log "winws2 запущен, PID $($p.Id), конфиг $ConfigPath"
        return $true
    } catch {
        $script:LastWinwsError = $_.Exception.Message
        Write-Err "Не удалось запустить winws2: $($_.Exception.Message)"
        Write-Log "Start-WinwsConfig: $($_.Exception.Message)" 'ERR'
        return $false
    }
}

function Get-VpnTunAdapters {
    <# Активные туннели с реальным маршрутом по умолчанию (а не Radmin с метрикой 9000+). #>
    $res = @()
    $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue |
        Where-Object { $_.NextHop -ne '0.0.0.0' -and $_.RouteMetric -lt 500 })
    foreach ($r in $routes) {
        $a = Get-NetAdapter -InterfaceIndex $r.ifIndex -ErrorAction SilentlyContinue
        if (-not $a) { continue }
        if ($a.Status -ne 'Up') { continue }
        if ($a.InterfaceDescription -match 'TAP|TUN|WireGuard|sing-tun|Wintun|VPN|happ' -or $a.Name -match 'tun|vpn|wg') {
            if (-not ($res | Where-Object { $_.ifIndex -eq $a.ifIndex })) { $res += $a }
        }
    }
    return $res
}

function Get-WinwsStartError {
    <# Пробует запустить конфиг и возвращает текст ошибки (для диагностики). #>
    param([string]$ConfigPath)
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:WinwsExe
        $psi.Arguments = '@"' + $ConfigPath + '"'
        $psi.WorkingDirectory = $script:Root
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardOutput = $true
        $p = [Diagnostics.Process]::Start($psi)
        if (-not $p.WaitForExit(4000)) { try { $p.Kill() } catch { }; return '(процесс не завершился за 4с - вероятно, конфиг рабочий)' }
        $err = $p.StandardError.ReadToEnd()
        $out = $p.StandardOutput.ReadToEnd()
        return ("exit=$($p.ExitCode) out=$out err=$err")
    } catch { return "exception: $($_.Exception.Message)" }
}

# --------------------------------------------------------------- служба
function Get-ServiceState {
    $s = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    if (-not $s) { return 'not-installed' }
    return [string]$s.Status
}

function Test-DriverLeftover {
    <# Проверяет зависшую службу драйвера WinDivert #>
    $d = Get-Service -Name 'WinDivert','WinDivert14','WinDivert2' -ErrorAction SilentlyContinue
    return @($d | Where-Object { $_.Status -eq 'Running' })
}

function Install-ZapretService {
    param([string]$ConfigPath)
    if (-not (Test-Admin)) { Write-Err 'Нужны права администратора'; return $false }
    Uninstall-ZapretService -Quiet
    # два winws2 одновременно делят WinDivert - служба не поднимется
    if (Test-WinwsRunning) { Stop-WinwsProcess -Quiet | Out-Null; Start-Sleep -Milliseconds 500 }
    $bin = '"' + $script:WinwsExe + '" @"' + $ConfigPath + '"'
    Write-Step "Создаю службу $($script:ServiceName)…"
    $ok = $false
    try {
        New-Service -Name $script:ServiceName -BinaryPathName $bin -DisplayName 'Zapret X (обход DPI)' -Description 'Обход DPI для YouTube, Discord и Telegram (Zapret X / winws2)' -StartupType Automatic -ErrorAction Stop | Out-Null
        $ok = $true
        Write-Log "New-Service OK: $bin"
    } catch {
        Write-Log "New-Service не сработал: $($_.Exception.Message), пробую sc.exe" 'WARN'
        $cmdLine = 'sc.exe create ' + $script:ServiceName + ' binPath= "\"' + $script:WinwsExe + '\" @\"' + $ConfigPath + '\"" start= auto DisplayName= "Zapret X (обход DPI)"'
        $out = & cmd.exe /c $cmdLine 2>&1
        Write-Log "sc create: $out"
        Start-Sleep -Milliseconds 400
        $ok = ((Get-ServiceState) -ne 'not-installed')
    }
    if (-not $ok -and (Get-ServiceState) -eq 'not-installed') {
        Write-Err 'Служба не создалась'
        return $false
    }
    & sc.exe description $script:ServiceName 'Обход DPI для YouTube, Discord и Telegram (Zapret X / winws2)' 2>&1 | Out-Null
    & sc.exe failure   $script:ServiceName reset= 86400 actions= restart/5000/restart/5000/restart/5000 2>&1 | Out-Null
    $cfg = Get-Content -LiteralPath $ConfigPath -Raw -ErrorAction SilentlyContinue
    $strat = 'unknown'
    if ($cfg -match '--comment=(\S+)') { $strat = $Matches[1] }
    try { & reg.exe add "HKLM\SYSTEM\CurrentControlSet\Services\$($script:ServiceName)" /v ZapretXStrategy /t REG_SZ /d $strat /f 2>&1 | Out-Null } catch { }
    Write-Ok "Служба установлена (стратегия: $strat)"
    return $true
}

function Uninstall-ZapretService {
    param([switch]$Quiet)
    if (-not (Test-Admin)) { if (-not $Quiet) { Write-Err 'Нужны права администратора' }; return $false }
    if ((Get-ServiceState) -eq 'not-installed') {
        if (-not $Quiet) { Write-Info 'Служба не установлена' }
        return $true
    }
    & sc.exe stop   $script:ServiceName 2>&1 | Out-Null
    Start-Sleep -Milliseconds 700
    & sc.exe delete $script:ServiceName 2>&1 | Out-Null
    Start-Sleep -Milliseconds 500
    if ((Get-ServiceState) -eq 'not-installed') {
        if (-not $Quiet) { Write-Ok 'Служба удалена' }
        Write-Log 'Служба удалена'
        return $true
    }
    if (-not $Quiet) { Write-Err 'Не удалось удалить службу (возможно, нужно перезагрузиться)' }
    return $false
}

function Start-ZapretService {
    $out = & sc.exe start $script:ServiceName 2>&1
    Write-Log "sc start: $out"
    for ($i = 0; $i -lt 6; $i++) {
        Start-Sleep -Milliseconds 700
        if ((Get-ServiceState) -eq 'Running') { return $true }
        if (Test-WinwsRunning) { return $true }
    }
    return $false
}

function Stop-ZapretService {
    & sc.exe stop $script:ServiceName 2>&1 | Out-Null
    Write-Log 'Служба остановлена'
    Start-Sleep -Seconds 1
    return ((Get-ServiceState) -ne 'Running')
}

# ------------------------------------------------------ сетевые утилиты
function Test-TcpPort {
    param([string]$TargetHost, [int]$Port, [int]$TimeoutMs = 1500)
    $c = New-Object Net.Sockets.TcpClient
    try {
        $iar = $c.BeginConnect($TargetHost, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $c.EndConnect($iar)
        return $c.Connected
    } catch { return $false } finally { $c.Close() }
}

function Get-ListeningPorts {
    param([int]$ProcessId)
    $r = @()
    try {
        $r = @(Get-NetTCPConnection -State Listen -OwningProcess $ProcessId -ErrorAction Stop | Select-Object -ExpandProperty LocalPort -Unique)
    } catch { }
    return $r
}
