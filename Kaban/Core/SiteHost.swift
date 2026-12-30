import Foundation

/// Имя сайта без «www.» — одно место вместо четырнадцати копий (KK42). Различия прежних копий сохранены:
/// - `withoutWWW` режет «www.» ровно в начале и один раз; по умолчанию с учётом регистра (как резали адресная строка,
///   страница ошибки, быстрый поиск), с `ignoringCase: true` — как дописывание адреса;
/// - `bare` сначала переводит в нижний регистр (настройки сайтов, значки, прокси, мессенджеры);
/// - `normalized` — для паролей и списков аккаунтов: разбирает адрес любого вида и режет «www.» и «m.».
/// «m.» режется только в паролях и списках аккаунтов: один логин подходит к обычному и мобильному сайту.
enum SiteHost {
    nonisolated static func withoutWWW(_ s: String, ignoringCase: Bool = false) -> String {
        let has = ignoringCase ? s.lowercased().hasPrefix("www.") : s.hasPrefix("www.")
        return has ? String(s.dropFirst(4)) : s
    }

    nonisolated static func bare(_ host: String) -> String { withoutWWW(host.lowercased()) }

    /// Имя сайта из адреса любого вида («https://www.Site.com/x», «site.com:80», «Site.com»): нижний регистр, без пробелов по краям.
    nonisolated static func hostPart(_ raw: String) -> String {
        let h = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if let u = URL(string: h.contains("://") ? h : "https://" + h), let host = u.host { return host.lowercased() }
        return h
    }

    /// Сайт без «www.» и «m.» — один логин подходит к обоим.
    nonisolated static func normalized(_ raw: String) -> String {
        var h = hostPart(raw)
        for p in ["www.", "m."] where h.hasPrefix(p) { h.removeFirst(p.count) }
        return h
    }
}
