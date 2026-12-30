import AppKit

/// Меню «Профили» — собирается заново при открытии.
@MainActor
final class ProfilesMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = ProfilesMenuDelegate()
    let menu = NSMenu()
    override init() { super.init(); menu.delegate = self }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let cc = MainMenuBuilder.item("Пульт Kaban", #selector(AppActions.showControlCenter(_:)), "p", [.command, .shift], target: AppActions.shared)
        cc.image = .symbol(BrowserToolbar.controlCenterSymbol)
        menu.addItem(cc)
        menu.addItem(ClosureMenuItem(title: "Новый профиль с прокси…") { ProfileCreator.show() })
        menu.addItem(.separator())
        let all = Self.pinnedFirst(BrowserApp.shared.profiles.active)
        let open = Set(BrowserApp.shared.windows.controllers.compactMap { $0.ref.profileID })
        let shown = Self.shown(all, open: open)
        let keys = Self.keys(all)
        for p in shown {
            let it = ClosureMenuItem(plain: ProfileNameMask.title(p)) { BrowserApp.shared.windows.open(urls: [], in: .persistent(p.id)) }
            if let n = keys[p.id] { it.keyEquivalent = "\(n)"; it.keyEquivalentModifierMask = [.command, .option] }
            menu.addItem(it)
        }
        if shown.count < all.count {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Все профили (\(all.count))") { ControlCenter.show(.profiles()) })
        }
    }

    /// Закреплённые — наверху, как в таблице; остальные — в порядке списка.
    static func pinnedFirst(_ all: [Profile]) -> [Profile] { all.filter(\.pinned) + all.filter { !$0.pinned } }

    /// У кого в этом меню клавиши ⌥⌘1…9: первые девять профилей с учётом закреплённых. Один проход, без сортировки.
    nonisolated static func keys(_ profiles: [Profile]) -> [UUID: Int] {
        var pinned: [UUID] = [], rest: [UUID] = []
        for p in profiles where p.state == .active {
            if p.pinned { pinned.append(p.id) } else if rest.count < 9 { rest.append(p.id) }
            if pinned.count == 9 { break }
        }
        return Dictionary(uniqueKeysWithValues: (pinned + rest).prefix(9).enumerated().map { ($1, $0 + 1) })
    }

    /// Больше профилей в меню не показываем: дальше — «Все профили» (пульт) и быстрый поиск ⌘K.
    static let limit = 30

    /// Какие профили показать в меню, в порядке списка. Профилей немного — все. Иначе: первые девять
    /// (их клавиши ⌥⌘1…9 не меняются), затем открытые сейчас, затем те, что запускали последними, затем следующие
    /// по списку — всего `limit`.
    static func shown(_ all: [Profile], open: Set<UUID>) -> [Profile] {
        guard all.count > limit else { return all }
        var keep = Set(all.prefix(9).map(\.id))
        for p in all where open.contains(p.id) && keep.count < limit { keep.insert(p.id) }
        let recent = all.filter { $0.lastOpenedAt != nil && !keep.contains($0.id) }
            .sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
        for p in recent where keep.count < limit { keep.insert(p.id) }
        // Запускали немногих — остаток добирается по порядку списка: меню не короче, чем могло бы быть.
        for p in all where keep.count < limit { keep.insert(p.id) }
        return all.filter { keep.contains($0.id) }
    }
}

/// Меню «Окно»: список окон внизу ведёт сама система. Здесь окнам профилей даётся цветной кружок профиля,
/// а название начинается с профиля — «🦊 Магазин А · #37 — Instagram»: при 20 открытых окнах ищут профиль, а не страницу.
/// Окна «Личного» и частные остаются как были («Страница — Личный»), без цвета. Чужие окна (пульт, загрузки) не трогаются.
@MainActor
final class WindowMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = WindowMenuDelegate()

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            guard let wc = (item.target as? NSWindow)?.windowController as? BrowserWindowController else { continue }
            Self.decorate(item, for: wc)
        }
    }

    /// Вид строки окна профиля в меню.
    static func decorate(_ item: NSMenuItem, for wc: BrowserWindowController) {
        let who = WindowIdentity.of(wc.ref)
        let title = who.menuTitle(page: wc.selectedTab?.displayTitle)
        if item.title != title { item.title = title }
        // Значок ставим и снимаем только свой: картинку, которую пункту дала система, не трогаем.
        if let color = who.color {
            let dot = ProfileChipColors.dot(color)
            if item.image !== dot { item.image = dot }
        } else if let shown = item.image, ProfileChipColors.isDot(shown) {
            item.image = nil
        }
    }
}

@MainActor
final class TabGroupsMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = TabGroupsMenuDelegate()
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let groups = BrowserApp.shared.tabGroups.groups(for: BrowserApp.shared.windows.frontmost?.ref)
        if groups.isEmpty { menu.addItem(NSMenuItem(title: String(localized: "Групп пока нет"), action: nil, keyEquivalent: "")); return }
        for g in groups {
            let it = NSMenuItem(title: g.name, action: #selector(BrowserWindowController.openTabGroup(_:)), keyEquivalent: "")
            it.representedObject = g.id
            menu.addItem(it)
        }
    }
}

/// Меню «История»: постоянные пункты, «Недавно закрытые», последние страницы профиля окна, «Очистить историю…».
@MainActor
final class HistoryMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = HistoryMenuDelegate()
    /// Сколько последних страниц показывать прямо в меню.
    static let recentLimit = 15

    func menuNeedsUpdate(_ menu: NSMenu) {
        // AppKit зовёт это на каждое ⌘-сочетание (ищет пункт с ним). У пунктов, которые собираются здесь, сочетаний нет,
        // постоянные уже стоят: меню собрано — на нажатие клавиши не пересобираем (запрос к базе на каждое ⌘C).
        if MenuKeyPress.isNow, menu.numberOfItems > 0 { return }
        menu.removeAllItems()
        MainMenuBuilder.historyStaticItems().forEach(menu.addItem)
        let app = BrowserApp.shared
        let wc = app.windows.frontmost

        let closedMenu = NSMenu()
        for c in app.windows.closedTabs.reversed().prefix(Self.recentLimit) {
            let title = c.tab.title.isEmpty ? (c.tab.url?.host ?? c.tab.url?.absoluteString ?? String(localized: "Без названия")) : c.tab.title
            let it = ClosureMenuItem(plain: title) { HistoryMenuDelegate.reopen(closed: c.id) }
            it.toolTip = c.tab.url?.absoluteString
            closedMenu.addItem(it)
        }
        let closed = NSMenuItem.parent(String(localized: "Недавно закрытые"), closedMenu)
        closed.isEnabled = !closedMenu.items.isEmpty
        menu.addItem(closed)

        if let wc, let pid = wc.ref.profileID {
            let recent = app.history.recent(pid, limit: Self.recentLimit)
            if !recent.isEmpty {
                menu.addItem(.separator())
                menu.addItem(.header(String(localized: "Недавние страницы")))
                for h in recent {
                    let title = h.title.isEmpty ? h.url : h.title
                    let it = ClosureMenuItem(plain: String(title.prefix(60))) { [weak wc] in
                        guard let u = URL(string: h.url) else { return }
                        if let wc, let t = wc.selectedTab { t.load(u, byUser: true) } else { BrowserApp.shared.windows.open(urls: [u], in: .persistent(pid)) }
                    }
                    it.toolTip = h.url
                    menu.addItem(it)
                }
            }
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Очистить историю…") { [weak wc] in HistoryMenuDelegate.confirmClear(profileID: pid, window: wc?.window) })
        }
    }

    /// Вернуть закрытую вкладку из меню — тем же путём, что ⇧⌘T и ⌘K: на прежнее место, с именем, группой и историей
    /// «назад», и запись из списка уходит (второй раз ту же вкладку не вернуть). Закрытая вместе с последним окном
    /// профиля возвращается всем окном. false — вкладки уже нет в списке или её профиль в архиве.
    @discardableResult
    static func reopen(closed id: UUID) -> Bool {
        let app = BrowserApp.shared, windows = app.windows
        guard let c = windows.closedTabs.first(where: { $0.id == id }), let pid = c.ref.profileID, app.workingProfile(pid) != nil else {
            AppFocus.beep()
            return false
        }
        if let stamp = c.stamp, windows.parkStamps[pid] == stamp, windows.topWindow(of: pid) == nil {
            windows.openWindow(profile: c.ref, urls: [])   // окно встаёт из базы целиком; его записи из списка убирает само открытие
            return true
        }
        return windows.reopenClosed(id: id, preferring: windows.frontmost)
    }

    static func clearHistoryAlert(profile: String) -> NSAlert {
        NSAlert(String(localized: "Очистить историю профиля «\(profile)»?"),
                HistoryCleanup.warning(),
                buttons: [String(localized: "Очистить историю"), String(localized: "Отмена")], destructive: true)
    }

    static func confirmClear(profileID: UUID, window: NSWindow?) {
        clearHistoryAlert(profile: ProfileNameMask.name(.persistent(profileID))).whenConfirmed(in: window) {
            // «недавно закрытые» — тоже история
            guard HistoryCleanup.clear(profileID, since: nil) else { Toast.show(verbatim: HistoryCleanup.failedText, in: window, isError: true); return }
            Toast.show("История профиля очищена", in: window)
        }
    }
}

/// Меню «Закладки»: постоянные пункты, затем избранное и папки профиля фронтального окна.
@MainActor
final class BookmarksMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = BookmarksMenuDelegate()

    func menuNeedsUpdate(_ menu: NSMenu) {
        // AppKit зовёт это на каждое ⌘-сочетание (ищет пункт с ним). У пунктов, которые собираются здесь, сочетаний нет,
        // постоянные уже стоят: меню собрано — на нажатие клавиши не пересобираем (запрос к базе на каждое ⌘C).
        if MenuKeyPress.isNow, menu.numberOfItems > 0 { return }
        menu.removeAllItems()
        MainMenuBuilder.bookmarksStaticItems().forEach(menu.addItem)
        let app = BrowserApp.shared
        let wc = app.windows.frontmost
        let pid = wc?.ref.profileID
        let open: @MainActor (URL) -> Void = { [weak wc] url in
            if let wc, let t = wc.selectedTab { t.load(url, byUser: true) } else { BrowserApp.shared.windows.openWindow(profile: nil, urls: [url]) }
        }
        menu.addItem(.separator())
        menu.addItem(.parent(String(localized: "Избранное"), BookmarkMenus.menu(folder: app.bookmarks.favoritesID, profileID: pid, open: open), symbol: "star"))
        let root = BookmarkStore.children(of: nil, in: app.bookmarks.own(in: pid))
        for f in root.folders where !f.isFavorites {
            menu.addItem(.parent(f.title, BookmarkMenus.menu(folder: f.id, profileID: pid, open: open), symbol: "folder"))
        }
        for b in root.bookmarks.prefix(30) {
            let it = ClosureMenuItem(plain: b.title.isEmpty ? b.url : b.title) { if let u = URL(string: b.url) { open(u) } }
            it.toolTip = b.url
            menu.addItem(it)
        }
        // Общие закладки — отдельной группой, не вперемешку со своими.
        if let shared = BookmarkMenus.shared(profileID: pid, open: open) {
            menu.addItem(.separator())
            menu.addItem(.parent(BookmarkMenus.sharedTitle, shared, symbol: BookmarkMenus.sharedSymbol))
        }
    }
}

/// Меню спрашивают ради сочетания клавиш (человек нажал ⌘-что-то), а не чтобы показать.
@MainActor
enum MenuKeyPress {
    /// Подмена для проверок.
    static var forced: Bool?
    static var isNow: Bool {
        if let forced { return forced }
        guard let e = NSApp.currentEvent, e.type == .keyDown else { return false }
        return e.modifierFlags.contains(.command)
    }
}
