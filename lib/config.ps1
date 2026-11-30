# =====================================================================
#  Zapret X - генератор конфигурации winws2
# =====================================================================

function New-StrategyConfig {
    <#
      Собирает .conf файл для winws2 по выбранной стратегии.
      Один процесс обслуживает все сервисы сразу: у каждого свой профиль.
    #>
    param(
        $Strategy,
        [string]$OutPath = $script:ActiveConf,
        [switch]$DebugLog,
        [switch]$IncludeIpSet
    )

    $L = New-Object System.Collections.Generic.List[string]
    $yt  = Join-Path $script:ListsDir 'list-youtube.txt'
    $dc  = Join-Path $script:ListsDir 'list-discord.txt'
    $tg  = Join-Path $script:ListsDir 'list-telegram.txt'
    $com = Join-Path $script:ListsDir 'list-common.txt'
    $exc = Join-Path $script:ListsDir 'list-exclude.txt'
    $iexc= Join-Path $script:ListsDir 'ipset-exclude.txt'
    $ipTg= Join-Path $script:ListsDir 'ipset-telegram.txt'

    # ------------- переопределение desync ТОЛЬКО для Discord (файл-оверрайд)
    # Нужно потому, что Discord живёт на Cloudflare и агрессивные fake-пакеты
    # рвут длинные ответы (страница грузится, а данные не идут).
    $dcFile  = Join-Path $script:ConfDir 'discord-tls-desync.txt'
    $dcLines = @()
    if (Test-Path -LiteralPath $dcFile) {
        $dcLines = @(Get-Content -LiteralPath $dcFile |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -ne '' -and -not $_.StartsWith('#') })
    }
    if ($dcLines.Count -eq 0) { $dcLines = @($Strategy.Tcp) }

    # ------------- переопределение desync ТОЛЬКО для YouTube (файл-оверрайд)
    $ytFile  = Join-Path $script:ConfDir 'youtube-tls-desync.txt'
    $ytLines = @()
    if (Test-Path -LiteralPath $ytFile) {
        $ytLines = @(Get-Content -LiteralPath $ytFile |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -ne '' -and -not $_.StartsWith('#') })
    }
    if ($ytLines.Count -eq 0) { $ytLines = @($Strategy.YtTcp) }

    # ---------------------------------------------------------- глобально
    $L.Add('--wf-tcp-out=80,443,2053,2083,2087,2096,8443')
    $L.Add('--wf-udp-out=443,3478-3481,19294-19344,50000-50100')
    $L.Add('--chdir=' + $script:Root)
    $L.Add('--comment=' + $Strategy.Id)
    $L.Add('--lua-init=@' + (Join-Path $script:LuaDir 'zapret-lib.lua'))
    $L.Add('--lua-init=@' + (Join-Path $script:LuaDir 'zapret-antidpi.lua'))
    foreach ($b in (Get-BlobArgs)) { $L.Add($b) }
    if ($DebugLog) {
        $L.Add('--debug=@' + (Join-Path $script:LogsDir 'winws-debug.txt'))
    }

    # --------------------------------------------------- шаблон исключений
    $L.Add('--template=ex')
    if (Test-Path -LiteralPath $exc)  { $L.Add('--hostlist-exclude=' + $exc) }
    if (Test-Path -LiteralPath $iexc) { $L.Add('--ipset-exclude='  + $iexc) }
    $L.Add('--new')

    # ------------------------------------------------------- Discord Voice
    $L.Add('--name=Discord_Voice')
    $L.Add('--import=ex')
    $L.Add('--filter-udp=3478-3481,19294-19344,50000-50100')
    $L.Add('--filter-l7=discord,stun')
    $L.Add('--payload=discord_ip_discovery,stun')
    foreach ($d in $Strategy.Voice) { $L.Add('--lua-desync=' + $d) }
    $L.Add('--new')

    # ------------------------------------------------------- Discord Media
    $L.Add('--name=Discord_Media_TLS')
    $L.Add('--import=ex')
    $L.Add('--filter-tcp=2053,2083,2087,2096,8443')
    $L.Add('--hostlist-domains=discord.media')
    $L.Add('--payload=tls_client_hello')
    foreach ($d in $dcLines) { $L.Add('--lua-desync=' + $d) }
    $L.Add('--new')

    # ----------------------------------------------------------- YouTube TLS
    $L.Add('--name=YouTube_TLS')
    $L.Add('--import=ex')
    $L.Add('--filter-tcp=443')
    $L.Add('--hostlist=' + $yt)
    $L.Add('--payload=tls_client_hello')
    foreach ($d in $ytLines) { $L.Add('--lua-desync=' + $d) }
    $L.Add('--new')

    # ----------------------------------------------------------- Discord TLS
    $L.Add('--name=Discord_TLS')
    $L.Add('--import=ex')
    $L.Add('--filter-tcp=443')
    $L.Add('--hostlist=' + $dc)
    $L.Add('--payload=tls_client_hello')
    foreach ($d in $dcLines) { $L.Add('--lua-desync=' + $d) }
    $L.Add('--new')

    # ---------------------------------------------------------- Telegram TLS
    $L.Add('--name=Telegram_TLS')
    $L.Add('--import=ex')
    $L.Add('--filter-tcp=443')
    $L.Add('--hostlist=' + $tg)
    $L.Add('--payload=tls_client_hello')
    foreach ($d in $Strategy.Tcp) { $L.Add('--lua-desync=' + $d) }
    $L.Add('--new')

    # ------------------------------------------------------------- QUIC/UDP
    $L.Add('--name=QUIC_443')
    $L.Add('--import=ex')
    $L.Add('--filter-udp=443')
    foreach ($h in @($yt, $dc, $com)) { if (Test-Path -LiteralPath $h) { $L.Add('--hostlist=' + $h) } }
    $L.Add('--payload=quic_initial')
    foreach ($d in $Strategy.Quic) { $L.Add('--lua-desync=' + $d) }
    $L.Add('--new')

    # ------------------------------------------------------- прочее (остатки)
    $L.Add('--name=Common_TLS')
    $L.Add('--import=ex')
    $L.Add('--filter-tcp=80,443')
    $L.Add('--hostlist=' + $com)
    $L.Add('--payload=tls_client_hello,http_req')
    foreach ($d in $Strategy.Tcp) { $L.Add('--lua-desync=' + $d) }
    $L.Add('--new')

    # ------------------------------------------- Telegram по IP (DC напрямую)
    if ($IncludeIpSet -and (Test-Path -LiteralPath $ipTg)) {
        $L.Add('--name=Telegram_DC_IP')
        $L.Add('--import=ex')
        $L.Add('--filter-tcp=443')
        $L.Add('--ipset=' + $ipTg)
        $L.Add('--payload=tls_client_hello')
        foreach ($d in $Strategy.Tcp) { $L.Add('--lua-desync=' + $d) }
        $L.Add('--new')
    }

    # последний --new не нужен
    if ($L[$L.Count - 1] -eq '--new') { $L.RemoveAt($L.Count - 1) }

    $text = ($L -join "`r`n") + "`r`n"
    $dir = Split-Path -Parent $OutPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($OutPath, $text, (New-Object System.Text.UTF8Encoding($false)))
    Write-Log "Конфиг собран: $OutPath (стратегия $($Strategy.Id))"
    return $L
}

function Test-ConfigValid {
    <# Проверка конфига через --dry-run. Требует прав администратора. #>
    param([string]$ConfigPath)
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:WinwsExe
        $psi.Arguments = '--dry-run @' + $ConfigPath
        $psi.WorkingDirectory = $script:Root
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardOutput = $true
        $p = [Diagnostics.Process]::Start($psi)
        $null = $p.WaitForExit(8000)
        if (-not $p.HasExited) { try { $p.Kill() } catch { }; return [pscustomobject]@{ Ok = $true; Output = 'timeout' } }
        $err = $p.StandardError.ReadToEnd()
        $out = $p.StandardOutput.ReadToEnd()
        $ok = ($p.ExitCode -eq 0)
        return [pscustomobject]@{ Ok = $ok; Output = (($out + ' ' + $err) -replace '\s+', ' ').Trim() }
    } catch {
        return [pscustomobject]@{ Ok = $false; Output = $_.Exception.Message }
    }
}
