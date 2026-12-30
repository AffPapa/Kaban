import AppKit

/// «Открыть ссылку в профиле…» (⌘K и меню «Файл»): ссылка из чата или письма — сразу в нужный аккаунт, без переносов.
///
/// Адрес берётся из набранного в ⌘K, из буфера обмена или спрашивается. Буфер читается только по этому действию
/// (не фоном) и только если в нём один адрес http/https и это не скопированный пароль. Профиль выбирает человек
/// (недавние первыми, поиск по имени; маска «Скрывать имя профиля» действует). Открытие — тем же путём, что внешняя
/// ссылка: замок, чистая ссылка (`CleanLink`), обычный запуск профиля и ворота прокси — ничего не обходим.
@MainActor
enum LinkInProfile {
    // MARK: Откуда адрес

    /// Набрано в ⌘K: один адрес сайта (без схемы — https). Слова, два адреса, свои страницы, файлы и `data:` — нет.
    static func address(typed text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isWhitespace), case .url(let url)? = AddressParser.parse(t) else { return nil }
        return webOnly(url)
    }

    /// Из буфера: ровно один адрес со схемой http или https и больше ничего. Остальное — вопрос человеку.
    static func address(clipboard text: String?) -> URL? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !t.contains(where: \.isWhitespace),
              let url = URL(string: t), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return webOnly(url)
    }

    /// Буфер читается здесь и только отсюда — по явному действию. Скопированный пароль не читаем.
    static func clipboardAddress() -> URL? {
        let board = TabClipboard.board
        if board.types?.contains(NSPasteboard.concealedType) == true { return nil }
        return address(clipboard: board.string(forType: .string))
    }

    private static func webOnly(_ url: URL) -> URL? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let h = url.host, !h.isEmpty else { return nil }
        return url
    }

    // MARK: Вопрос про адрес

    /// Спросить адрес (в буфере его нет или их несколько). Подменяется в тестах.
    static var ask: @MainActor () -> String? = { askByAlert() }

    static func askByAlert() -> String? {
        let a = NSAlert(String(localized: "Открыть ссылку в профиле"), String(localized: "Вставьте один адрес сайта."),
                        buttons: [String(localized: "Дальше"), String(localized: "Отмена")])
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://"
        a.accessoryView = field
        a.window.initialFirstResponder = field
        AppFocus.activate()
        return a.confirmed() ? field.stringValue : nil
    }

    // MARK: Ход дела

    /// Из меню и из команды: адрес — из буфера или вопросом, затем выбор профиля.
    static func start(scope: QuickOpenScope, origin: BrowserWindowController?, anchor: NSWindow?, makeKey: Bool = true) {
        guard KabanLock.shared.isOpen else { return }   // запертый Kaban выбора не показывает
        guard let url = clipboardAddress() ?? ask().flatMap({ address(typed: $0) }) else { return }
        QuickOpen.showLinkPicker(url: url, scope: scope, origin: origin, anchor: anchor, makeKey: makeKey)
    }

    /// Адрес уже известен (набран в ⌘K): сразу выбор профиля.
    static func start(url: URL, scope: QuickOpenScope, origin: BrowserWindowController?, anchor: NSWindow?, makeKey: Bool = true) {
        guard KabanLock.shared.isOpen else { return }
        QuickOpen.showLinkPicker(url: url, scope: scope, origin: origin, anchor: anchor, makeKey: makeKey)
    }

    /// Открыть ссылку вкладкой в окне профиля (запустить его, если не запущен). `rememberSite` — ещё и правило
    /// «ссылки этого сайта — в этот профиль» (`LinkRules`).
    static func open(_ url: URL, profile id: UUID, rememberSite: Bool) {
        let app = BrowserApp.shared
        // Запертый Kaban ссылку не открывает: она откроется после подтверждения.
        guard KabanLock.shared.gate(nil, later: { open(url, profile: id, rememberSite: rememberSite) }) else { return }
        guard app.workingProfile(id) != nil else { app.windows.open(urls: [], in: .persistent(id)); return }   // архив: сам скажет
        if rememberSite, let site = LinkRules.commonSite([url]) { LinkRules.shared.set(site: site, profile: id) }
        app.windows.open(urls: [CleanLink.shared(url)], in: .persistent(id))   // запуск и ворота прокси — как всегда
    }
}

extension AppActions {
    /// Меню «Файл» → «Открыть ссылку в профиле…».
    @objc func openLinkInProfile(_ sender: Any?) {
        let (scope, origin, anchor) = QuickOpen.frontContext()
        LinkInProfile.start(scope: scope, origin: origin, anchor: anchor)
    }
}

extension QuickOpenSources {
    /// Профили для выбора: профиль по правилу для этого сайта, закреплённые, недавние. Имя на экране — по маске
    /// «Скрывать имя профиля», но найти можно и по настоящему имени.
    static func linkTargets(for url: URL) -> [QuickOpenItem] {
        let app = BrowserApp.shared
        let cache = ProfileListCache.shared
        let groups = cache.groupsByID
        let tags = cache.tagMap
        let numbers = cache.numbers
        let open = Set(app.windows.controllers.compactMap(\.ref.profileID))
        let rule = LinkRules.match(url, LinkRules.shared.all)
        let masked = ProfileNameMask.isOn
        let ordered = app.profiles.active.sorted { a, b in
            let ra = a.id == rule?.profile, rb = b.id == rule?.profile
            if ra != rb { return ra }
            if a.pinned != b.pinned { return a.pinned }
            return (a.lastOpenedAt ?? .distantPast) > (b.lastOpenedAt ?? .distantPast)
        }
        return ordered.enumerated().map { rank, p in
            var details: [String] = []
            if let rule, rule.profile == p.id { details.append(String(localized: "по правилу для \(rule.site)")) }
            if open.contains(p.id) { details.append(String(localized: "открыт")) }
            if !p.proxyOnly { details.append(String(localized: "без прокси")) }   // сайт увидит адрес этого Mac
            let group = p.groupID.flatMap { groups[$0]?.name } ?? ""
            if !group.isEmpty { details.append(group) }
            let number = numbers[p.id]
            var it = QuickOpenItem(id: "target:\(p.id.uuidString)", group: .target, symbol: "person.crop.circle",
                                   title: masked ? ProfileNameMask.name(.persistent(p.id)) : p.name,
                                   subtitle: details.joined(separator: " · "), badge: number.map { "#\($0)" },
                                   action: .openLink(url, p.id), keywords: [p.name, group] + (tags[p.id] ?? []), number: number,
                                   boost: rank < 8 ? Double(8 - rank) : 0, showWhenEmpty: rank < 8)
            if !masked { it.emoji = p.icon }
            return it
        }
    }
}

extension QuickOpen {
    /// Окно ⌘K в режиме «выбери профиль для ссылки»: только профили, без «Искать в интернете».
    @discardableResult
    static func showLinkPicker(url: URL, scope: QuickOpenScope, origin: BrowserWindowController?, anchor: NSWindow?, makeKey: Bool = true) -> QuickOpenPanel {
        show(scope: scope, origin: origin, anchor: anchor, makeKey: makeKey, linkURL: url)
    }
}
