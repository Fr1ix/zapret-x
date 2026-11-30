# =====================================================================
#  Zapret X - связка с Happ (VPN) для случаев, которые обход DPI не лечит
#  (блокировка по IP: видео YouTube с отдельных узлов).
# =====================================================================

$script:HappService = 'HappService'

function Get-HappInstallDir {
    <# Каталог Happ берём из самой службы, без жёстких путей. #>
    $svc = Get-CimInstance Win32_Service -Filter ("Name='" + $script:HappService + "'") -ErrorAction SilentlyContinue
    if (-not $svc -or -not $svc.PathName) { return $null }
    $p = $svc.PathName.Trim('"')
    if (Test-Path -LiteralPath $p) { return (Split-Path -Parent $p) }
    return $null
}

function Get-HappInfo {
    $svc = Get-Service -Name $script:HappService -ErrorAction SilentlyContinue
    $tun = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'happ' -and $_.Status -eq 'Up' }
    $gui = Get-Process -Name 'Happ' -ErrorAction SilentlyContinue
    return [pscustomobject]@{
        Installed = [bool]$svc
        Service   = if ($svc) { $svc.Status.ToString() } else { 'нет службы' }
        Tunnel    = if ($tun) { 'поднят' } else { 'не поднят' }
        Gui       = [bool]$gui
        Dir       = (Get-HappInstallDir)
    }
}

function Open-Happ {
    <# Запускает службу и открывает приложение. Подключение - кнопкой в окне. #>
    $info = Get-HappInfo
    if (-not $info.Installed) { Write-Err 'Happ не установлен'; return $false }
    if ($info.Service -ne 'Running') {
        Write-Step 'Запускаю службу Happ…'
        try { Start-Service -Name $script:HappService -ErrorAction Stop; Write-Ok 'Служба запущена' }
        catch { Write-Err ("Не удалось запустить службу: " + $_.Exception.Message) }
    }
    $exe = if ($info.Dir) { Join-Path $info.Dir 'Happ.exe' } else { $null }
    if ($exe -and (Test-Path -LiteralPath $exe)) {
        if (-not (Get-Process -Name 'Happ' -ErrorAction SilentlyContinue)) {
            Start-Process -FilePath $exe | Out-Null
            Write-Ok 'Приложение Happ открыто'
        } else { Write-Info 'Happ уже открыт' }
        Write-Warn 'Нажми Connect в окне Happ - туннель поднимается только оттуда'
    } else {
        Write-Err 'Не нашёл Happ.exe рядом со службой'
    }
    return $true
}

function Stop-Happ {
    $info = Get-HappInfo
    if (-not $info.Installed) { Write-Err 'Happ не установлен'; return }
    try { Stop-Service -Name $script:HappService -Force -ErrorAction Stop; Write-Ok 'Служба Happ остановлена' }
    catch { Write-Err ("Не удалось остановить: " + $_.Exception.Message) }
    Get-Process -Name 'Happ' -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Milliseconds 700
    $now = Get-HappInfo
    Write-Info ("Служба: " + $now.Service + ", туннель: " + $now.Tunnel)
}

function Show-HappStatus {
    $i = Get-HappInfo
    Write-Banner 'HAPP (VPN)'
    if (-not $i.Installed) { Write-Warn 'Happ не установлен'; return }
    Write-Info ("Каталог: " + $i.Dir)
    Write-Info ("Служба:  " + $i.Service)
    if ($i.Tunnel -eq 'поднят') { Write-Ok 'Туннель поднят - трафик идёт через VPN' }
    else { Write-Warn 'Туннель не поднят - нужен Connect в приложении' }
    Write-Info ("Приложение открыто: " + $(if ($i.Gui) { 'да' } else { 'нет' }))
    if ($i.Tunnel -ne 'поднят') { Write-Info 'Открыть: zapret.cmd happ open' }
}
