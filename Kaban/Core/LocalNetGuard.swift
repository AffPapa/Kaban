import Foundation
import WebKit

/// Запрет для профилей с прокси: обычный сайт не ходит на адреса этого Mac и домашней сети.
/// Зачем: такие адреса WebKit открывает мимо прокси всегда. Сайт перебирает порты этого Mac и получает одинаковый
/// «слепок» у всех профилей (профили связываются между собой), а заодно достаёт до роутера и местных служб.
/// Как: правило блокировщика содержимого (`WKContentRuleList`). Оно не зависит от блокировщика рекламы и его выключателей.
/// Правило не действует, когда сама верхняя страница местная: человек, открывший адрес роутера или своего сервера,
/// работает с ним как обычно. Переход всей вкладки на местный адрес (ссылка, вход через программу на этом Mac)
/// тоже не закрыт — закрыто то, что сайт делает сам внутри своей страницы: картинки, запросы, фреймы, сокеты.
/// Здесь же — подсказки «заранее узнать имя сервера» для macOS до 27.2 (`hintRule`).
@MainActor
final class LocalNetGuard: RuleList {
    static let shared = LocalNetGuard()

    static let identifierPrefix = "kaban-localnet-"
    static let identifier = RuleList.name(identifierPrefix, of: rulesJSON())
    private init() { super.init(prefix: Self.identifierPrefix, identifier: Self.identifier, json: { LocalNetGuard.rulesJSON() }) }

    /// Начало адреса до имени сайта: схема и необязательные «логин:пароль@».
    private nonisolated static let head = "^[^:]+://([^/]*@)?"

    /// Имена и адреса этого Mac и местной сети (в записи правил Safari: без «|» и «{n}»).
    nonisolated static let hostPatterns: [String] = {
        let n = "[0-9]+"
        return [
            "127\\.\(n)\\.\(n)\\.\(n)",                    // этот Mac
            "0\\.0\\.0\\.0",
            "10\\.\(n)\\.\(n)\\.\(n)",                     // домашние и рабочие сети
            "172\\.1[6-9]\\.\(n)\\.\(n)", "172\\.2[0-9]\\.\(n)\\.\(n)", "172\\.3[01]\\.\(n)\\.\(n)",
            "192\\.168\\.\(n)\\.\(n)",
            "169\\.254\\.\(n)\\.\(n)",                     // адреса без настройки
            "localhost\\.?", "[^/:@]+\\.localhost\\.?",
            "[^/:@]+\\.local\\.?",                        // имена Bonjour
            "\\[::1\\]", "\\[::\\]", "\\[::ffff:[^/]*\\]", // IPv6: этот Mac и запись адреса IPv4
            "\\[fe[89ab][0-9a-f]:[^/]*\\]",                // IPv6: соседи по сети
            "\\[f[cd][0-9a-f]*:[^/]*\\]",                  // IPv6: местные сети
        ]
    }()

    /// До macOS 27.2 WebKit узнаёт имя из `<link rel=dns-prefetch>` и заголовка `Link` мимо прокси (ошибка движка, замер —
    /// записка EE5). С macOS 15.4 он сначала спрашивает правила, и вид запроса там «ping»; раньше остаётся только скрипт.
    /// Тем же видом идёт `sendBeacon`, поэтому правило берёт лишь адреса без пути: подсказки пишут так, а отчёты — нет.
    static let hintRule: [String: Any] = [
        "trigger": ["url-filter": "^[^:]+://[^/]+/?$", "resource-type": ["ping"]], "action": ["type": "block"],
    ]

    /// Движок сам не пускает эти подсказки мимо прокси; `preconnect` идёт через прокси и только ускоряет страницу.
    nonisolated static let engineClosesHints = ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0))

    static func rulesJSON(engineClosesHints: Bool = engineClosesHints) -> String {
        let urls = hostPatterns.map { head + $0 + "[:/]" }
        var rules: [[String: Any]] = urls.map {
            ["trigger": ["url-filter": $0, "unless-top-url": urls], "action": ["type": "block"]]
        }
        if !engineClosesHints { rules.append(hintRule) }
        let data = try! JSONSerialization.data(withJSONObject: rules)
        return String(data: data, encoding: .utf8)!
    }

    // MARK: Тот же список — для запросов самой программы (значок сайта)

    /// Те же правила, собранные для проверки одного адреса в коде.
    private nonisolated static let localRules: [NSRegularExpression] = hostPatterns.compactMap {
        try? NSRegularExpression(pattern: head + $0 + "[:/]", options: [.caseInsensitive])
    }

    /// Имя сайта в том виде, в каком его сравнивает движок страниц: строчными буквами, адрес IPv4 — четырьмя числами
    /// через точку (системный разбор понимает и «2130706433», и «0x7f.1», и «127.1» — всё это 127.0.0.1),
    /// адрес IPv6 — в скобках, коротко, без имени сетевой карты.
    nonisolated static func canonicalHost(_ raw: String) -> String {
        var host = (raw.removingPercentEncoding ?? raw).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.contains(":") {
            let bare = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? host
            var v6 = in6_addr()
            guard inet_pton(AF_INET6, bare, &v6) == 1 else { return "[\(bare)]" }
            var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &v6, &text, socklen_t(text.count)) != nil else { return "[\(bare)]" }
            let bytes = text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            return "[\(String(decoding: bytes, as: UTF8.self))]"
        }
        var v4 = in_addr()
        // «127.0.0.1.» с точкой в конце — тот же адрес.
        if inet_aton(host.hasSuffix(".") ? String(host.dropLast()) : host, &v4) == 1 {
            let n = UInt32(bigEndian: v4.s_addr)
            return "\(n >> 24).\((n >> 16) & 0xFF).\((n >> 8) & 0xFF).\(n & 0xFF)"
        }
        return host
    }

    /// Имя или адрес этого Mac или местной сети — по тому же списку `hostPatterns`.
    nonisolated static func isLocal(host: String) -> Bool {
        let text = "http://" + canonicalHost(host) + "/"
        let range = NSRange(text.startIndex..., in: text)
        return localRules.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    /// Адрес ведёт на этот Mac или в местную сеть.
    nonisolated static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host, !host.isEmpty else { return false }
        return isLocal(host: host)
    }

    /// Нужен ли запрет этой вкладке: у профиля есть прокси (в том числе заглушка за закрытыми воротами).
    static func applies(to ctx: TabContext) -> Bool { ctx.proxy != nil }
}
