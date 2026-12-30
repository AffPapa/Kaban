import Foundation

/// Соответствие вкладок: какая вкладка повторяющего окна — пара вкладке главного.
/// Закрывается только своя пара: чужую вкладку повторяющего окна синхронизатор не трогает.
@MainActor
final class SyncTabLinks {
    /// окно → (вкладка главного → вкладка этого окна)
    private var pairs: [ObjectIdentifier: [UUID: UUID]] = [:]
    /// Вкладки окна перед последним повторённым нажатием: новая среди них — та, что открыла сама страница.
    private var beforeClick: [ObjectIdentifier: Set<UUID>] = [:]
    /// Последнее нажатие в главном окне.
    var lastPress: Date?

    /// Вкладки главного окна, о которых повторяющие уже знают.
    fileprivate var known: [UUID] = []
    fileprivate var selected: UUID?
    fileprivate var checkScheduled = false

    /// При запуске пары — открытые вкладки и вкладки с тем же сайтом (по порядку); остальные найдут пару, когда понадобятся.
    func begin(leader: BrowserWindowController, followers: [BrowserWindowController]) {
        reset()
        remember(leader)
        for f in followers {
            var map: [UUID: UUID] = [:]
            if let a = leader.selectedTab, let b = f.selectedTab { map[a.id] = b.id }
            var free = f.tabs.filter { $0 !== f.selectedTab }
            for t in leader.tabs where t !== leader.selectedTab {
                guard let h = t.url?.host, let i = free.firstIndex(where: { $0.url?.host == h }) else { continue }
                map[t.id] = free.remove(at: i).id
            }
            pairs[ObjectIdentifier(f)] = map
        }
    }

    func reset() {
        pairs = [:]; beforeClick = [:]; lastPress = nil; known = []; selected = nil
    }

    func forget(_ wc: BrowserWindowController) {
        pairs[ObjectIdentifier(wc)] = nil
        beforeClick[ObjectIdentifier(wc)] = nil
    }

    func remember(_ leader: BrowserWindowController) {
        known = leader.tabs.map(\.id)
        selected = leader.selectedTab?.id
    }

    /// Главным стало другое окно: пары пересчитываются через прежнее главное.
    func changeLeader(from old: BrowserWindowController, to new: BrowserWindowController) {
        let mine = pairs.removeValue(forKey: ObjectIdentifier(new)) ?? [:]
        for (w, map) in pairs {
            pairs[w] = Dictionary(map.compactMap { l, t in mine[l].map { ($0, t) } }, uniquingKeysWith: { a, _ in a })
        }
        pairs[ObjectIdentifier(old)] = Dictionary(mine.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        beforeClick = [:]
        remember(new)
    }

    func pair(_ leaderTab: UUID, in wc: BrowserWindowController) -> BrowserTab? {
        guard let id = pairs[ObjectIdentifier(wc)]?[leaderTab] else { return nil }
        return wc.tabs.first { $0.id == id }
    }

    /// Пара для действия в странице. Пары ещё не было — ею становится открытая вкладка окна, если она не пара другой
    /// вкладке главного. Пара была, но её закрыли или вкладка главного уже закрыта — nil: чужую вкладку парой не делаем.
    func twin(of leaderTab: UUID, in wc: BrowserWindowController) -> BrowserTab? {
        let w = ObjectIdentifier(wc)
        if let id = pairs[w]?[leaderTab] { return wc.tabs.first { $0.id == id } }
        guard known.contains(leaderTab), let shown = wc.selectedTab, let map = pairs[w], !map.values.contains(shown.id) else { return nil }
        pairs[w]?[leaderTab] = shown.id
        return shown
    }

    func willClick(in wc: BrowserWindowController) { beforeClick[ObjectIdentifier(wc)] = Set(wc.tabs.map(\.id)) }

    // MARK: Повтор в окне

    /// `alive` — работу не прервали: после «Прервать» и «Стоп» ждавшая вкладка уже не открывается.
    func open(_ leaderTab: UUID, url: URL?, select: Bool, popup: Bool, in wc: BrowserWindowController, alive: () -> Bool) async {
        if let t = pair(leaderTab, in: wc) {
            if select, wc.selectedTab !== t { wc.select(t) }
            return
        }
        let w = ObjectIdentifier(wc)
        if popup, let before = beforeClick[w] {
            // Нажатие уже повторено — страница, скорее всего, открывает вкладку сама. Ждём её, чтобы не открыть вторую.
            for _ in 0..<15 {
                // Только вкладка, которую открыла сама страница: вкладку, открытую человеком в эти полторы секунды,
                // синхронизатор своей не считает — иначе потом закрыл бы её вместе с вкладкой главного окна.
                if let t = wc.tabs.first(where: { t in t.openedByPage && !before.contains(t.id) && pairs[w]?.values.contains(t.id) != true }) {
                    pairs[w, default: [:]][leaderTab] = t.id
                    return
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard alive() else { return }
            }
        }
        // Окно закрыли, пока ждали.
        guard pairs[w] != nil, !wc.tabs.isEmpty else { return }
        let t = wc.newTab(url: url ?? URL(string: "kaban://start")!, select: select, background: !select)
        pairs[w, default: [:]][leaderTab] = t.id
    }

    /// Последнюю вкладку окна не закрываем: вместе с ней закрылось бы окно профиля.
    func close(_ leaderTab: UUID, in wc: BrowserWindowController) {
        let t = pair(leaderTab, in: wc)
        pairs[ObjectIdentifier(wc)]?[leaderTab] = nil
        if let t, wc.tabs.count > 1 { wc.close(t) }
    }

    fileprivate func drop(_ leaderTab: UUID) {
        for w in pairs.keys { pairs[w]?[leaderTab] = nil }
    }
}

// MARK: - Вкладки главного окна

extension SyncSession {
    /// Вкладки главного окна изменились (открыли, закрыли, переключили). Разбор — один на все изменения этого шага.
    func leaderTabsChanged() {
        guard isRunning, !links.checkScheduled else { return }
        links.checkScheduled = true
        Task { @MainActor in
            self.links.checkScheduled = false
            self.repeatTabChanges()
        }
    }

    private func repeatTabChanges() {
        guard isRunning, let l = leader, !l.tabs.isEmpty else { return }
        let now = l.tabs.map(\.id), current = l.selectedTab?.id
        let opened = l.tabs.filter { !links.known.contains($0.id) }
        let closed = links.known.filter { !now.contains($0) }
        let switched = current != links.selected
        links.remember(l)
        // На паузе вкладки не повторяются; после «Продолжить» остальные перейдут на открытую вкладку.
        if isPaused { closed.forEach(links.drop); return }
        let pressed = links.lastPress.map { Date().timeIntervalSince($0) < 2 } ?? false
        for t in opened {
            let isCurrent = t.id == current
            if !isCurrent, Self.isSecret(t) { continue }
            // Вкладку, открытую человеком (⌘T, меню) сразу после нажатия, страница у повторяющих сама не откроет.
            broadcast(.openTab(t.id, Self.repeatableURL(t), select: isCurrent, popup: pressed && t.openedByPage))
        }
        if switched, let t = l.selectedTab, !opened.contains(where: { $0 === t }) {
            broadcast(.selectTab(t.id, Self.repeatableURL(t)))
        }
        // Закрываем последними: у повторяющего окна уже открыта нужная вкладка.
        for id in closed { broadcast(.closeTab(id)) }
    }

    func leaderResumed() {
        guard isRunning, let l = leader, let t = l.selectedTab else { return }
        links.remember(l)
        broadcast(.selectTab(t.id, Self.repeatableURL(t)))
    }

    private static func address(_ t: BrowserTab) -> URL? { t.url ?? t.pendingURL }
    private static func isSecret(_ t: BrowserTab) -> Bool { address(t).map(SensitiveURL.isOneTime) ?? false }

    /// Адрес, который можно открыть в других профилях: только обычный сайт и не одноразовая ссылка входа.
    private static func repeatableURL(_ t: BrowserTab) -> URL? {
        guard let u = address(t), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), !isSecret(t) else { return nil }
        return u
    }

    // MARK: Команды панели

    var allWindows: [BrowserWindowController] { [leader].compactMap { $0 } + followers }

    /// «Открыть адрес во всех»: новая вкладка в каждом окне. Возвращает причину отказа или nil.
    func openEverywhere(_ input: String) -> String? {
        guard isRunning, !isPaused, let l = leader else { return String(localized: "Синхронизация на паузе") }
        guard let u = AddressParser.resolve(input, engine: BrowserApp.shared.settings.searchEngine),
              ["http", "https"].contains(u.scheme?.lowercased() ?? "") else { return String(localized: "Это не адрес сайта") }
        switch SensitiveURL.reason(u) {
        case .login?: return String(localized: "Это одноразовая ссылка входа — откройте её в одном окне")
        case .payment?: return String(localized: "Это страница оплаты — откройте её в одном окне")
        case nil: break
        }
        links.lastPress = nil   // вкладку открывает Kaban, а не страница — ждать её от страницы не нужно
        l.newTab(url: u, select: true, byUser: true)
        return nil
    }

    static func extraTabs(in wc: BrowserWindowController) -> [BrowserTab] {
        wc.tabs.filter { $0 !== wc.selectedTab && !$0.pinned }
    }

    static func closeExtraTabs(in wc: BrowserWindowController) { extraTabs(in: wc).forEach(wc.close) }

    var extraTabsCount: Int { allWindows.reduce(0) { $0 + Self.extraTabs(in: $1).count } }

    /// «Закрыть лишние вкладки во всех»: в каждом окне остаются открытая вкладка и закреплённые.
    func closeExtraTabsEverywhere() {
        guard isRunning, !isPaused, let l = leader else { return }
        Self.closeExtraTabs(in: l)
        links.remember(l)   // повторяющие закрывают свои лишние сами, а не пары закрытых здесь
        broadcast(.closeExtraTabs)
    }
}
