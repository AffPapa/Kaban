import AppKit

/// Быстрые результаты ⌘K — один раз при открытии окна.
/// Запросы к базе только здесь: история (одним запросом, до `historyLimit` записей) и закладки профиля окна.
@MainActor
enum QuickOpenSources {
    /// Сколько записей истории держать в памяти для поиска.
    static let historyLimit = 5000

    static func build(scope: QuickOpenScope, origin: BrowserWindowController?) -> QuickOpenIndex {
        var items: [QuickOpenItem] = []
        items += tabs(origin: origin, scope: scope)
        items += closed(scope: scope, origin: origin)
        items += profiles(scope: scope)
        items += commands(scope: scope)
        items += lists()
        items += QuickReplyActions.quickOpenItems(scope: scope)
        if scope.isControlCenter || scope.dataProfileID != nil {
            items += NotesPlace.quickOpenItems(scope: scope)
            items += DocQuickOpen.items(limit: DocLimit.count)
        }
        if let pid = scope.dataProfileID {
            items += bookmarks(pid)
            items += history(pid)
        }
        items += HelpSearch.items
        return QuickOpenIndex(items: items)
    }

    // MARK: Вкладки всех окон

    static func allowsTab(_ ref: ProfileRef, in scope: QuickOpenScope) -> Bool {
        if case .browser(let origin) = scope, origin.isPrivate { return origin == ref }
        return !ref.isPrivate
    }

    static func tabs(origin: BrowserWindowController?, scope: QuickOpenScope) -> [QuickOpenItem] {
        let app = BrowserApp.shared
        // Окно, откуда открыли, — первым, дальше — от последнего активного.
        var windows = Array(app.windows.controllers.reversed())
        if let origin, let i = windows.firstIndex(where: { $0 === origin }) { windows.insert(windows.remove(at: i), at: 0) }
        var out: [QuickOpenItem] = []
        for wc in windows where allowsTab(wc.ref, in: scope) {
            let own = wc === origin
            let badge: String? = own ? nil : owner(of: wc.ref)
            for (i, t) in wc.tabs.enumerated() {
                let address = t.url.map(Self.shortURL) ?? ""
                var it = QuickOpenItem(id: "tab:\(t.id.uuidString)", group: .tabs, symbol: "globe", title: t.displayTitle,
                                       subtitle: address, badge: badge, action: .tab(t.id),
                                       keywords: [badge ?? ""], boost: own ? 5 : 0, showWhenEmpty: !(own && i == wc.selectedIndexForQuickOpen), ownerID: wc.ref.profileID)
                if it.showWhenEmpty { it.modified = t.lastActive }
                it.image = t.favicon
                out.append(it)
            }
        }
        return out
    }

    // MARK: Недавно закрытые вкладки

    /// Закрытые вкладки профиля окна (частного окна — только его): при пустом запросе — последние пять, словом — все.
    /// Адрес — без меток слежки (`CleanLink`); возвращается вкладка по знаку, с прежним местом и историей «назад».
    static func closed(scope: QuickOpenScope, origin: BrowserWindowController?) -> [QuickOpenItem] {
        guard case .browser(let ref) = scope else { return [] }
        let list = BrowserApp.shared.windows.closedTabs(for: ref).reversed()   // свежая первой
        return list.enumerated().map { rank, c in
            let url = c.tab.url
            let address = url.map { shortURL(CleanLink.clean($0)) } ?? ""
            var it = QuickOpenItem(id: "closed:\(c.id.uuidString)", group: .closed, symbol: "arrow.uturn.backward.circle",
                                   title: c.tab.name ?? (c.tab.title.isEmpty ? address : c.tab.title), subtitle: address,
                                   action: .reopen(c.id), keywords: [c.tab.title], boost: Double(max(0, 50 - rank)) / 10,
                                   showWhenEmpty: rank < 5, ownerID: ref.profileID)
            it.image = c.icon
            return it
        }
    }

    /// Подпись чужой вкладки: значок и имя профиля, у частного окна — «Частное окно».
    static func owner(of ref: ProfileRef) -> String {
        switch ref {
        case .privateSession: return String(localized: "Частное окно")
        case .workChat: return BrowserApp.shared.profileName(ref)
        case .persistent(let id):
            guard let p = BrowserApp.shared.profiles.profile(id) else { return "" }
            return ProfileNameMask.title(p)
        }
    }

    // MARK: Профили

    static func profiles(scope: QuickOpenScope) -> [QuickOpenItem] {
        let app = BrowserApp.shared
        let cache = ProfileListCache.shared
        let groups = cache.groupsByID
        let tags = cache.tagMap
        let numbers = cache.numbers
        let accounts = cache.accounts   // сайты и имена сохранённых входов — одним запросом, без паролей
        let open = Set(app.windows.controllers.compactMap(\.ref.profileID))
        let current = scope.dataProfileID
        // Закреплённые, за ними недавно открытые: при пустом запросе показываются первыми.
        let recent = app.profiles.active.sorted { $0.pinned != $1.pinned ? $0.pinned : ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
        var out: [QuickOpenItem] = []
        for (rank, p) in recent.enumerated() {
            let group = p.groupID.flatMap { groups[$0]?.name } ?? ""
            let tagList = tags[p.id] ?? []
            var details: [String] = []
            if open.contains(p.id) { details.append(p.id == current ? String(localized: "это окно") : String(localized: "открыт")) }
            if !group.isEmpty { details.append(group) }
            if !tagList.isEmpty { details.append(tagList.map { "#\($0)" }.joined(separator: " ")) }
            let status = ProfileStatusPreset.display(p.status)
            if !status.isEmpty { details.append(status) }
            let account = accounts[p.id]
            if let account { details.append(LoginMask.shown(account.title)) }
            let number = numbers[p.id]
            var it = QuickOpenItem(id: "profile:\(p.id.uuidString)", group: .profiles, symbol: "person.crop.circle", title: p.name,
                                   subtitle: details.joined(separator: " · "), badge: number.map { "#\($0)" },
                                   action: .profile(p.id), keywords: [group, status] + tagList + [account?.searchText ?? "", p.note], number: number,
                                   boost: rank < 5 ? Double(5 - rank) : 0, showWhenEmpty: rank < 5 && (p.pinned || p.lastOpenedAt != nil), ownerID: p.id)
            it.emoji = p.icon
            out.append(it)
        }
        return out
    }

    // MARK: Команды

    static func commands(scope: QuickOpenScope) -> [QuickOpenItem] {
        // Для разделов данных — чей профиль откроется.
        var owner = ""
        if case .browser(let ref) = scope, ref.profileID != nil { owner = String(localized: "Профиль: \(self.owner(of: ref))") }
        return QuickOpenCommand.all.filter { $0.isAvailable(in: scope) }.map { c in
            QuickOpenItem(id: "command:\(c.id)", group: .commands, symbol: c.symbol, title: c.title, subtitle: c.namesProfile ? owner : "",
                          badge: c.shortcut, action: .command(c.id), keywords: c.keywords,
                          boost: c.id.hasPrefix("settings.row.") ? -20 : 0,   // строк много: «тема» внутри «система» — ниже команд, названных этим словом
                          showWhenEmpty: c.showWhenEmpty,
                          searchSubtitle: false)   // подпись «Профиль: …» не должна находить команды по имени профиля
        }
    }

    // MARK: Свои списки профилей

    /// «Открыть список «Клиент X»» — по пункту на каждый свой список (боковое меню пульта). Стоят среди команд,
    /// но в таблицу `QuickOpenCommand.all` не входят: их заводит сам человек. Подпись — условия списка; профили
    /// здесь не пересчитываются (⌘K собирается при каждом открытии и должен оставаться быстрым).
    static func lists() -> [QuickOpenItem] {
        ProfileSavedLists.all.map { list in
            QuickOpenItem(id: "list:\(list.id.uuidString)", group: .commands, symbol: "line.3.horizontal.decrease.circle",
                          title: listTitle(list.name), subtitle: list.filter.title, action: .list(list.id),
                          keywords: ["список", "списки", "открыть список", "list", list.name])
        }
    }

    static func listTitle(_ name: String) -> String { String(localized: "Открыть список «\(name)»") }

    // MARK: Закладки и история — только профиля окна

    static func bookmarks(_ pid: UUID) -> [QuickOpenItem] {
        BrowserApp.shared.bookmarks.visible(in: pid).bookmarks.compactMap { b in
            guard let url = URL(string: b.url), url.scheme != nil else { return nil }
            return QuickOpenItem(id: "bookmark:\(b.id.uuidString)", group: .bookmarks, symbol: "star", title: b.title.isEmpty ? b.url : b.title,
                                 subtitle: shortURL(url), action: .page(url), keywords: [b.url], ownerID: pid)
        }
    }

    static func history(_ pid: UUID) -> [QuickOpenItem] {
        BrowserApp.shared.history.recent(pid, limit: historyLimit).compactMap { h in
            guard let url = URL(string: h.url) else { return nil }
            return QuickOpenItem(id: "history:\(h.id)", group: .history, symbol: "clock", title: h.title.isEmpty ? shortURL(url) : h.title,
                                 subtitle: shortURL(url), action: .page(url), keywords: [h.url],
                                 boost: min(10, log2(Double(max(1, h.visitCount))) * 2), ownerID: pid)
        }
    }

    /// Адрес без «https://» и «www.» — короче и читается быстрее.
    static func shortURL(_ url: URL) -> String {
        var s = url.absoluteString
        for p in ["https://", "http://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        s = SiteHost.withoutWWW(s)
        if s.hasSuffix("/") && s.filter({ $0 == "/" }).count == 1 { s.removeLast() }
        return s
    }

    // MARK: «Интернет» — зависит от запроса

    /// «Открыть адрес» (если похоже на адрес) и «Искать в интернете». `addressFirst` — набран именно адрес.
    static func web(query: String, profile: UUID? = nil) -> (items: [QuickOpenItem], addressFirst: Bool) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !AddressParser.isDataAddress(q) else { return ([], false) }   // «data:…» не открываем и не ищем
        let proxy = ProxyPasteAssign.recognize(q)
        // Строка с логином и паролем: ни поиска, ни «Открыть адрес» — Ввод не должен отправить пароль поисковику.
        if let proxy, proxy.sure { return (proxyItems(q, proxy.proxy, profile), true) }
        let engine = BrowserApp.shared.settings.searchEngine
        var out: [QuickOpenItem] = []
        var addressFirst = false
        if case .url(let url) = AddressParser.parse(q), url.scheme?.lowercased() != "file" {
            out.append(QuickOpenItem(id: "web:address", group: .web, symbol: "arrow.up.right.square", title: String(localized: "Открыть адрес \(shortURL(url))"),
                                     subtitle: url.absoluteString, action: .address(url)))
            addressFirst = true
            if let one = LinkInProfile.address(typed: q) {   // один адрес сайта — можно выбрать профиль для него
                out.append(QuickOpenItem(id: "web:link", group: .web, symbol: "person.crop.circle.badge.checkmark",
                                         title: String(localized: "Открыть адрес в профиле…"), subtitle: shortURL(one), action: .linkInProfile(one)))
            }
        }
        out.append(QuickOpenItem(id: "web:search", group: .web, symbol: "magnifyingglass", title: String(localized: "Искать в интернете «\(q)»"),
                                 subtitle: engine.title, action: .search(q)))
        if let proxy { out += proxyItems(q, proxy.proxy, profile) }
        return (out, addressFirst)
    }

    /// «Добавить прокси» и «Добавить и назначить». В подписях — адрес без логина и пароля.
    private static func proxyItems(_ line: String, _ p: ProxyParser.Parsed, _ profile: UUID?) -> [QuickOpenItem] {
        let address = "\(p.proto.title) · \(p.host):\(String(p.port))"
        var out = [QuickOpenItem(id: "web:proxy", group: .web, symbol: "network", title: String(localized: "Добавить прокси"), subtitle: address,
                                 action: .proxy(line, assign: nil))]
        if let profile, let name = BrowserApp.shared.profiles.profile(profile)?.name {
            out.append(QuickOpenItem(id: "web:proxy.assign", group: .web, symbol: "person.badge.key", title: String(localized: "Добавить и назначить профилю «\(name)»"),
                                     subtitle: address, action: .proxy(line, assign: profile)))
        }
        return out
    }
}

extension BrowserWindowController {
    /// Номер выбранной вкладки (выбранную вкладку своего окна при пустом запросе не предлагаем — мы и так на ней).
    var selectedIndexForQuickOpen: Int { selectedTab.flatMap { t in tabs.firstIndex { $0 === t } } ?? -1 }
}
