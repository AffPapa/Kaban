import Foundation
import WebKit

/// Где вход сохранён: вид соединения и порт. Сайт записи хранится одним именем, поэтому `localhost:3000` и
/// `localhost:8080` — две разные службы — для «Паролей» были одним сайтом. Место помнится отдельной строкой настроек
/// сайта (без новой версии базы) и только уточняет: другое место — сначала вопрос человеку, само ничего не вставляется.
/// У записей без отметки (старые, из таблицы, введённые руками) всё как раньше.
struct LoginPlace: Equatable, Sendable {
    let scheme: String
    let port: Int

    init?(scheme: String?, port: Int?) {
        guard let s = scheme?.lowercased(), s == "http" || s == "https" else { return nil }
        self.scheme = s
        self.port = port.flatMap { $0 > 0 ? $0 : nil } ?? (s == "https" ? 443 : 80)
    }

    init?(_ url: URL?) { self.init(scheme: url?.scheme, port: url?.port) }

    @MainActor init?(_ origin: WKSecurityOrigin) { self.init(scheme: origin.protocol, port: origin.port) }

    /// Строка для базы: «https:443».
    init?(stored: String?) {
        let parts = (stored ?? "").split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port) else { return nil }
        self.init(scheme: String(parts[0]), port: port)
    }

    var stored: String { "\(scheme):\(port)" }
    var isUsual: Bool { port == (scheme == "https" ? 443 : 80) }

    /// Можно ли страницу `page` считать тем же местом: точное совпадение или сайт, который с обычного http перешёл на
    /// обычный https. Обратно (сохранён по https, открыт http) — другое место.
    func covers(_ page: LoginPlace) -> Bool {
        self == page || (scheme == "http" && isUsual && page.scheme == "https" && page.isUsual)
    }

    /// Адрес для вопроса человеку: «http://localhost:3000».
    func title(_ host: String) -> String { "\(scheme)://\(host)" + (isUsual ? "" : ":\(port)") }
}

extension PasswordStore {
    /// Ключ строки в `site_settings` (`SiteSettingsStore` такой не читает). Уходит вместе с записью и с профилем.
    static func placeKey(_ l: LoginItem) -> String { "login.place." + l.id.uuidString }

    func place(_ l: LoginItem) -> LoginPlace? {
        LoginPlace(stored: try? db.query("SELECT value FROM site_settings WHERE profile_id=? AND host=? AND key=?",
                                         [l.profileID, l.host, Self.placeKey(l)]).first?.string("value"))
    }

    /// true — база приняла запись.
    @discardableResult
    func setPlace(_ l: LoginItem, _ place: LoginPlace?) -> Bool {
        if let place {
            return (try? db.run("INSERT INTO site_settings(profile_id,host,key,value) VALUES(?,?,?,?) ON CONFLICT(profile_id,host,key) DO UPDATE SET value=excluded.value",
                                [l.profileID, l.host, Self.placeKey(l), place.stored])) != nil
        }
        return (try? db.run("DELETE FROM site_settings WHERE profile_id=? AND key=?", [l.profileID, Self.placeKey(l)])) != nil
    }

    /// Вход сохранён в другом месте этого же адреса (порт или вид соединения): вернуть оба адреса для вопроса. nil — место то же или неизвестно.
    func otherPlace(_ l: LoginItem, page: URL?) -> (saved: String, page: String)? {
        guard let saved = place(l), let here = LoginPlace(page), let host = page?.host, !saved.covers(here) else { return nil }
        return (saved.title(l.host), here.title(host.lowercased()))
    }
}
