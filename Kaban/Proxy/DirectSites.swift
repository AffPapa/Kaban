import AppKit

/// «Этот сайт мимо прокси»: сайты профиля, которые открываются напрямую и видят настоящий адрес этого Mac.
///
/// Сделано открытым средством системы — `ProxyConfiguration.excludedDomains`. Проверено на стенде
/// (`WDirectSitesV4Tests`): напрямую идёт сам сайт и его поддомены; похожие имена («notvk.com», «vk.com.evil.com»)
/// и все остальные — через прокси, а неотвечающий прокси их, как и раньше, не пропускает.
///
/// Правила безопасности:
/// — сайт попадает в список только после подтверждения человеком (`DirectSiteConsent`), по одному;
/// — общий суффикс («com», «co.uk», «github.io»), числовой адрес и имя этого Mac в список не попадают: исключение
///   стало бы шире одного сайта;
/// — частное окно, копия профиля, шаблон и файл профиля список не наследуют;
/// — вместо прокси стоит заглушка (прокси удалён) — исключений нет: в сеть не идёт ничего.
///
/// Хранится в настройках: `directSites.<профиль>` → `["vk.com"]`.
@MainActor
final class DirectSites {
    static let shared = DirectSites()
    static let keyPrefix = "directSites."
    private var db: AppDatabase { BrowserApp.shared.database }
    private static func key(_ id: UUID) -> String { keyPrefix + id.uuidString }

    /// Список, который база не приняла при отзыве: до конца запуска действует он, а не то, что осталось в базе
    /// (иначе «Вернуть через прокси» ничего бы не дало, и вкладка перезагрузилась бы напрямую). Шире записанного
    /// он не бывает: неудачное разрешение сюда не попадает.
    private var unsaved: [UUID: [String]] = [:]

    func list(_ id: UUID) -> [String] { unsaved[id] ?? Self.decode(db.setting(Self.key(id))) }

    /// Сайт списка, под который подходит адрес; nil — адрес идёт через прокси.
    func site(_ id: UUID, host: String?) -> String? {
        guard let host, !host.isEmpty else { return nil }
        let h = SiteSettingsStore.normalizedHost(host)
        return list(id).first { Self.covers($0, h) }
    }

    /// Записать подтверждённый сайт. false — такое исключать нельзя или запись не удалась (сайт остаётся за прокси).
    /// Сайт, уже покрытый своим родителем из списка, второй записью не становится; родитель забирает поддомены.
    @discardableResult
    func approve(_ id: UUID, host: String) -> Bool {
        guard let s = Self.allowed(host), BrowserApp.shared.profiles.profile(id) != nil else { return false }
        let old = list(id)
        if old.contains(where: { Self.covers($0, s) }) { return true }
        return save(id, (old.filter { !Self.covers(s, $0) } + [s]).sorted(), widens: true)
    }

    /// Отозвать. false — база запись не приняла: до конца запуска сайт всё равно идёт через прокси, но после
    /// перезапуска исключение вернётся, и человеку надо об этом сказать (`Self.notSavedText`).
    @discardableResult
    func remove(_ id: UUID, site: String) -> Bool { save(id, list(id).filter { $0 != site }, widens: false) }
    func forget(_ id: UUID) { if unsaved[id] != nil || db.setting(Self.key(id)) != nil { save(id, [], widens: false) } }

    static var notSavedText: String {
        String(localized: "Не удалось записать: сайт идёт через прокси до перезапуска Kaban, потом снова откроется напрямую. Освободите место на диске и повторите.")
    }

    @discardableResult
    private func save(_ id: UUID, _ list: [String], widens: Bool) -> Bool {
        let text = list.isEmpty ? nil : Self.encode(list)
        db.setSetting(Self.key(id), text)
        let stored = db.setting(Self.key(id)) == text
        // Запись не прошла: сузить список можно и без базы, расширить — нельзя.
        if stored { unsaved[id] = nil } else if !widens { unsaved[id] = list }
        NotificationCenter.default.post(name: .kabanDirectSitesChanged, object: id)
        return stored
    }

    /// Прокси профиля вместе с его исключениями. Единственное место, где они попадают в сеть.
    func applied(to proxy: ProxyEndpoint?, profile id: UUID) -> ProxyEndpoint? {
        guard var p = proxy, p != .blackhole else { return proxy }
        p.excludedDomains = list(id)
        return p
    }

    // MARK: Чистая логика

    /// Сервисы, у которых Kaban сам узнаёт адрес и страну прокси (`ProxyChecker.geoURLs`, страница «Что видит сайт»).
    /// Мимо прокси их пускать нельзя: страница показала бы настоящий адрес этого Mac под словами «адрес прокси».
    nonisolated static let checkHosts = ["ipwho.is", "ipapi.co"]

    /// Правило `rule` покрывает сайт `host`: он сам или его поддомен.
    nonisolated static func covers(_ rule: String, _ host: String) -> Bool { host == rule || host.hasSuffix("." + rule) }

    /// Имя сайта, если его можно исключить; nil — исключение задело бы чужие сайты, этот Mac или сервис проверки прокси.
    nonisolated static func allowed(_ host: String) -> String? {
        let h = SiteSettingsStore.normalizedHost(host.trimmingCharacters(in: .whitespaces))
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard h != "localhost", !h.isEmpty, h.unicodeScalars.allSatisfy(ok.contains), SiteMatch.isOwnSite(h) else { return nil }
        guard !checkHosts.contains(where: { covers($0, h) }) else { return nil }
        return h
    }

    /// Чтение перепроверяет каждую запись: мусор в базе исключением не станет. Сайт, покрытый родителем из того же
    /// списка, отдельной записью не остаётся: иначе отзыв одного правила оставлял бы сайт открытым напрямую.
    nonisolated static func decode(_ json: String?) -> [String] {
        guard let json, let raw = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] else { return [] }
        var out: [String] = []
        for x in raw { if let s = (x as? String).flatMap(allowed), !out.contains(s) { out.append(s) } }
        return out.filter { s in !out.contains { $0 != s && covers($0, s) } }
    }

    nonisolated static func encode(_ list: [String]) -> String {
        (try? JSONSerialization.data(withJSONObject: list)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

extension Notification.Name {
    static let kabanDirectSitesChanged = Notification.Name("kaban.directSites.changed")
}
