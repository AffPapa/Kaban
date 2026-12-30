// Почта: сервер по адресу ящика — встроенная таблица, без сети. Незнакомый домен таблица не угадывает:
// пробу `imap.<домен>` и `mail.<домен>` делает проверка ящика (`MailCheck`) и только по правилу пути ящика.
import Foundation

/// Почтовая служба, как её различают таблица серверов и подсказки. Шире, чем `MailService`: тот знает только
/// Gmail, Яндекс и «другой».
enum MailProvider: String, Sendable, CaseIterable {
    case gmail, yandex, mailru, rambler, icloud, yahoo, zoho, fastmail, gmx, outlook, other
}

enum MailAutoconfig {
    struct Entry: Sendable {
        var provider: MailProvider
        var host: String
        var domains: [String]
    }

    /// Таблица «домены → сервер». Все серверы — порт 993, шифрование с первого байта.
    static let table: [Entry] = [
        Entry(provider: .gmail, host: "imap.gmail.com", domains: ["gmail.com", "googlemail.com"]),
        Entry(provider: .yandex, host: "imap.yandex.ru",
              domains: ["yandex.ru", "yandex.com", "yandex.by", "yandex.kz", "yandex.ua", "ya.ru", "narod.ru"]),
        Entry(provider: .mailru, host: "imap.mail.ru", domains: ["mail.ru", "inbox.ru", "list.ru", "bk.ru", "internet.ru"]),
        Entry(provider: .rambler, host: "imap.rambler.ru",
              domains: ["rambler.ru", "lenta.ru", "autorambler.ru", "myrambler.ru", "ro.ru", "rambler.ua"]),
        Entry(provider: .icloud, host: "imap.mail.me.com", domains: ["icloud.com", "me.com", "mac.com"]),
        Entry(provider: .yahoo, host: "imap.mail.yahoo.com", domains: ["yahoo.com", "ymail.com", "rocketmail.com", "yahoo.co.uk", "yahoo.de", "yahoo.fr"]),
        Entry(provider: .zoho, host: "imap.zoho.com", domains: ["zoho.com", "zohomail.com"]),
        Entry(provider: .zoho, host: "imap.zoho.eu", domains: ["zoho.eu", "zohomail.eu"]),
        Entry(provider: .fastmail, host: "imap.fastmail.com", domains: ["fastmail.com", "fastmail.fm"]),
        Entry(provider: .gmx, host: "imap.gmx.com", domains: ["gmx.com", "gmx.us"]),
        Entry(provider: .gmx, host: "imap.gmx.net", domains: ["gmx.net", "gmx.de", "gmx.at", "gmx.ch"]),
        Entry(provider: .outlook, host: "outlook.office365.com",
              domains: ["outlook.com", "hotmail.com", "live.com", "msn.com", "outlook.de", "outlook.fr", "hotmail.co.uk", "hotmail.de", "hotmail.fr",
                        "live.ru", "live.co.uk", "live.de", "live.fr"]),
    ]

    /// Службы, где обычный пароль не подходит: нужен пароль приложения.
    static let appPasswordProviders: Set<MailProvider> = [.gmail, .yandex, .mailru, .icloud, .yahoo]

    private static let byDomain: [String: Entry] = {
        var out: [String: Entry] = [:]
        for e in table { for d in e.domains { out[d] = e } }
        return out
    }()
    private static let byHost: [String: MailProvider] = {
        var out: [String: MailProvider] = [:]
        for e in table { out[e.host] = e.provider }
        out["imap.yandex.com"] = .yandex
        out["imap.ya.ru"] = .yandex
        return out
    }()

    /// Домен адреса строчными буквами; пусто — адрес без «@» или без домена.
    static func domain(of address: String) -> String {
        let parts = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return "" }
        var d = String(parts[1])
        while d.hasSuffix(".") { d.removeLast() }
        return d
    }

    /// Сервер по адресу; `nil` — домена в таблице нет.
    static func guess(address: String) -> MailServerGuess? {
        guard let e = byDomain[domain(of: address)] else { return nil }
        return MailServerGuess(service: service(e.provider), host: e.host, port: MailRules.port, supported: e.provider != .outlook,
                               needsAppPassword: appPasswordProviders.contains(e.provider))
    }

    static func service(_ provider: MailProvider) -> MailService {
        switch provider {
        case .gmail: .gmail
        case .yandex: .yandex
        default: .other
        }
    }

    /// Служба ящика — для подсказок: по выбранному сервису, по серверу, по домену адреса.
    static func provider(of box: MailBox) -> MailProvider {
        switch box.service {
        case .gmail: return .gmail
        case .yandex: return .yandex
        case .other: break
        }
        return byHost[box.host.lowercased()] ?? byDomain[domain(of: box.address)]?.provider ?? .other
    }

    /// Имена для пробы, когда сервер не задан и домена нет в таблице.
    static func probeHosts(domain: String) -> [String] {
        guard isHostName(domain) else { return [] }
        return ["imap." + domain, "mail." + domain]
    }

    /// Похоже на имя сервера: буквы, цифры, точки и дефисы, есть точка и хотя бы одна буква.
    static func isHostName(_ s: String) -> Bool {
        let h = s.lowercased()
        guard h.count <= 253, h.contains("."), !h.hasPrefix("."), !h.hasSuffix("."), !h.hasPrefix("-"), !h.contains("..") else { return false }
        return h.unicodeScalars.allSatisfy { ($0.value >= 0x61 && $0.value <= 0x7A) || ($0.value >= 0x30 && $0.value <= 0x39) || $0 == "." || $0 == "-" }
            && h.unicodeScalars.contains { $0.value >= 0x61 && $0.value <= 0x7A }
    }
}
