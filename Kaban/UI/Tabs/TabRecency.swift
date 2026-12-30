import AppKit

/// Порядок ⌃Tab: «по порядку» (как на полосе, по умолчанию) или «по давности» (сначала та, где были последний раз).
/// Запись — в таблице `settings` под ключом `key`; «обычное» — когда записи нет, её сбрасывает `LookReset`.
enum TabSwitchOrder: String, CaseIterable, Sendable {
    case sequence, recency
    static let key = "tabSwitchOrder"

    var title: String {
        switch self {
        case .sequence: String(localized: "По порядку")
        case .recency: String(localized: "По давности")
        }
    }

    @MainActor static var current: TabSwitchOrder {
        get { BrowserApp.shared.database.setting(key).flatMap(TabSwitchOrder.init(rawValue:)) ?? .sequence }
        set { BrowserApp.shared.database.setSetting(key, newValue == .sequence ? nil : newValue.rawValue) }
    }
}

/// ⌃Tab по давности. Пока человек держит ⌃ и жмёт Tab, список «кто за кем» заморожен (иначе первая же смена
/// вкладки переставила бы её на первое место, и ходили бы туда-обратно между двумя). Отпустил ⌃ — список забыт.
@MainActor
final class TabRecency {
    static let shared = TabRecency()

    private weak var cycleWindow: BrowserWindowController?
    /// Ссылки слабые: цикл, начатый мышью из меню (⌃ не нажимали — и не отпустят), не держит закрытые вкладки
    /// с их страницами и хранилищем профиля.
    private var order: [WeakTab] = []
    private struct WeakTab { weak var tab: BrowserTab? }
    private var position = 0
    private var startedAt = Date.distantPast
    private var monitor: Any?

    /// Вкладки окна: самая недавняя первой; выбранная всегда первая.
    static func ordered(_ tabs: [BrowserTab], selected: BrowserTab?) -> [BrowserTab] {
        let rest = tabs.filter { $0 !== selected }.enumerated().sorted {
            $0.element.lastActive == $1.element.lastActive ? $0.offset < $1.offset : $0.element.lastActive > $1.element.lastActive
        }.map(\.element)
        return (selected.map { s in tabs.contains { $0 === s } ? [s] : [] } ?? []) + rest
    }

    /// Следующая вкладка по давности; `step` +1 — глубже в прошлое, −1 — обратно.
    func target(in wc: BrowserWindowController, step: Int) -> BrowserTab? {
        let live = Date().timeIntervalSince(startedAt) < 5 && cycleWindow === wc
        let known = order.compactMap(\.tab)
        if !live || known.count != order.count || known.count != wc.tabs.count
            || Set(known.map(ObjectIdentifier.init)) != Set(wc.tabs.map(ObjectIdentifier.init)) {
            begin(wc)
        }
        guard order.count > 1 else { return nil }
        position = ((position + step) % order.count + order.count) % order.count
        startedAt = Date()
        return order[position].tab
    }

    private func begin(_ wc: BrowserWindowController) {
        endCycle()
        cycleWindow = wc
        order = Self.ordered(wc.tabs, selected: wc.selectedTab).map { WeakTab(tab: $0) }
        position = 0
        startedAt = Date()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            if !e.modifierFlags.contains(.control) { MainActor.assumeIsolated { self?.endCycle() } }
            return e
        }
    }

    /// Окно закрыли посреди цикла: список и слежение за клавишами больше не нужны.
    func windowClosed(_ wc: BrowserWindowController) {
        if cycleWindow === wc || cycleWindow == nil { endCycle() }
    }

    /// Идёт ли цикл (для проверок).
    var isCycling: Bool { monitor != nil }

    func endCycle() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        order = []
        position = 0
        cycleWindow = nil
        startedAt = .distantPast
    }
}

extension BrowserWindowController {
    /// ⌃Tab / ⌃⇧Tab: по настройке — по порядку или по давности. ⌘{ ⌘} всегда по порядку (как в Safari).
    func switchTab(step: Int, from sender: Any?) {
        guard !tabs.isEmpty else { return }
        if let item = sender as? NSMenuItem, item.keyEquivalent == "\t", TabSwitchOrder.current == .recency {
            if let t = TabRecency.shared.target(in: self, step: step) { select(t) } else { AppFocus.beep() }
            return
        }
        select(index: ((selectedIndex + step) % tabs.count + tabs.count) % tabs.count)
    }
}
