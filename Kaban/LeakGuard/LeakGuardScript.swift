import Foundation

/// Защита от утечек мимо прокси: подсказки соединений (dns-prefetch и другие; см. и `LocalNetGuard.hintRule`),
/// WebTransport (и в воркерах), WebAuthn (Related Origin Requests), WebRTC.
/// Код — в `ShieldScript.core`; здесь только настройки. Объекты WebRTC и ключей доступа не удаляются
/// (у Safari они есть всегда), а обезвреживаются: WebRTC не собирает адреса, запрос ключа «отменён пользователем».
enum LeakGuardScript {
    static func json(_ s: LeakSettings) -> String {
        "{\"dns\":\(s.stripDNSPrefetch),\"wt\":\(s.blockWebTransport),\"wa\":\(s.blockWebAuthn),\"rtc\":\(s.blockWebRTC)}"
    }
}
