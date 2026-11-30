# =====================================================================
#  Zapret X - DNS over HTTPS (помогает YouTube и Cloudflare)
# =====================================================================

$script:DohCandidates = @(
    [pscustomobject]@{ Name='Google';     Ip='8.8.8.8'; Alt='8.8.4.4'; Template='https://dns.google/dns-query';            Query='https://dns.google/resolve' }
    [pscustomobject]@{ Name='Cloudflare'; Ip='1.1.1.1'; Alt='1.0.0.1'; Template='https://cloudflare-dns.com/dns-query';     Query='https://cloudflare-dns.com/dns-query' }
)

function Get-PhysicalAdapterIndex {
    $cfg = Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object {
        $_.IPv4DefaultGateway -ne $null -and $_.InterfaceAlias -notmatch 'tun|vpn|TAP|sing|happ|radmin'
    }
    if (-not $cfg) { return 0 }
    return [int]($cfg | Select-Object -First 1).InterfaceIndex
}

function Test-DohResolver {
    param([string]$QueryUrl, [string]$Name = 'www.youtube.com', [int]$TimeoutSec = 6)
    try {
        $u = $QueryUrl + '?name=' + $Name + '&type=A'
        $r = Invoke-WebRequest -Uri $u -Headers @{ 'Accept' = 'application/dns-json' } -TimeoutSec $TimeoutSec -UseBasicParsing
        $j = $r.Content | ConvertFrom-Json
        if ($j.Answer) {
            $ips = @($j.Answer | Where-Object { $_.type -eq 1 } | ForEach-Object { $_.data })
            if ($ips.Count -gt 0) { return $ips }
        }
    } catch { }
    return $null
}

function Get-BestDoh {
    param([int]$Attempts = 2, [int]$PauseMs = 1500)
    for ($a = 1; $a -le $Attempts; $a++) {
        $best = $null
        foreach ($c in $script:DohCandidates) {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $ips = Test-DohResolver -QueryUrl $c.Query
            $sw.Stop()
            if ($ips) {
                $cand = [pscustomobject]@{ Candidate = $c; Ms = [int]$sw.ElapsedMilliseconds; Ips = $ips }
                if (-not $best -or $cand.Ms -lt $best.Ms) { $best = $cand }
            }
        }
        if ($best) { return $best }
        if ($a -lt $Attempts) { Start-Sleep -Milliseconds $PauseMs }
    }
    return $null
}

function Get-DnsBackupPath { return (Join-Path $script:ConfDir 'dns-backup.json') }

function Backup-DnsSettings {
    $idx = Get-PhysicalAdapterIndex
    if ($idx -eq 0) { return $null }
    $prev = (Get-DnsClientServerAddress -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses
    $obj = [pscustomobject]@{ InterfaceIndex = $idx; ServerAddresses = @($prev); SavedAt = (Get-Date).ToString('s') }
    Write-Json $obj (Get-DnsBackupPath)
    return $obj
}

function Restore-DnsSettings {
    $b = Read-Json (Get-DnsBackupPath)
    if (-not $b) { Write-Warn 'Нет сохранённого бэкапа DNS - ставлю автоматический (DHCP)'; $b = [pscustomobject]@{ InterfaceIndex = (Get-PhysicalAdapterIndex); ServerAddresses = @() } }
    if ($b.InterfaceIndex -eq 0) { Write-Err 'Не нашёл сетевой адаптер'; return $false }
    try {
        if (@($b.ServerAddresses).Count -eq 0) {
            Set-DnsClientServerAddress -InterfaceIndex $b.InterfaceIndex -ResetServerAddresses -ErrorAction Stop
            Write-Ok 'DNS возвращён на автоматический (от роутера / провайдера)'
        } else {
            Set-DnsClientServerAddress -InterfaceIndex $b.InterfaceIndex -ServerAddresses @($b.ServerAddresses) -ErrorAction Stop
            Write-Ok ('DNS возвращён: ' + (@($b.ServerAddresses) -join ', '))
        }
        Clear-DnsClientCache -ErrorAction SilentlyContinue
        return $true
    } catch {
        Write-Err "Не удалось вернуть DNS: $($_.Exception.Message)"
        return $false
    }
}

function Enable-Doh {
    if (-not (Test-Admin)) { Write-Err 'Нужны права администратора'; return $false }
    Write-Step 'Ищу рабочий DoH-резолвер…'
    $best = Get-BestDoh
    if (-not $best) {
        Write-Err 'Ни Google DoH, ни Cloudflare DoH не отвечают - включать нечего'
        Write-Info 'Скорее всего, они тоже заблокированы. Тогда лучше VPN или Zapret на DNS-домены.'
        return $false
    }
    Write-Ok ("Работает {0} ({1} мс)" -f $best.Candidate.Name, $best.Ms)

    $idx = Get-PhysicalAdapterIndex
    if ($idx -eq 0) { Write-Err 'Не нашёл физический адаптер с интернетом'; return $false }
    Backup-DnsSettings | Out-Null

    $c = $best.Candidate
    Write-Step ("Включаю {0} DoH на адаптере #{1}…" -f $c.Name, $idx)
    & netsh dns delete encryption server=$($c.Ip) 2>$null | Out-Null
    $out1 = & netsh dns add encryption server=$($c.Ip) dohtemplate=$($c.Template) autoupgrade=yes udpfallback=yes 2>&1
    if ($c.Alt) { & netsh dns add encryption server=$($c.Alt) dohtemplate=$($c.Template) autoupgrade=yes udpfallback=yes 2>$null | Out-Null }
    try {
        $addrs = @($c.Ip)
        if ($c.Alt) { $addrs += $c.Alt }
        Set-DnsClientServerAddress -InterfaceIndex $idx -ServerAddresses $addrs -ErrorAction Stop
    } catch {
        Write-Err "Не удалось прописать DNS: $($_.Exception.Message)"
        return $false
    }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 800

    $chk = Resolve-ProbeHost 'www.youtube.com' -TimeoutMs 3000
    if (-not $chk) {
        Write-Warn 'DNS не разрешает имена - откатываю назад'
        Restore-DnsSettings | Out-Null
        return $false
    }
    Write-Ok "DNS работает, www.youtube.com -> $chk"
    $gv = Resolve-ProbeHost 'rr1---sn-gvnuxaxjvh-o8ge.googlevideo.com'
    if ($gv) {
        if (Get-RuCacheHint $gv) { Write-Warn "googlevideo всё ещё отдаёт российский кэш: $gv" }
        else { Write-Ok "googlevideo -> $gv" }
    }
    $st = Get-State
    $st | Add-Member -NotePropertyName DohEnabled -NotePropertyValue $true -Force
    $st | Add-Member -NotePropertyName DohProvider -NotePropertyValue $c.Name -Force
    Write-Json $st $script:StateJson
    return $true
}

function Disable-Doh {
    if (-not (Test-Admin)) { Write-Err 'Нужны права администратора'; return $false }
    $r = Restore-DnsSettings
    $st = Get-State
    $st | Add-Member -NotePropertyName DohEnabled -NotePropertyValue $false -Force
    Write-Json $st $script:StateJson
    return $r
}

function Get-DohActiveInfo {
    <# Реально ли DoH применяется к DNS-серверам физического адаптера. #>
    $idx = Get-PhysicalAdapterIndex
    $srv = @()
    if ($idx -gt 0) {
        $srv = @((Get-DnsClientServerAddress -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses | Where-Object { $_ })
    }
    $map = @{}
    try {
        foreach ($d in (Get-DnsClientDohServerAddress -ErrorAction Stop)) { $map[[string]$d.ServerAddress] = $d }
    } catch { }
    $active = @()
    foreach ($s in $srv) { if ($map.ContainsKey([string]$s)) { $active += [string]$s } }
    return [pscustomobject]@{ InterfaceIndex = $idx; Servers = $srv; Active = $active }
}

function Show-DnsStatus {
    Write-Banner 'DNS / СЕРВЕРЫ YOUTUBE'
    $info = Get-DohActiveInfo
    Write-Info ("Адаптер: #{0}   DNS: {1}" -f $info.InterfaceIndex, $(if ($info.Servers.Count) { $info.Servers -join ', ' } else { 'автоматически (DHCP)' }))
    if ($info.Active.Count -gt 0) { Write-Ok ('DoH включён для: ' + ($info.Active -join ', ')) }
    else { Write-Warn 'DoH не настроен (имена идут обычным DNS - провайдер может подменять)' }

    Write-Step 'Проверяю резолверы DoH…'
    $best = Get-BestDoh
    if ($best) { Write-Ok ("Доступен {0} DoH ({1} мс)" -f $best.Candidate.Name, $best.Ms) }
    else { Write-Warn 'DoH-резолверы недоступны' }

    Write-Step 'Смотрю, откуда грузится видео…'
    $gv = Resolve-ProbeHost 'rr1---sn-gvnuxaxjvh-o8ge.googlevideo.com'
    if ($gv) {
        if (Get-RuCacheHint $gv) { Write-Warn "$gv - похоже на российский кэш Google (видео может тормозить)" }
        else { Write-Ok $gv }
    } else { Write-Warn 'не разрешается' }

    $bad = Test-DnsBlockedHosts -Names @('www.youtube.com', 'youtube.com')
    if ($bad.Count -gt 0) { Write-Warn ('DNS не находит: ' + ($bad -join ', ')) }
    else { Write-Ok 'youtube.com и www.youtube.com разрешаются' }
}
