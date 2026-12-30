import AppKit

/// Контекстное меню вкладки (общая для горизонтальной и вертикальной полосы).
@MainActor
enum TabMenu {
    /// Пункты держат вкладку и окно слабо: в вертикальной полосе они лежат в постоянном меню таблицы, и сильная ссылка
    /// замыкала кольцо «окно → таблица → меню → пункт → окно» — закрытое окно, его вкладки и хранилище профиля не освобождались.
    static func build(for tab: BrowserTab, controller: BrowserWindowController?) -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, _ action: @escaping @MainActor (BrowserTab, BrowserWindowController?) -> Void) {
            m.addItem(ClosureMenuItem(plain: title) { [weak tab, weak controller] in
                if let tab { action(tab, controller) }
            })
        }
        if tab.isSettings {   // вкладка без страницы: закреплять, звучать, перезагружать, переносить в другое окно нечего
            add(String(localized: "Настройки — отдельным окном")) { tab, c in
                c?.close(tab)
                SettingsWindow.showWindow()
            }
            m.addItem(.separator())
            add(String(localized: "Закрыть вкладку")) { tab, c in c?.closeByUser(tab) }
            return m
        }
        add(tab.pinned ? String(localized: "Открепить вкладку") : String(localized: "Закрепить вкладку")) { tab, c in c?.togglePin(tab) }
        let siteMuted = tab.isSiteMuted
        if !siteMuted || tab.isMuted {
            add(tab.isMuted ? String(localized: "Включить звук") : String(localized: "Выключить звук")) { tab, _ in tab.setMuted(!tab.isMuted) }
        }
        if ["http", "https"].contains(tab.url?.scheme?.lowercased() ?? "") {
            add(SiteSound.title(tab)) { tab, _ in SiteSound.setMuted(tab.ref, host: tab.host, !siteMuted) }
        }
        add(String(localized: "Назвать вкладку…")) { tab, c in c?.askTabName(tab) }
        add(String(localized: "Дублировать вкладку")) { tab, c in
            let n = c?.newTab(url: nil, select: true, after: tab)
            if let st = tab.sessionState { n?.restore(state: st, url: tab.url, title: tab.title, lazy: false) } else if let u = tab.url { n?.load(u) }
        }
        add(String(localized: "Перезагрузить")) { tab, _ in tab.reload() }
        if ["http", "https"].contains(tab.url?.scheme?.lowercased() ?? "") || tab.reloadMinutes != nil { m.addItem(TabAutoReload.menuItem(for: tab)) }
        add(VideoWindows.shared.title(for: tab)) { tab, _ in VideoWindows.shared.toggle(tab) }
        m.addItem(WorkChatActions.menuItem(for: tab))
        m.addItem(.separator())
        if let controller { controller.split.menuItems(for: tab, in: controller).forEach(m.addItem) }
        add(String(localized: "Перенести в новое окно")) { tab, c in c?.moveToNewWindow(tab) }
        controller.flatMap { BrowserWindowController.moveItem(for: tab, from: $0) }.map(m.addItem)
        let groups = BrowserApp.shared.tabGroups.groups(for: controller?.ref)
        if !groups.isEmpty {
            let sub = NSMenu()
            for g in groups {
                sub.addItem(ClosureMenuItem(plain: g.name) { [weak tab] in
                    if let tab { BrowserApp.shared.tabGroups.add(tab: tab, to: g.id) }
                })
            }
            m.addItem(.parent(String(localized: "Добавить в группу вкладок"), sub))
        }
        m.addItem(ClosureMenuItem(title: "Новая группа из вкладок окна…") { [weak controller] in controller?.saveWindowAsTabGroup(nil) })
        if (controller?.tabs.count ?? 0) > 1 { m.addItem(ClosureMenuItem(plain: TabClipboard.copyAllTitle) { [weak controller] in TabClipboard.copyAll(from: controller) }) }
        m.addItem(.separator())
        add(String(localized: "Закрыть вкладку")) { tab, c in c?.closeByUser(tab) }
        add(String(localized: "Закрыть другие вкладки")) { tab, c in c?.closeMany(c?.tabs.filter { $0 !== tab && !$0.pinned } ?? [], landing: tab) }
        add(String(localized: "Закрыть вкладки справа")) { tab, c in
            guard let c, let i = c.tabs.firstIndex(where: { $0 === tab }) else { return }
            c.closeMany(c.tabs.suffix(from: i + 1).filter { !$0.pinned }, landing: tab)
        }
        let dups = controller?.duplicateCount ?? 0
        if dups > 0 { add(String(localized: "Закрыть дубли (\(dups))")) { _, c in c?.closeDuplicates() } }
        return m
    }
}
