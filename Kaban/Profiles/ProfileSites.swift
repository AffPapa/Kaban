// Закреплённые сайты профиля: что открывается вместе с окном.
import AppKit

/// Закреплённый сайт профиля.
struct PinnedSite: Equatable, Sendable {
    var url: String
    var title = ""
    /// Имя, которое вкладке сайта дал человек («Назвать вкладку…»).
    var name: String?

    /// Один и тот же адрес: «https://vk.com» и «https://vk.com/».
    static func same(_ a: String, _ b: String) -> Bool { canonical(a) == canonical(b) }
    /// Косая черта снимается только у пустого корня сайта: «/page/» и «/page», «?next=/» и «?next=» — разные адреса.
    static func canonical(_ s: String) -> String {
        guard s.hasSuffix("/") else { return s }
        let rest = s.dropLast()
        let afterScheme = rest.range(of: "://").map { rest[$0.upperBound...] } ?? rest
        return afterScheme.contains(where: { "/?#".contains($0) }) ? s : String(rest)
    }
}

/// Сайты профиля: закреплённые вкладки, которые принадлежат профилю, а не окну. Закрыли окно, открыли профиль снова —
/// они опять слева. Тот же список — стартовый набор: его задают в шаблоне и в форме нового профиля, и при первом
/// запуске профиля первый сайт набора открывается сразу.
///
/// Хранится в настройках: `profileSites.<профиль>` → `[{"url":…,"title":…}]`. Частное окно сюда не пишет ничего.
/// Остальные вкладки набора встают спящими: страница грузится, когда вкладку покажут.
@MainActor
final class ProfileSites {
    static let shared = ProfileSites()
    static let keyPrefix = "profileSites."
    /// Больше закреплённых сайтов полоса вкладок не вмещает с пользой.
    nonisolated static let limit = 30

    /// Набор для профиля, который ещё не создан (полная форма нового профиля): в базу попадёт вместе с ним.
    private var drafts: [UUID: [String]] = [:]

    private static func key(_ id: UUID) -> String { keyPrefix + id.uuidString }
    private var db: AppDatabase { BrowserApp.shared.database }

    // MARK: Список

    func sites(_ id: UUID) -> [PinnedSite] { Self.decode(db.setting(Self.key(id))) }
    /// Список уже вели (пусть и пустой): вкладки прошлого сеанса в него больше не переносятся.
    private func known(_ id: UUID) -> Bool { db.setting(Self.key(id)) != nil }

    private func save(_ id: UUID, _ list: [PinnedSite]) { db.setSetting(Self.key(id), Self.encode(Array(list.prefix(Self.limit)))) }

    func forget(_ id: UUID) { drafts[id] = nil; db.setSetting(Self.key(id), nil) }

    /// Чтение терпит мусор: непонятное пропускается; понимается и простой список строк.
    nonisolated static func decode(_ json: String?) -> [PinnedSite] {
        guard let json, let raw = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any] else { return [] }
        var out: [PinnedSite] = []
        for x in raw {
            let d = x as? [String: Any]
            guard let u = (x as? String) ?? d?["url"] as? String, isSite(URL(string: u)),
                  !out.contains(where: { PinnedSite.same($0.url, u) }) else { continue }
            out.append(PinnedSite(url: u, title: d?["title"] as? String ?? "", name: (d?["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }))
        }
        return Array(out.prefix(limit))
    }

    nonisolated static func encode(_ list: [PinnedSite]) -> String {
        let raw = list.map { s in ["url": s.url, "title": s.title].merging(s.name.map { ["name": $0] } ?? [:]) { a, _ in a } }
        return (try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    nonisolated static func isSite(_ url: URL?) -> Bool {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        return url.host?.isEmpty == false
    }

    // MARK: Набор текстом («vk.com, web.telegram.org»)

    nonisolated static func parse(_ text: String) -> (urls: [String], bad: [String]) {
        var urls: [String] = [], bad: [String] = []
        func url(_ s: String) -> String? {
            guard case .url(let u)? = AddressParser.parse(s), isSite(u) else { return nil }
            return u.absoluteString
        }
        func add(_ s: String) {
            guard let u = url(s) else { bad.append(s); return }
            if !urls.contains(where: { PinnedSite.same($0, u) }) { urls.append(u) }
        }
        for word in text.split(whereSeparator: \.isWhitespace) {
            let w = word.trimmingCharacters(in: CharacterSet(charactersIn: ",;"))
            guard !w.isEmpty else { continue }
            // «vk.com,ok.ru» без пробела — два сайта; запятая внутри одного адреса остаётся его частью.
            let parts = w.split(whereSeparator: { $0 == "," || $0 == ";" }).map(String.init)
            if parts.count > 1, parts.allSatisfy({ url($0) != nil }) { parts.forEach(add) } else { add(w) }
        }
        return (Array(urls.prefix(limit)), bad)
    }

    nonisolated static func text(_ urls: [String]) -> String {
        urls.map { PinnedSite.canonical($0.hasPrefix("https://") ? String($0.dropFirst(8)) : $0) }.joined(separator: ", ")
    }

    // MARK: Правка набора (карточка, шаблон, новый профиль)

    /// Набор профиля, который ещё только создают, или уже созданного.
    func urls(_ id: UUID) -> [String] { drafts[id] ?? sites(id).map(\.url) }

    /// Новым профилям по шаблону.
    func setForNew(_ ids: [UUID], _ urls: [String]) {
        guard !urls.isEmpty else { return }
        ids.forEach { save($0, urls.map { PinnedSite(url: $0) }) }
    }

    /// Набор из файла профиля: непонятное и повторы отбрасывает `decode`.
    func adopt(_ id: UUID, _ list: [PinnedSite]) {
        let clean = Self.decode(Self.encode(list))
        if !clean.isEmpty { save(id, clean) }
    }

    func setDraft(_ id: UUID, _ urls: [String]) { drafts[id] = urls }

    /// Профиль из полной формы создан — его набор сохраняется.
    func commitDraft(_ id: UUID) {
        guard let urls = drafts.removeValue(forKey: id) else { return }
        setForNew([id], urls)
    }

    /// Набор поменяли в карточке. Профиль открыт — новые сайты сразу встают в его верхнее окно,
    /// убранные открепляются (вкладка остаётся обычной, страница не пропадает).
    func setURLs(_ id: UUID, _ urls: [String]) {
        guard BrowserApp.shared.profiles.profile(id) != nil else { drafts[id] = urls; return }
        let old = sites(id)
        let new = urls.map { u in old.first { PinnedSite.same($0.url, u) } ?? PinnedSite(url: u) }
        guard new != old else { return }
        save(id, new)
        let windows = BrowserApp.shared.windows.controllers.filter { $0.ref.profileID == id }
        let removed = old.filter { o in !new.contains { PinnedSite.same($0.url, o.url) } }
        for wc in windows {
            for tab in wc.tabs where tab.pinned && removed.contains(where: { PinnedSite.same($0.url, tab.pinnedURL ?? "") }) {
                unpin(tab, in: wc)
            }
        }
        guard let top = windows.last else { return }
        for s in new where !old.contains(where: { PinnedSite.same($0.url, s.url) }) { insert(s, in: top, select: false) }
    }

    // MARK: Окно

    /// Открепляет сама программа (сайт убрали из набора): список уже записан, и искать в нём сайт по адресу,
    /// на который вкладка успела перейти, нельзя — так из набора пропал бы другой сайт.
    private var unpinningItself = false
    private func unpin(_ tab: BrowserTab, in wc: BrowserWindowController) {
        tab.pinnedURL = nil
        unpinningItself = true
        defer { unpinningItself = false }
        wc.togglePin(tab)
    }

    private func insert(_ s: PinnedSite, in wc: BrowserWindowController, select: Bool) {
        let at = wc.tabs.prefix(while: \.pinned).count
        wc.restoreTab(TabSnapshot(url: URL(string: s.url), title: s.title, state: nil, pinned: true, groupID: nil, name: s.name), at: at, select: select)
        if wc.tabs.indices.contains(at) { wc.tabs[at].pinnedURL = s.url }
    }

    /// Первое окно профиля: закреплённые сайты встают слева. true — показывать новую вкладку не нужно:
    /// профиль открыт впервые, и первый сайт набора уже открыт.
    @discardableResult
    func open(in wc: BrowserWindowController, withPages: Bool) -> Bool {
        guard let id = wc.ref.profileID, BrowserApp.shared.windows.controllers.filter({ $0.ref == wc.ref }).count <= 1 else { return false }
        let list = sites(id)
        guard !list.isEmpty else { return false }
        let first = !withPages && BrowserApp.shared.profiles.profile(id)?.lastOpenedAt == nil
        for (i, s) in list.enumerated() { insert(s, in: wc, select: first && i == 0) }
        return first
    }

    /// Окно вернулось из прошлого сеанса: у закреплённых вкладок снова известен их сайт. Списка ещё не было
    /// (вкладки закрепили в прежней версии) — он заводится из них.
    func restored(_ wc: BrowserWindowController) {
        guard let id = wc.ref.profileID else { return }
        let pinned = wc.tabs.filter(\.pinned)
        guard !pinned.isEmpty else { return }
        if !known(id) {
            let list = pinned.compactMap { t in t.url.flatMap { Self.isSite($0) ? PinnedSite(url: $0.absoluteString, title: t.title) : nil } }
            if !list.isEmpty { save(id, Self.decode(Self.encode(list))) }
        }
        let list = sites(id)
        for (t, i) in zip(pinned, Self.match(pinned.map(\.url), list)) {
            t.pinnedURL = i.map { list[$0].url }
            if t.customName == nil, let n = i.flatMap({ list[$0].name }) { t.customName = n }   // имя сайта главнее пустого имени в сеансе
        }
    }

    /// Профиль открыли с прежними вкладками, а набор сайтов тем временем поправили в карточке: новые сайты встают слева,
    /// вкладка убранного сайта остаётся обычной.
    /// `others` — остальные окна профиля, вернувшиеся вместе с этим: сайт, закреплённый в любом из них, второй раз не встаёт.
    func catchUp(_ wc: BrowserWindowController, with others: [BrowserWindowController] = []) {
        guard let id = wc.ref.profileID, known(id) else { return }
        for w in [wc] + others { for t in w.tabs where t.pinned && t.pinnedURL == nil { unpin(t, in: w) } }
        let open = Set(([wc] + others).flatMap { $0.tabs.compactMap(\.pinnedURL) })
        for s in sites(id) where !open.contains(s.url) { insert(s, in: wc, select: false) }
    }

    /// Какой сайт списка держит каждая закреплённая вкладка: сначала тот же адрес, потом тот же сайт.
    nonisolated static func match(_ tabs: [URL?], _ sites: [PinnedSite]) -> [Int?] {
        var out = [Int?](repeating: nil, count: tabs.count)
        var free = Set(sites.indices)
        func pass(_ fits: (URL, PinnedSite) -> Bool) {
            for (i, u) in tabs.enumerated() where out[i] == nil {
                guard let u, let k = free.sorted().first(where: { fits(u, sites[$0]) }) else { continue }
                out[i] = k
                free.remove(k)
            }
        }
        pass { PinnedSite.same($0.absoluteString, $1.url) }
        pass { $0.host != nil && $0.host == URL(string: $1.url)?.host }
        return out
    }

    /// Вкладку закрепили или открепили человеком.
    func pinChanged(_ tab: BrowserTab) {
        guard let id = tab.ref.profileID else { return }   // частное окно следов не оставляет
        var list = sites(id)
        if tab.pinned {
            guard let u = tab.url, Self.isSite(u) else { return }
            tab.pinnedURL = u.absoluteString
            guard !list.contains(where: { PinnedSite.same($0.url, u.absoluteString) }) else { return }
            list.append(PinnedSite(url: u.absoluteString, title: tab.title, name: tab.customName))
        } else {
            guard !unpinningItself else { return }
            // Вкладку вернули через ⇧⌘T — её сайт узнаём по адресу.
            guard let u = tab.pinnedURL ?? list.first(where: { PinnedSite.same($0.url, tab.url?.absoluteString ?? "") })?.url else { return }
            tab.pinnedURL = nil
            list.removeAll { PinnedSite.same($0.url, u) }
        }
        save(id, list)
    }

    /// Закреплённой вкладке дали имя (или сняли его) — оно остаётся за её сайтом.
    func nameChanged(_ tab: BrowserTab) {
        guard tab.pinned, let id = tab.ref.profileID, let u = tab.pinnedURL else { return }
        var list = sites(id)
        guard let i = list.firstIndex(where: { PinnedSite.same($0.url, u) }), list[i].name != tab.customName else { return }
        list[i].name = tab.customName
        save(id, list)
    }

    /// Закреплённые вкладки переставили — порядок запоминается.
    func reordered(_ wc: BrowserWindowController) {
        guard let id = wc.ref.profileID else { return }
        let list = sites(id)
        let order = wc.tabs.filter(\.pinned).compactMap(\.pinnedURL)
        let shown = order.compactMap { u in list.first { PinnedSite.same($0.url, u) } }
        let new = shown + list.filter { !shown.contains($0) }
        if new != list, new.count == list.count { save(id, new) }
    }
}

extension BrowserWindowController {
    /// ⌘W на закреплённой вкладке её не закрывает: показывается последняя открытая обычная вкладка, а если обычных
    /// нет — закрывается окно (сайты вернутся, когда профиль откроют снова). false — закрывать как обычную.
    func keepsPinned(_ tab: BrowserTab) -> Bool {
        guard tab.pinned else { return false }
        if let other = tabs.filter({ !$0.pinned }).max(by: { $0.lastActive < $1.lastActive }) {
            select(other)
            Toast.show("Закреплённая вкладка осталась на месте. Убрать её — «Открепить вкладку»", in: window)
            return true
        }
        guard !ref.isPrivate, tabs.count > 1 else { return false }
        window?.performClose(nil)
        return true
    }
}

/// Записи профиля в настройках, которые уходят вместе с ним.
@MainActor
enum ProfileSettingsCleanup {
    static func forget(_ ids: [UUID]) {
        for id in ids {
            ProfileSites.shared.forget(id)
            DirectSites.shared.forget(id)
            QuickReplies.forget(id)
            BrowserApp.shared.database.setSetting("hiddenTop." + id.uuidString, nil)
            BrowserApp.shared.windows.forgetClosedTabs(of: id)
        }
        LinkRules.shared.forget(profiles: Set(ids))
        RobotScheduler.shared.forget(profiles: Set(ids))
        ScenarioHistory.shared.forget(profiles: Set(ids))     // итоги сценариев: строки профиля и причина остановки
        BrowserApp.shared.downloads.forget(profiles: Set(ids))   // строки списка загрузок: путь файла и адрес источника
        let settings = BrowserApp.shared.settings
        if let id = settings.externalLinkProfile, ids.contains(id) {
            settings.externalLinkProfile = nil
            if settings.externalLinkMode == .fixed { settings.externalLinkMode = .ask }   // настройка показывает то, что будет
        }
    }

    /// Запуск: профили, которых в базе уже нет (их удалила версия 1.0 — про эти настройки она не знает), — их записи уходят.
    /// Список профилей не прочитался или пуст — не трогаем ничего.
    static func pruneOrphans() {
        let db = BrowserApp.shared.database
        guard let rows = try? db.db.query("SELECT id FROM profiles"), !rows.isEmpty else { return }
        let alive = Set(rows.compactMap { $0.uuid("id") })
        var gone = Set(LinkRules.shared.all.map(\.profile))
        for prefix in [ProfileSites.keyPrefix, DirectSites.keyPrefix, QuickReplies.commonKey + ".", "hiddenTop."] {
            gone.formUnion(db.settingKeys(prefix: prefix).compactMap { UUID(uuidString: String($0.dropFirst(prefix.count))) })
        }
        gone.subtract(alive)
        if !gone.isEmpty { forget(Array(gone)) }
    }
}
