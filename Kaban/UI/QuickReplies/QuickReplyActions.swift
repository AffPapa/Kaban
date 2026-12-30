import AppKit
import WebKit

/// Быстрые ответы и «Напечатать из буфера»: меню «Правка», правая кнопка в поле ввода, ⌘K и клавиши.
@MainActor
final class QuickReplyActions: NSObject, NSMenuItemValidation {
    static let shared = QuickReplyActions()
    static let commandPrefix = "quickReply:"

    /// Текст из буфера. В тестах подменяется: общий буфер обмена не трогаем.
    var readClipboard: () -> String? = { NSPasteboard.general.string(forType: .string) }
    var clipboardHasText: () -> Bool = { NSPasteboard.general.availableType(from: [.string]) != nil }

    static func addItems(to m: NSMenu) {
        m.addItem(MainMenuBuilder.item("Напечатать из буфера", #selector(typeClipboard(_:)), "v", [.command, .control, .option], target: shared))
        m.addItem(MainMenuBuilder.item("Быстрый ответ…", #selector(showMenu(_:)), "r", [.command, .control], target: shared))
    }

    private var front: BrowserWindowController? {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.windowController as? BrowserWindowController
    }

    /// Страница окна, в которой сейчас клавиатура: выбранная вкладка или страница панели сайтов этого окна. Клавиатура
    /// не в странице — выбранная вкладка (`fallback`). Клавиатура в странице, которой Kaban не знает, — nil:
    /// в соседнюю вкладку (на другой сайт) текст не идёт.
    static func target(in window: NSWindow?, fallback: BrowserTab?) -> BrowserTab? {
        guard let window, let r = window.firstResponder as? NSView else { return fallback }
        func holds(_ t: BrowserTab) -> Bool {
            guard let wv = t.webViewIfLoaded, wv.window === window else { return false }
            return r === wv || r.isDescendant(of: wv)
        }
        if let fallback, holds(fallback) { return fallback }
        if let t = LivePages.all.first(where: holds) { return t }
        var v: NSView? = r
        while let x = v { if x is WKWebView { return nil }; v = x.superview }
        return fallback
    }

    private var frontTab: BrowserTab? { Self.target(in: front?.window, fallback: front?.selectedTab) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { frontTab?.webViewIfLoaded != nil }

    @objc func typeClipboard(_ sender: Any?) {
        guard let tab = frontTab else { AppFocus.beep(); return }
        typeClipboard(into: tab)
    }

    @objc func showMenu(_ sender: Any?) {
        guard let tab = frontTab, let wv = tab.webViewIfLoaded else { AppFocus.beep(); return }
        guard !QuickReplies.available(tab.ref).isEmpty else { QuickRepliesEditor.show(profile: tab.ref.profileID); return }
        menu(for: tab).popUp(positioning: nil, at: NSPoint(x: wv.bounds.midX - 140, y: wv.bounds.midY), in: wv)
    }

    /// Ответы профиля, общие и правка списка. Первые девять выбираются цифрой.
    func menu(for tab: BrowserTab) -> NSMenu {
        let m = NSMenu()
        let own = tab.ref.profileID.map(QuickReplies.list) ?? [], common = QuickReplies.list(nil)
        for (i, r) in (own + common).enumerated() {
            if i == own.count, i > 0 { m.addItem(.separator()) }
            let it = ClosureMenuItem(plain: r.title) { [weak tab] in tab.map { QuickReplyActions.shared.insert(r, into: $0) } }
            if i < 9 { it.keyEquivalent = "\(i + 1)"; it.keyEquivalentModifierMask = [] }
            m.addItem(it)
        }
        if !m.items.isEmpty { m.addItem(.separator()) }
        m.addItem(ClosureMenuItem(title: "Изменить быстрые ответы…") { [weak tab] in QuickRepliesEditor.show(profile: tab?.ref.profileID) })
        return m
    }

    /// Пункты правой кнопки в поле ввода. Ответов ещё нет — о них здесь не напоминаем.
    func customize(_ menu: NSMenu, tab: BrowserTab) {
        guard let paste = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierPaste" }), menu.items[paste].isEnabled else { return }
        var at = paste + 1
        if clipboardHasText() {
            menu.insertItem(ClosureMenuItem(title: "Напечатать из буфера") { [weak self, weak tab] in tab.map { self?.typeClipboard(into: $0) } }, at: at)
            at += 1
        }
        if !QuickReplies.available(tab.ref).isEmpty {
            menu.insertItem(.parent(String(localized: "Быстрые ответы"), self.menu(for: tab)), at: at)
        }
    }

    // MARK: - Выполнение

    func insert(_ reply: QuickReply, into tab: BrowserTab) {
        let text = QuickReplies.text(reply, for: tab.ref)
        Task { report(await PageTyper.shared.insert(text, into: tab), tab) }
    }

    func typeClipboard(into tab: BrowserTab) {
        guard !PageTyper.shared.isTyping else { PageTyper.shared.stop(); return }   // второй раз те же клавиши — остановить
        let window = tab.owner?.tabWindow(tab)
        guard let text = readClipboard(), !text.isEmpty else { Toast.show("В буфере обмена нет текста", in: window); return }
        guard text.count <= PageTyper.maxLength else {
            Toast.show("Текст длиннее \(PageTyper.maxLength) знаков — вставьте его обычным способом", in: window)
            return
        }
        Toast.show("Печатаю… Esc — остановить", in: window)
        Task { report(await PageTyper.shared.type(text, into: tab), tab) }
    }

    private func report(_ o: PageTyper.Outcome, _ tab: BrowserTab) {
        let window = tab.owner?.tabWindow(tab)
        switch o {
        case .done: break
        case .noField: Toast.show("Поставьте курсор в поле ввода на странице", in: window)
        case .secret: Toast.show("В поле пароля Kaban не печатает", in: window)
        case .stopped: Toast.show("Печать остановлена", in: window)
        case .focusLost: Toast.show("Поле ввода сменилось — печать остановлена", in: window)
        }
    }

    // MARK: - ⌘K

    /// Сами ответы — пунктами среди команд: находятся по тексту. В таблицу команд не входят, их заводит человек.
    static func quickOpenItems(scope: QuickOpenScope) -> [QuickOpenItem] {
        guard case .browser(let ref) = scope else { return [] }
        return QuickReplies.available(ref).map { r in
            QuickOpenItem(id: "reply:\(r.id.uuidString)", group: .commands, symbol: "text.bubble", title: r.title,
                          subtitle: String(localized: "Быстрый ответ"), action: .command(commandPrefix + r.id.uuidString),
                          keywords: ["ответ", "быстрый ответ", "reply", r.text])
        }
    }

    /// Выбран ответ в ⌘K: вставить в поле, где стоял курсор. false — это не ответ, а обычная команда.
    static func run(_ id: String, origin: BrowserWindowController?) -> Bool {
        guard id.hasPrefix(commandPrefix) else { return false }
        // Ответ — из списка окна, в котором искали; страница — та, где стоял курсор (вкладка или панель сайтов).
        guard let wc = origin, let tab = target(in: wc.window, fallback: wc.selectedTab),
              let r = QuickReplies.available(wc.ref).first(where: { commandPrefix + $0.id.uuidString == id }) else {
            AppFocus.beep()
            return true
        }
        wc.window?.makeKeyAndOrderFront(nil)
        shared.insert(r, into: tab)
        return true
    }

    static var quickOpenCommands: [QuickOpenCommand] {
        [QuickOpenCommand("quickReplies", String(localized: "Быстрые ответы"), "text.bubble",
                          ["быстрые ответы", "шаблоны ответов", "фразы", "quick replies", "canned responses", "snippets"]) { c in
            QuickRepliesEditor.show(profile: c.profileID) },
         QuickOpenCommand("typeClipboard", String(localized: "Напечатать из буфера"), "keyboard", keys: "⌃⌥⌘V",
                          ["печать", "вставить", "набрать", "как человек", "type", "paste as typing"], in: .browser) { c in
            guard let wc = c.origin, let tab = target(in: wc.window, fallback: wc.selectedTab) else { AppFocus.beep(); return }
            wc.window?.makeKeyAndOrderFront(nil)
            shared.typeClipboard(into: tab) },
         quietCommand(on: DoNotDisturb.shared.isOn)]
    }

    /// «Не беспокоить» — две разные команды, а не переключатель: найденная строка делает то, что на ней написано.
    /// Пока окно поиска было открыто, тишина могла кончиться сама — «Выключить» тогда не включает её до утра.
    static func quietCommand(on: Bool) -> QuickOpenCommand {
        let words = ["не беспокоить", "тишина", "тихо", "звук", "уведомления", "do not disturb", "dnd", "quiet", "mute"]
        if on {
            return QuickOpenCommand("doNotDisturb.off", String(localized: "Выключить «Не беспокоить»"), "bell", words) { _ in
                if DoNotDisturb.shared.isOn { DoNotDisturb.shared.turnOff() } }
        }
        return QuickOpenCommand("doNotDisturb", String(localized: "Не беспокоить до утра"), "moon", words) { _ in
            if !DoNotDisturb.shared.isOn { DoNotDisturb.shared.quietUntilMorning() } }
    }
}
