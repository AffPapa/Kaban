import AppKit

/// «Чистая ссылка»: из адреса убирается метка того, кто им поделился. Зовут «Скопировать адрес» (`WindowActions`),
/// «Скопировать адреса всех вкладок» (`TabClipboard`), «Открыть в профиле» и правила ссылок (`BrowserApp.openExternal`).
///
/// Метка указывает на аккаунт отправителя: адрес, скопированный в одном профиле и открытый в другом, связывает их.
/// Список короткий и привязан к сайту: один и тот же параметр на разных сайтах значит разное (`t` у X — метка,
/// у YouTube — время в ролике). Незнакомые параметры остаются как есть.
enum CleanLink {
    /// Одна строка правила: сайт (и его поддомены) → метки. Пустое имя сайта — любой сайт: эти метки соцсеть дописывает
    /// к чужим адресам. `path` — метка снимается только на таких путях; `unless` — при этом параметре в адресе правило
    /// молчит. Осторожность нужна потому, что по правилам ссылок (`BrowserApp.openExternal`) адрес чистится всегда,
    /// без ⌥: сняв рабочий параметр, мы сломаем переход.
    struct Mark {
        var site: String
        var names: Set<String>
        var path: String?
        var unless: String?
        init(_ site: String, _ names: Set<String>, path: String? = nil, unless: String? = nil) {
            self.site = site; self.names = names; self.path = path; self.unless = unless
        }
    }

    static let marks: [Mark] = [
        Mark("", ["fbclid", "igshid"]),
        Mark("instagram.com", ["igsh"]),
        Mark("threads.net", ["igsh", "xmt"]),
        Mark("threads.com", ["igsh", "xmt"]),
        Mark("facebook.com", ["mibextid", "rdid"]),
        Mark("youtube.com", ["si", "feature"]),
        Mark("youtu.be", ["si", "feature"]),
        Mark("spotify.com", ["si"]),
        // У X `t` и `s` — метка отправителя только в адресе записи. В ссылках из писем («перейти», вход) `t` стоит рядом
        // с подписью, в поиске `s` — свой параметр: там их не трогаем.
        Mark("x.com", ["t", "s"], path: "/status/"),
        Mark("twitter.com", ["t", "s"], path: "/status/"),
        Mark("tiktok.com", ["_r", "_t", "u_code", "sender_device", "sender_web_id", "share_app_id", "share_link_id"]),
        Mark("reddit.com", ["share_id"]),
        Mark("linkedin.com", ["rcm"]),
        // `invite_code` у Pinterest — само приглашение в общую доску: без него ссылка не работает. Не трогаем ни его,
        // ни `sender` рядом с ним (кто пригласил).
        Mark("pinterest.com", ["sender"], unless: "invite_code"),
        Mark("pin.it", ["sender"], unless: "invite_code"),
        // `r` у Substack — метка отправителя в адресе записи; на странице подписки это «кто привёл» — рабочий параметр.
        Mark("substack.com", ["r"], path: "/p/"),
    ]

    /// Адрес без меток. Ничего не убрано — тот же самый адрес, буква в букву.
    static func clean(_ url: URL) -> URL {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let h = url.host, !h.isEmpty,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = parts.percentEncodedQueryItems else { return url }
        let host = SiteSettingsStore.normalizedHost(h)
        let path = url.path.lowercased() + "/"
        // Имя параметра сравнивается раскодированным: `%69gsh` — тот же `igsh`. Сами параметры при этом не переписываются.
        let name: (URLQueryItem) -> String = { ($0.name.removingPercentEncoding ?? $0.name).lowercased() }
        let present = Set(items.map(name))
        var drop = Set<String>()
        for m in marks where m.site.isEmpty || host == m.site || host.hasSuffix("." + m.site) {
            if let p = m.path, !path.contains(p) { continue }
            if let u = m.unless, present.contains(u) { continue }
            drop.formUnion(m.names)
        }
        let kept = items.filter { !drop.contains(name($0)) }
        guard kept.count != items.count else { return url }
        parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return parts.url ?? url
    }

    /// С ⌥ адрес берётся как есть. Спрашивается в момент нажатия пункта меню или сочетания клавиш.
    @MainActor static var asIs: () -> Bool = { NSEvent.modifierFlags.contains(.option) }

    /// Адрес для другого профиля или другой программы: чистый, а с ⌥ — как есть.
    @MainActor static func shared(_ url: URL) -> URL { asIs() ? url : clean(url) }
}
