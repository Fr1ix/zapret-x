# =====================================================================
#  Zapret X - каталог стратегий обхода
#  Одна стратегия = один набор правил для winws2 (профиль на каждый сервис)
# =====================================================================

# Блобы (fake-пакеты). Имя -> файл в папке fake\
$script:BlobMap = [ordered]@{
    'tls_google'    = 'tls_clienthello_www_google_com.bin'
    'tls_4pda'      = 'tls_clienthello_4pda_to.bin'
    'tls_iana'      = 'tls_clienthello_iana_org.bin'
    'tls_iana_big'  = 'tls_clienthello_iana_org_bigsize.bin'
    'tls_vk'        = 'tls_clienthello_vk_com.bin'
    'tls_gosuslugi' = 'tls_clienthello_gosuslugi_ru.bin'
    'tls_sber'      = 'tls_clienthello_sberbank_ru.bin'
    'tls_rutracker' = 'tls_clienthello_rutracker_org_kyber.bin'
    'tls_google_srv'= 'tls_serverhello_google_com_tls13.bin'
    'quic_google'   = 'quic_initial_www_google_com.bin'
    'quic_gv'       = 'quic_initial_rr2---sn-gvnuxaxjvh-o8ge_googlevideo_com.bin'
    'quic_gv2'      = 'quic_initial_rr1---sn-xguxaxjvh-n8me_googlevideo_com_kyber_1.bin'
    'quic_vk'       = 'quic_initial_vk_com.bin'
    'ACTIVE_DISCORD'= 'ACTIVE_DISCORD_UDP.bin'
    'ACTIVE_GAME'   = 'ACTIVE_GAME_UDP.bin'
    'stun'          = 'stun.bin'
    'stun2'         = 'stun2.bin'
    'discord_ip'    = 'discord-ip-discovery-with-port.bin'
    'zero256'       = 'zero_256.bin'
    'zero512'       = 'zero_512.bin'
    'zero1024'      = 'zero_1024.bin'
}

function Get-BlobArgs {
    $res = @()
    foreach ($k in $script:BlobMap.Keys) {
        $f = Join-Path $script:FakeDir $script:BlobMap[$k]
        if (Test-Path -LiteralPath $f) { $res += ('--blob=' + $k + ':@' + $f) }
    }
    return $res
}

function New-Strategy {
    param(
        [string]   $Id,
        [string]   $Title,
        [string]   $Tag,
        [string[]] $Tcp,
        [string[]] $YtTcp = $null,
        [string[]] $Quic,
        [string[]] $Voice,
        [string]   $Note = ''
    )
    $ytTcpFinal = $Tcp
    if ($YtTcp) { $ytTcpFinal = $YtTcp }
    return [pscustomobject]@{
        Id     = $Id
        Title  = $Title
        Tag    = $Tag
        Tcp    = $Tcp
        YtTcp  = $ytTcpFinal
        Quic   = $Quic
        Voice  = $Voice
        Note   = $Note
    }
}

function Get-Strategies {
    $quicFake = @('fake:blob=quic_google:repeats=6')
    $quicAlt  = @('fake:blob=quic_gv:repeats=4', 'udplen:increment=32:min=1200:max=1300')
    $voice    = @('fake:blob=ACTIVE_DISCORD:repeats=6')

    $list = New-Object System.Collections.ArrayList

    # 1 ------------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'base' -Tag 'base' `
        -Title 'Классика: multisplit 681 (Google TLS)' `
        -Note 'Самый распространённый рабочий вариант последних лет' `
        -Tcp  @('multisplit:pos=1:seqovl=681:seqovl_pattern=tls_google') `
        -YtTcp @('multisplit:pos=1:seqovl=681:seqovl_pattern=tls_google:ip_id=zero') `
        -Quic $quicFake -Voice $voice))

    # 2 ------------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'base568' -Tag 'base' `
        -Title 'Классика 2: multisplit 568 (4PDA TLS)' `
        -Note 'Другой размер перекрытия и другой фейк-пакет' `
        -Tcp  @('multisplit:pos=1:seqovl=568:seqovl_pattern=tls_4pda') `
        -Quic $quicFake -Voice $voice))

    # 3 ------------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'alt' -Tag 'alt' `
        -Title 'ALT: фейки 4PDA+STUN и перестановка (disorder)' `
        -Note 'Классический ALT-профиль: fake за пределами окна + multidisorder' `
        -Tcp  @('fake:blob=tls_4pda:tcp_seq=-10000:tcp_ack=-66000:repeats=3',
                'fake:blob=stun2:tcp_seq=-10000:tcp_ack=-66000:repeats=2',
                'multidisorder:pos=1,midsld') `
        -Quic $quicAlt -Voice $voice))

    # 4 ------------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'alt2' -Tag 'alt' `
        -Title 'ALT 2: фейк Сбера + перестановка' `
        -Note 'Если провайдер режет первые байты ClientHello' `
        -Tcp  @('fake:blob=tls_sber:tcp_seq=-10000:tcp_ack=-66000:repeats=6',
                'multidisorder:pos=1,midsld') `
        -Quic $quicAlt -Voice $voice))

    # 5 ------------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'fake_seq' -Tag 'fake' `
        -Title 'FAKE: ClientHello за пределами окна' `
        -Note 'Фейк уходит далеко за окно получателя - сервер его игнорирует' `
        -Tcp  @('fake:blob=tls_google:tcp_seq=-66000:tcp_ack=-66000:repeats=6') `
        -Quic $quicFake -Voice $voice))

    # 6 ------------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'fake_ttl' -Tag 'fake' `
        -Title 'FAKE TTL: фейк умирает на первом хопе' `
        -Note 'DPI видит фейк, сервер - нет. Очень мягкий метод' `
        -Tcp  @('fake:blob=tls_4pda:ip_ttl=1:repeats=6') `
        -Quic $quicFake -Voice $voice))

    # 7 ------------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'fake_vk' -Tag 'fake' `
        -Title 'FAKE VK: фейк вне окна + разделение' `
        -Note 'Другой фейк-пакет, иногда проходит там, где не проходит Google' `
        -Tcp  @('fake:blob=tls_vk:tcp_seq=-10000:tcp_ack=-66000:repeats=4', 'multisplit:pos=1:seqovl=1') `
        -Quic $quicAlt -Voice $voice))

    # 8 ------------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'disorder' -Tag 'split' `
        -Title 'DISORDER: перестановка сегментов без фейков' `
        -Note 'Только multidisorder: минимум вмешательства, помогает от простого DPI' `
        -Tcp  @('multidisorder:pos=1,midsld') `
        -Quic $quicFake -Voice $voice))

    # 9 ------------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'disorder2' -Tag 'split' `
        -Title 'DISORDER 2: перестановка по имени хоста' `
        -Note 'Режем по границе имени хоста, а не по середине' `
        -Tcp  @('multidisorder:pos=host,midsld') `
        -Quic $quicFake -Voice $voice))

    # 10 -----------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'msplit_host' -Tag 'split' `
        -Title 'MULTISPLIT: разрез по имени хоста' `
        -Note 'Три части: до имени, имя, после имени' `
        -Tcp  @('multisplit:pos=host,midsld:seqovl=1') `
        -Quic $quicFake -Voice $voice))

    # 11 -----------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'msplit_small' -Tag 'split' `
        -Title 'MULTISPLIT: минимальное перекрытие' `
        -Note 'Перекрытие 12 байт - почти не влияет на скорость' `
        -Tcp  @('multisplit:pos=1:seqovl=12') `
        -Quic $quicFake -Voice $voice))

    # 12 -----------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'tcpseg' -Tag 'split' `
        -Title 'TCPSEG: ручная нарезка по SNI' `
        -Tcp  @('tcpseg:pos=1,midsld') `
        -Quic $quicFake -Voice $voice))

    # 13 -----------------------------------------------------------
    [void]$list.Add((New-Strategy -Id 'combo' -Tag 'fake' `
        -Title 'COMBO: фейк вне окна + разделение' `
        -Note 'Комбинация fake и multisplit для упрямого DPI' `
        -Tcp  @('fake:blob=tls_iana_big:tcp_seq=-10000:tcp_ack=-66000:repeats=3',
                'multisplit:pos=1:seqovl=1') `
        -Quic $quicAlt -Voice $voice))

    return $list
}


function Get-StrategyById {
    param([string]$Id)
    foreach ($s in (Get-Strategies)) { if ($s.Id -eq $Id) { return $s } }
    return $null
}
