// ZAPRET X: видео YouTube идёт через локальный прокси, который
// направляет соединения на рабочий кэш-узел провайдера.
// Остальной трафик - напрямую.
function FindProxyForURL(url, host) {
    if (host === "googlevideo.com" || shExpMatch(host, "*.googlevideo.com")) {
        return "PROXY 127.0.0.1:8843; DIRECT";
    }
    return "DIRECT";
}