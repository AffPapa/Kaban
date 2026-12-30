import AppKit

/// Вкладка переходит из окна в окно живой: страница не перезагружается, набранный текст, видео и вход остаются.
/// Только между окнами одного профиля (или одной частной сессии) — другого способа перенести страницу нет и не будет.
extension BrowserWindowController {
    /// Окна, куда вкладку можно перенести.
    var siblings: [BrowserWindowController] {
        BrowserApp.shared.windows.controllers.filter { $0 !== self && $0.ref == ref }
    }

    @discardableResult
    func move(_ tab: BrowserTab, to other: BrowserWindowController) -> Bool {
        // Синхронизатор повторяет действия окна, а страница в полном экране лежит в окне WebKit — такие не трогаем.
        // Окно назначения могли закрыть, пока меню было открыто: в закрытое окно вкладку не отправляем.
        guard other !== self, other.ref == ref, tabs.contains(where: { $0 === tab }), BrowserApp.shared.windows.controllers.contains(where: { $0 === other }), syncRole == .none, other.syncRole == .none, !tab.isSettings,
              !Self.isInElementFullscreen(tab) else { AppFocus.beep(); return false }
        if VideoWindows.shared.isInPanel(tab) { VideoWindows.shared.returnToTab(select: false) }
        remove(tab)
        addressBar.handDraft(of: tab, to: other.addressBar)   // недописанный адрес едет вместе с вкладкой
        other.adopt(tab)
        return true
    }

    /// «Перенести в новое окно».
    func moveToNewWindow(_ tab: BrowserTab) {
        guard syncRole == .none, !tab.isSettings, !Self.isInElementFullscreen(tab), tabs.contains(where: { $0 === tab }) else { AppFocus.beep(); return }
        let wc = BrowserApp.shared.windows.openWindow(profile: ref, urls: [])
        let blank = wc.tabs
        tab.pinned = false   // в новом окне она обычная, а сайт остаётся в наборе профиля
        tab.pinnedURL = nil
        if move(tab, to: wc) { blank.filter(\.isStartPage).forEach(wc.discard) }
    }

    /// Название окна в меню «Перенести в окно»: открытая страница и сколько вкладок ещё.
    var moveTitle: String {
        let page = String((selectedTab?.displayTitle ?? "").prefix(50))
        return tabs.count > 1 ? String(localized: "\(page) и ещё \(tabs.count - 1)") : page
    }

    static func moveItem(for tab: BrowserTab, from wc: BrowserWindowController) -> NSMenuItem? {
        let others = wc.siblings.reversed()
        guard !others.isEmpty else { return nil }
        let sub = NSMenu()
        for o in others {
            sub.addItem(ClosureMenuItem(plain: o.moveTitle) { [weak tab, weak wc, weak o] in
                guard let tab, let wc, let o, wc.move(tab, to: o) else { return }
                KabanLock.shared.present(o, key: true)
            })
        }
        return .parent(String(localized: "Перенести в окно"), sub)
    }
}

/// Что делать с вкладкой, которую отпустили в списке слева (полном или в полосе значков): закреплённые всегда сверху.
/// Отпустили среди закреплённых — вкладка закрепляется, ниже них — открепляется, на самой границе — остаётся какой была.
struct TabDropPlan: Equatable {
    /// Сменить закрепление (после этого закреплённые снова собраны сверху).
    var togglesPin: Bool
    /// Куда встанет вкладка среди остальных вкладок окна (номер после того, как её саму убрали).
    var index: Int

    /// `from` — номер вкладки, `row` — «вставить над строкой», `pinned` — закреплена ли каждая вкладка окна по порядку.
    static func make(from: Int, row: Int, pinned: [Bool]) -> TabDropPlan {
        guard pinned.indices.contains(from) else { return TabDropPlan(togglesPin: false, index: max(0, row)) }
        let was = pinned[from]
        let total = pinned.filter { $0 }.count
        let row = max(0, min(row, pinned.count))
        let toggles = was ? row > total : row < total
        let willBePinned = was != toggles
        let others = pinned.count - 1
        let pinnedOthers = total - (was ? 1 : 0)
        let raw = from < row ? row - 1 : row
        let index = willBePinned ? min(raw, pinnedOthers) : max(raw, pinnedOthers)
        return TabDropPlan(togglesPin: toggles, index: max(0, min(index, others)))
    }
}

extension TabDropPlan {
    /// Номер среди остальных вкладок, при котором закреплённые остаются сплошной группой в начале:
    /// закреплённая — не дальше их конца, обычная — не раньше.
    static func fit(_ index: Int, pinned: Bool, pinnedOthers: Int) -> Int {
        pinned ? min(index, pinnedOthers) : max(index, pinnedOthers)
    }
}

/// Вкладку тащат из списка слева: в буфере не номер строки (он годится только своему окну), а окно и вкладка.
@MainActor
enum TabDragPayload {
    static let type = NSPasteboard.PasteboardType("app.kaban.tab-row")

    static func write(_ tab: BrowserTab, from controller: BrowserWindowController) -> String {
        "\(ObjectIdentifier(controller).hashValue)|\(tab.id.uuidString)"
    }

    /// Откуда и какую вкладку несут; nil — в буфере чужое или окно уже закрыто.
    static func read(_ text: String) -> (from: BrowserWindowController, tab: BrowserTab)? {
        let parts = text.split(separator: "|")
        guard parts.count == 2, let hash = Int(parts[0]), let id = UUID(uuidString: String(parts[1])),
              let from = BrowserApp.shared.windows.controllers.first(where: { ObjectIdentifier($0).hashValue == hash }),
              let tab = from.tabs.first(where: { $0.id == id }) else { return nil }
        return (from, tab)
    }
}

extension TabDragPayload {
    /// Что за вкладку несут и принимает ли её окно `c`: из него самого или из окна ТОГО ЖЕ профиля (куки не смешиваем),
    /// и ни то, ни другое не повторяет действия окна синхронизатором.
    static func accepted(_ info: any NSDraggingInfo, by c: BrowserWindowController?) -> (from: BrowserWindowController, tab: BrowserTab)? {
        guard let c, let s = info.draggingPasteboard.string(forType: type), let d = read(s),
              d.from === c || (d.from.ref == c.ref && d.from.syncRole == .none && c.syncRole == .none) else { return nil }
        return d
    }
}

extension BrowserWindowController {
    /// Отпустили вкладку `tab` (из этого или родственного окна) над строкой `row`. false — нельзя.
    @discardableResult
    func drop(_ tab: BrowserTab, from source: BrowserWindowController, above row: Int) -> Bool {
        if source !== self {
            guard source.move(tab, to: self) else { return false }
        }
        guard let from = tabs.firstIndex(where: { $0 === tab }) else { return false }
        // Пришедшая вкладка встала на своё место в списке и сдвинула строки ниже неё: номер строки подгоняется.
        let at = source === self || from >= row ? row : row + 1
        let plan = TabDropPlan.make(from: from, row: at, pinned: tabs.map(\.pinned))
        if plan.togglesPin { togglePin(tab) }
        // Закрепление могло не смениться («Настройки» не закрепляются): место — по тому, какой вкладка осталась,
        // иначе обычная вкладка встала бы посреди закреплённых.
        move(tab: tab, to: TabDropPlan.fit(plan.index, pinned: tab.pinned, pinnedOthers: tabs.filter { $0.pinned && $0 !== tab }.count))
        return true
    }
}
