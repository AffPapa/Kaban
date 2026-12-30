import Foundation

/// «Ссылки этого сайта — в этот профиль».
struct LinkRule: Equatable, Identifiable, Sendable {
    var site: String
    var profile: UUID
    var id: String { site }
}

/// Правила для ссылок из других программ (почта, Telegram, Заметки): сайт → профиль. Правило сильнее общей настройки
/// «Ссылки из других приложений». На ссылки внутри самого Kaban не действует: страница одного профиля не должна сама
/// открывать другой профиль.
///
/// Хранится в настройках: `linkRules` → `[{"site":"vk.com","profile":"…"}]`. Правило действует и на поддомены;
/// подходят два — выбирается более точное.
@MainActor
final class LinkRules {
    static let shared = LinkRules()
    static let key = "linkRules"
    private var db: AppDatabase { BrowserApp.shared.database }

    var all: [LinkRule] { Self.decode(db.setting(Self.key)) }

    private func save(_ list: [LinkRule]) {
        db.setSetting(Self.key, list.isEmpty ? nil : Self.encode(list))
        NotificationCenter.default.post(name: .kabanLinkRulesChanged, object: nil)
    }

    /// Новое правило или другой профиль у прежнего.
    func set(site: String, profile: UUID) {
        guard let site = Self.canonical(site) else { return }
        var list = all
        if let i = list.firstIndex(where: { $0.site == site }) { list[i].profile = profile } else { list.append(LinkRule(site: site, profile: profile)) }
        save(list.sorted { $0.site < $1.site })
    }

    func remove(site: String) { save(all.filter { $0.site != site }) }

    func forget(profiles: Set<UUID>) {
        let list = all, left = list.filter { !profiles.contains($0.profile) }
        if left.count != list.count { save(left) }
    }

    /// Что по правилам идёт в свой профиль, а что (`rest`) — по общей настройке. Можно ли открывать сразу, решает
    /// `BrowserApp.openExternal`: правило не должно вывести ссылку из-под прокси.
    func plan(_ urls: [URL]) -> (routed: [(profile: UUID, urls: [URL])], rest: [URL]) {
        let list = all
        guard !list.isEmpty else { return ([], urls) }
        return Self.plan(urls, rules: list, active: Set(BrowserApp.shared.profiles.active.map(\.id)))
    }

    // MARK: Чистая логика

    nonisolated static func plan(_ urls: [URL], rules: [LinkRule], active: Set<UUID>) -> (routed: [(profile: UUID, urls: [URL])], rest: [URL]) {
        var routed: [(profile: UUID, urls: [URL])] = [], rest: [URL] = []
        let usable = rules.filter { active.contains($0.profile) }   // профиль в архиве или удалён — правило молчит
        for u in urls {
            guard let r = match(u, usable) else { rest.append(u); continue }
            if let i = routed.firstIndex(where: { $0.profile == r.profile }) { routed[i].urls.append(u) } else { routed.append((r.profile, [u])) }
        }
        return (routed, rest)
    }

    nonisolated static func match(_ url: URL, _ rules: [LinkRule]) -> LinkRule? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let h = url.host, !h.isEmpty else { return nil }
        let host = SiteSettingsStore.normalizedHost(h)
        return rules.filter { host == $0.site || host.hasSuffix("." + $0.site) }.max { $0.site.count < $1.site.count }
    }

    /// Имя сайта из того, что ввели или вставили: «https://www.vk.com/feed» → «vk.com». nil — это не сайт.
    nonisolated static func site(from text: String) -> String? {
        guard case .url(let u)? = AddressParser.parse(text), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), let h = u.host else { return nil }
        let s = SiteSettingsStore.normalizedHost(h)
        return s.isEmpty ? nil : s
    }

    /// Уже выделенное имя сайта (из `site(from:)` или из записи правил) — как есть: имя из одного слова («intranet»)
    /// разбор набранного текста принял бы за поисковый запрос, и правило внутреннего сайта пропадало бы сразу после
    /// добавления. Набранный текст по-прежнему разбирает `site(from:)`.
    nonisolated static func canonical(_ name: String) -> String? {
        if let s = site(from: name) { return s }
        let bare = SiteSettingsStore.normalizedHost(name.trimmingCharacters(in: .whitespaces))
        guard !bare.isEmpty, bare.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }), !bare.hasPrefix("."), !bare.hasSuffix("."),
              let h = URL(string: "https://\(bare)/")?.host, SiteSettingsStore.normalizedHost(h) == bare else { return nil }
        return bare
    }

    /// Общий сайт всех ссылок — для предложения «Всегда открывать …»; ссылки разных сайтов — nil.
    nonisolated static func commonSite(_ urls: [URL]) -> String? {
        let sites = Set(urls.map { site(from: $0.absoluteString) })
        return sites.count == 1 ? sites.first ?? nil : nil
    }

    nonisolated static func decode(_ json: String?) -> [LinkRule] {
        guard let json, let raw = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] else { return [] }
        var out: [LinkRule] = []
        for x in raw {
            guard let d = x as? [String: Any], let s = (d["site"] as? String).flatMap(canonical),
                  let p = (d["profile"] as? String).flatMap(UUID.init(uuidString:)), !out.contains(where: { $0.site == s }) else { continue }
            out.append(LinkRule(site: s, profile: p))
        }
        return out
    }

    nonisolated static func encode(_ list: [LinkRule]) -> String {
        let raw = list.map { ["site": $0.site, "profile": $0.profile.uuidString] }
        return (try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}

extension Notification.Name {
    static let kabanLinkRulesChanged = Notification.Name("kaban.linkRules.changed")
}
