// Две страницы рядом: команды меню и вкладки, «Мессенджер рядом».
import AppKit
import WebKit

/// Слова команд — одни в меню вкладки, меню «Вид», быстром поиске и подсказках.
@MainActor
enum SplitText {
    static let menu = String(localized: "Две страницы рядом")
    static let open = String(localized: "Открыть рядом")
    static let openLink = String(localized: "Открыть ссылку рядом")
    static let newPage = String(localized: "Новая страница рядом")
    static let separate = String(localized: "Показывать по одной")
    static let swap = String(localized: "Поменять половины местами")
    static let remove = String(localized: "Убрать половину")
    static let narrow = String(localized: "Узкой колонкой")
}

/// Команды окна: действуют на рабочую половину.
extension BrowserWindowController {
    /// ⌃⌘2: рядом с открытой страницей — новая; половины уже показаны — снова по одной.
    @objc func toggleSplit(_ sender: Any?) {
        if split.isShown { split.separate(); return }
        guard let current = selectedTab, split.canChange() else { return }
        guard !current.isSettings else { AppFocus.beep(); return }
        let tab = newTab(url: nil, select: false, after: current)
        split.open(tab, beside: current, focus: tab)
        Task { @MainActor [weak self, weak tab] in if let self, self.selectedTab === tab { self.focusAddressBar(nil) } }
    }

    /// ⌃⌘E
    @objc func focusOtherHalf(_ sender: Any?) { if let t = split.otherShown { split.focus(t) } else { AppFocus.beep() } }
    @objc func swapHalves(_ sender: Any?) { split.swapHalves() }

    /// Ссылка со страницы — в другую половину; работать остаёмся там, где были.
    func openLinkBeside(_ url: URL, from tab: BrowserTab) {
        guard split.canChange() else { return }
        if selectedTab !== tab { select(tab) }
        split.open(newTab(url: url, select: false, after: tab), beside: tab, focus: tab)
    }

    static func splitMenuItems() -> [NSMenuItem] {
        typealias W = BrowserWindowController
        return [MainMenuBuilder.item("Новая страница рядом", #selector(W.toggleSplit(_:)), "2", [.command, .control]),
                MainMenuBuilder.item("Telegram сбоку", #selector(W.toggleTelegram(_:)), "m", [.command, .control]),
                MainMenuBuilder.item("Перейти в другую половину", #selector(W.focusOtherHalf(_:)), "e", [.command, .control]),
                MainMenuBuilder.item("Поменять половины местами", #selector(W.swapHalves(_:)))]
    }

    /// Доступность и название пунктов меню «Вид»; nil — пункт не про половины.
    func validateSplitItem(_ item: NSMenuItem) -> Bool? {
        switch item.action {
        case #selector(toggleSplit(_:)):
            item.title = split.isShown ? SplitText.separate : SplitText.newPage
            return split.isShown || selectedTab.map { !$0.isSettings } ?? false
        case #selector(toggleTelegram(_:)):
            item.title = showsTelegramBeside ? String(localized: "Убрать Telegram") : String(localized: "Telegram сбоку")
            return true
        case #selector(toggleSidePanelStrip(_:)):
            item.state = SidePanelStrip.isShown ? .on : .off
            return true
        case #selector(focusOtherHalf(_:)), #selector(swapHalves(_:)): return split.isShown
        default: return nil
        }
    }
}

extension SplitPages {
    /// Пункты меню вкладки: составить пару или распорядиться той, что есть.
    func menuItems(for tab: BrowserTab, in wc: BrowserWindowController) -> [NSMenuItem] {
        func item(_ title: String, _ action: @escaping @MainActor (BrowserTab, BrowserWindowController) -> Void) -> NSMenuItem {
            ClosureMenuItem(plain: title) { [weak tab, weak wc] in if let tab, let wc { action(tab, wc) } }
        }
        guard contains(tab), !isPausedBySync else {
            if tab === wc.selectedTab { return [item(SplitText.newPage) { _, c in c.toggleSplit(nil) }] }
            return [item(SplitText.open) { t, c in if let sel = c.selectedTab { c.split.open(t, beside: sel, focus: t) } }]
        }
        let isNarrow = pair?.narrow != nil && pair?.narrow == pair?.side(of: tab.id)
        let narrow = item(SplitText.narrow) { t, c in c.split.setNarrow(t, !isNarrow) }
        narrow.state = isNarrow ? .on : .off
        return [item(SplitText.swap) { _, c in c.split.swapHalves() }, narrow, item(SplitText.remove) { t, c in c.split.removeHalf(t) }]
    }

    /// Меню правой кнопки на заголовке половины.
    func menu(for tab: BrowserTab) -> NSMenu? {
        guard let wc = tab.owner as? BrowserWindowController else { return nil }
        let m = NSMenu()
        menuItems(for: tab, in: wc).forEach(m.addItem)
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Закрыть вкладку") { [weak tab, weak wc] in if let tab { wc?.close(tab) } })
        return m
    }

    static var quickOpenCommands: [QuickOpenCommand] {
        typealias W = BrowserWindowController
        // Название — по тому, что команда сделает сейчас: при двух половинах она их убирает (как в меню «Вид»).
        let now = BrowserApp.shared.windows.frontmost?.split
        return [
            QuickOpenCommand("splitPage", now?.isShown == true ? SplitText.separate : SplitText.newPage, "rectangle.split.2x1", keys: "⌃⌘2",
                             ["рядом", "две страницы", "половины", "разделить", "split", "side by side", "beside"], in: .browser) { $0.send(#selector(W.toggleSplit(_:))) },
            QuickOpenCommand("telegramBeside", BrowserApp.shared.windows.frontmost?.showsTelegramBeside == true ? String(localized: "Убрать Telegram") : String(localized: "Telegram сбоку"),
                             ControlPane.workChats.systemImage, keys: "⌃⌘M",
                             ["рядом", "колонка", "мессенджер", "переписка", "чат", "telegram", "телеграм", "messenger", "chat"], in: .browser) {
                $0.send(#selector(W.toggleTelegram(_:))) },
        ]
    }
}
