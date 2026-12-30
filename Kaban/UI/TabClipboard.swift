import AppKit

/// «Вставить и перейти» (правая кнопка на «+» и в адресной строке) и «Скопировать адреса всех вкладок».
/// Буфер обмена читается только по нажатию пункта: сам пункт доступен всегда и о содержимом буфера не судит.
@MainActor
enum TabClipboard {
    /// Проверки подставляют свой буфер: общий принадлежит человеку.
    static var board = NSPasteboard.general

    static var pasteTitle: String { String(localized: "Вставить и перейти") }

    // MARK: Вставить и перейти

    enum Pasted: Equatable { case text(String), empty, secret }

    /// Что вставлять: текст одной строкой. Скопированный пароль в поисковик не отправляем.
    static func pasted() -> Pasted {
        if board.types?.contains(NSPasteboard.concealedType) == true { return .secret }
        let lines = (board.string(forType: .string) ?? "").split(whereSeparator: \.isNewline)
        // Несколько строк прокси, склеенные пробелом, на строку прокси уже не похожи и ушли бы поисковику вместе с паролями:
        // каждую строку проверяем до склейки. Одна строка прокси идёт дальше — у неё свой отказ с объяснением.
        if lines.count > 1, lines.contains(where: { if case .proxyLine? = AddressParser.parse(String($0)) { true } else { false } }) { return .secret }
        let text = lines.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? .empty : .text(String(text.prefix(4000)))
    }

    static func pasteAndGo(in wc: BrowserWindowController, newTab: Bool) {
        switch pasted() {
        case .empty: Toast.show("В буфере обмена нет текста", in: wc.window)
        case .secret: Toast.show("В буфере обмена пароль — в адресную строку он не вставлен", in: wc.window)
        case .text(let text):
            if AddressParser.refusal(text) != nil { wc.navigate(input: text); return }   // отказ со своим объяснением
            wc.addressBar.tabWillSwitch(from: nil)   // набранное в строке заменяется вставленным
            guard newTab else { wc.navigate(input: text); return }
            guard let url = AddressParser.resolve(text, engine: BrowserApp.shared.settings.searchEngine) else { return }
            wc.newTab(url: url, select: true, byUser: true)
        }
    }

    // MARK: Адреса всех вкладок

    static var copyAllTitle: String { String(localized: "Скопировать адреса всех вкладок") }

    /// Адреса вкладок окна, по одному в строке, без меток отправителя (`CleanLink`; с ⌥ — как есть).
    /// Свои страницы Kaban другой программе ни к чему.
    static func addresses(_ wc: BrowserWindowController) -> [String] {
        wc.tabs.compactMap { $0.url ?? $0.pendingURL }.filter { ["http", "https", "file"].contains($0.scheme?.lowercased() ?? "") }
            .map { CleanLink.shared($0).absoluteString }
    }

    static func copyAll(from wc: BrowserWindowController?) {
        guard let wc else { AppFocus.beep(); return }
        let list = addresses(wc)
        guard !list.isEmpty else { Toast.show("В этом окне нет страниц сайтов", in: wc.window); return }
        board.clearContents()
        board.setString(list.joined(separator: "\n"), forType: .string)
        Toast.show("Скопировано адресов: \(list.count)", in: wc.window)
    }

    static var quickOpenCommands: [QuickOpenCommand] {
        [QuickOpenCommand("copyAllAddresses", copyAllTitle, "doc.on.doc",
                          ["скопировать", "адреса", "ссылки", "все вкладки", "copy", "links", "all tabs", "addresses"], in: .browser) { copyAll(from: $0.origin) }]
    }

    static func pasteItem(newTab: Bool, window: @escaping @MainActor () -> BrowserWindowController?) -> NSMenuItem {
        ClosureMenuItem(plain: pasteTitle) { if let wc = window() { pasteAndGo(in: wc, newTab: newTab) } }
    }

    /// Меню правой кнопки у «+».
    static func plusMenu(_ window: @escaping @MainActor () -> BrowserWindowController?) -> NSMenu {
        let m = NSMenu()
        m.addItem(ClosureMenuItem(plain: String(localized: "Новая вкладка")) { window()?.newTab(url: nil, select: true) })
        m.addItem(pasteItem(newTab: true, window: window))
        return m
    }
}
