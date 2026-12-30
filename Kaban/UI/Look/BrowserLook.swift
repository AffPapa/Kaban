import AppKit

/// Вид окна браузера: что из него запоминается, как вернуть прежним и как отменить возврат.
@MainActor
enum BrowserLook {
    /// Весь вид, который меняет AA3: тема, страница новой вкладки, панель избранного, кнопки панели инструментов.
    struct Snapshot: Equatable {
        var theme: AppTheme = .system
        var startPage = StartPageLayout()
        var bookmarksBar = false
        /// nil — открытых окон браузера не было и панель мы не читали.
        var toolbar: [String]?
        /// Подписи под кнопками («Значок и текст» в листе настройки); nil — как у `toolbar`.
        var labels: Bool?
    }

    static func snapshot() -> Snapshot {
        Snapshot(theme: .current, startPage: .current, bookmarksBar: BrowserApp.shared.settings.showBookmarksBar,
                 toolbar: anyToolbar.map { $0.items.map(\.itemIdentifier.rawValue) }, labels: anyToolbar.map { $0.displayMode != .iconOnly })
    }

    /// Есть что возвращать.
    static var isChanged: Bool {
        var s = snapshot()
        if s.toolbar == BrowserToolbar.defaultIdentifiers.map(\.rawValue) { s.toolbar = nil }
        if s.labels == false { s.labels = nil }
        return s != Snapshot()
    }

    /// «Вернуть вид как был»: значения свежей установки. Возвращает прежний вид — его принимает `restore` («Вернуть»).
    @discardableResult
    static func reset() -> Snapshot {
        let was = snapshot()
        replacedByPending = nil
        set(Snapshot(toolbar: BrowserToolbar.defaultIdentifiers.map(\.rawValue), labels: false))
        return was
    }

    /// Сброс делали без окон браузера — прежней панели в снимке нет. Если с тех пор окно открылось и отложенный сброс
    /// её переставил, прежнюю расстановку запомнил `toolbarReady`: «Вернуть» отдаёт её.
    static func restore(_ s: Snapshot) {
        var s = s
        if s.toolbar == nil, let was = replacedByPending { s.toolbar = was.ids; s.labels = was.labels }
        replacedByPending = nil
        set(s)
    }

    /// Панель первого окна, какой она была до отложенного сброса (кнопки и подписи).
    private(set) static var replacedByPending: (ids: [String], labels: Bool)?

    private static func set(_ s: Snapshot) {
        AppTheme.current = s.theme
        StartPageLayout.current = s.startPage
        setBookmarksBar(s.bookmarksBar)
        setToolbar(s.toolbar)
        if let on = s.labels {
            for w in BrowserApp.shared.windows.controllers { w.window?.toolbar?.displayMode = on ? .iconAndLabel : .iconOnly }
        }
    }

    static func setBookmarksBar(_ on: Bool) {
        guard BrowserApp.shared.settings.showBookmarksBar != on else { return }
        BrowserApp.shared.settings.showBookmarksBar = on
        BrowserApp.shared.windows.controllers.forEach { $0.updateChrome() }
    }

    // MARK: Панель инструментов

    /// Панель у всех окон одна на вид: расстановку хранит и разносит по окнам сама macOS.
    private static var anyToolbar: NSToolbar? { frontWindow?.toolbar }
    /// Окно, в котором покажется лист настройки: рабочее, иначе любое открытое.
    static var frontWindow: NSWindow? {
        let all = BrowserApp.shared.windows.controllers.compactMap(\.window).filter { $0.toolbar != nil }
        return all.first(where: \.isMainWindow) ?? all.first
    }

    /// Расстановка, которую ждёт ближайшее окно: когда её меняли, ни одного окна браузера не было.
    static let pendingToolbarKey = "look.toolbar.pending"

    private static func setToolbar(_ ids: [String]?) {
        guard let toolbar = anyToolbar else { BrowserApp.shared.database.setJSON(pendingToolbarKey, ids); return }
        BrowserApp.shared.database.setJSON(pendingToolbarKey, [String]?.none)
        if let ids { BrowserToolbar.arrange(toolbar, ids.map { .init($0) }) }
    }

    /// Новое окно браузера: применить отложенное.
    static func toolbarReady(_ toolbar: NSToolbar) {
        guard let ids: [String] = BrowserApp.shared.database.json(pendingToolbarKey) else { return }
        BrowserApp.shared.database.setJSON(pendingToolbarKey, [String]?.none)
        replacedByPending = (toolbar.items.map(\.itemIdentifier.rawValue), toolbar.displayMode != .iconOnly)
        BrowserToolbar.arrange(toolbar, ids.map { .init($0) })
        toolbar.displayMode = .iconOnly   // откладывается только возврат обычного вида
    }

    /// Окно, в котором настраивают панель; ни одного не открыто — откроется окно профиля.
    static func toolbarWindow() -> NSWindow? {
        if frontWindow == nil { BrowserApp.shared.windows.openWindow(profile: nil, urls: []) }
        return frontWindow
    }

    /// Системный лист «Настроить панель инструментов» в окне браузера.
    static func customizeToolbar() {
        guard let w = toolbarWindow() else { AppFocus.beep(); return }
        if let wc = w.windowController as? BrowserWindowController { KabanLock.shared.present(wc) }
        w.runToolbarCustomizationPalette(nil)
    }

    // MARK: Страница новой вкладки

    /// Открытые новые вкладки перерисовываются сразу. Сайты и остальные свои страницы не трогаем.
    static func reloadStartPages() {
        for t in BrowserApp.shared.windows.controllers.flatMap(\.tabs) where t.isStartPage { t.webViewIfLoaded?.reload() }
    }

    static var quickOpenCommands: [QuickOpenCommand] {
        [QuickOpenCommand("customizeToolbar", String(localized: "Настроить панель инструментов…"), "slider.horizontal.3",
                          ["кнопки", "панель", "окно браузера", "toolbar", "customize"], in: .browser) { _ in customizeToolbar() }]
            + AppTheme.allCases.map { t in
                QuickOpenCommand("theme.\(t.rawValue)", String(localized: "Тема Kaban: \(t.title)"), t.systemImage,
                                 ["тема", "тёмная тема", "светлая тема", "оформление", "theme", "dark mode", "appearance"]) { _ in
                    AppTheme.current = t
                    SettingsLive.shared.changed()
                }
            }
    }
}
