// Заметки в окне: где показаны (колонка панели сайтов), какой раздел и какая заметка открыты, значок на полосе,
// команды меню и ⌘K, пункт «В заметку» меню страницы, вопрос о заметках при удалении профиля, слова.
// Заметки профиля показываются только в окне своего профиля; в частном окне — только общие.
import AppKit
import Combine
import WebKit

/// Состояние заметок одного окна.
@MainActor
final class NotesWindowState: ObservableObject {
    let ref: ProfileRef
    /// Какой раздел показан: общие или заметки этого профиля.
    @Published var scope: NoteScope { didSet { if scope != oldValue { NotesPlace.remember(scope) } } }
    /// Открытая в редакторе заметка; nil — список.
    @Published private(set) var open: NoteID?
    /// Текст открытой заметки. Окно держит его, пока заметка показана; у всех окон он один (`NoteDocuments`).
    private(set) var document: NoteDocument?
    @Published var query = ""
    /// Заметки, найденные по тексту (название и выдержку список сверяет сам).
    @Published private(set) var hits: Set<UUID>?
    /// По какому запросу и в каком разделе искали `hits`: находки прежнего запроса новому не показываются.
    private var hitsFor: (query: String, scope: NoteScope)?

    /// Заметка найдена по тексту — именно по этому запросу в показанном разделе.
    func found(_ id: UUID, query: String) -> Bool {
        hitsFor?.query == query && hitsFor?.scope == scope && hits?.contains(id) == true
    }

    /// Поиск по тексту заметок раздела. Находки прежнего запроса убираются сразу, а не когда дочитаются файлы;
    /// `pause` — выждать перед чтением (набор запроса по букве). Зовут на каждую смену запроса, раздела и списка.
    func search(_ raw: String, pause: UInt64 = 0) async {
        let q = raw.trimmingCharacters(in: .whitespaces), scope = scope
        if hitsFor?.query != q || hitsFor?.scope != scope { hitsFor = (q, scope); hits = nil }
        guard q.count >= 2 else { return }
        if pause > 0 { try? await Task.sleep(nanoseconds: pause) }
        if Task.isCancelled { return }
        let got = await NoteStore.shared.search(q, in: scope)
        if !Task.isCancelled, hitsFor?.query == q, hitsFor?.scope == scope { hits = got }
    }
    /// Редактор только что открыт для новой заметки — курсор сразу в нём.
    var focusEditor = false
    weak var editor: NoteTextView?
    /// Окно колонки — для «Вернуть» на плашке.
    var window: () -> NSWindow? = { nil }

    init(ref: ProfileRef) {
        self.ref = ref
        let all = Self.scopes(of: ref)
        scope = all.count > 1 && UserDefaults.standard.string(forKey: NotesPlace.sectionKey) == "profile" ? all[1] : .shared
    }

    /// Разделы, которые это окно вправе показывать. Заметки чужого профиля сюда не попадают никогда.
    static func scopes(of ref: ProfileRef) -> [NoteScope] { ref.profileID.map { [.shared, .profile($0)] } ?? [.shared] }
    var scopes: [NoteScope] { Self.scopes(of: ref) }

    /// Открыть заметку в редакторе. Чужую (другого профиля) — отказ.
    @discardableResult
    func show(_ id: NoteID?, focus: Bool = false) -> Bool {
        if let id {
            guard scopes.contains(id.scope), NoteStore.shared.card(id) != nil else { return false }
            scope = id.scope
        }
        focusEditor = focus
        guard id != open else { return true }
        let old = document
        document = id.flatMap(NoteDocuments.shared.retain)
        if id != nil, document == nil { document = old; return false }   // не прочиталась — остаёмся где были
        open = id
        old.map { NoteDocuments.shared.release($0, window: window()) }
        return true
    }

    /// Заметку удалили или перенесли (из любого окна): здесь она больше не открыта.
    func forget(_ gone: (NoteID) -> Bool) {
        if let open, gone(open) { show(nil) }
    }
}

@MainActor
final class NotesPlace: ObservableObject {
    static let shared = NotesPlace()
    static let minWidth: CGFloat = 320, usualWidth: CGFloat = 380
    static let widthKey = "notes.columnWidth", sectionKey = "notes.section"

    private var states: [ObjectIdentifier: (window: WeakBrowserWindow, state: NotesWindowState)] = [:]
    private var watch: AnyCancellable?
    private var quit: [NSObjectProtocol] = []
    private var stale = false

    init() {
        // Копии заметок, которые тащили в Finder, не лежат во временной папке дольше работы программы.
        NoteTransfer.cleanDragFiles()
        quit = NotificationCenter.watch([NSApplication.willTerminateNotification]) { NoteTransfer.cleanDragFiles() }
        // В колонку поставили страницу панели — заметки из неё уходят (страница главнее: её открыли последней).
        watch = WorkChatsModel.shared.objectWillChange.merge(with: ProfileSidePages.shared.objectWillChange).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.stale, !self.states.isEmpty else { return }
                self.stale = true
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.settle() } }
            }
        }
    }

    static func remember(_ scope: NoteScope) { UserDefaults.standard.set(scope == .shared ? "shared" : "profile", forKey: sectionKey) }

    private func hasPage(_ wc: BrowserWindowController) -> Bool {
        WorkChatsModel.shared.page(in: wc) != nil || ProfileSidePages.shared.page(in: wc) != nil
    }

    private func settle() {
        stale = false
        let before = states.count
        let alive = states.filter { $0.value.window.value.map { $0.sidePanel != nil && !hasPage($0) } ?? false }
        states.filter { alive[$0.key] == nil }.forEach { $0.value.state.show(nil) }   // заметка сохраняется и отпускается
        states = alive
        if states.count != before {
            objectWillChange.send()
            BrowserApp.shared.windows.controllers.forEach { $0.sideStrip?.tools?.needsDisplay = true; $0.layoutSidePanel() }
        }
    }

    /// Заметки, показанные в колонке окна; nil — в колонке страница панели или колонки нет.
    func state(in wc: BrowserWindowController) -> NotesWindowState? {
        guard wc.sidePanel != nil, let s = states[ObjectIdentifier(wc)], s.window.value === wc, !hasPage(wc) else { return nil }
        return s.state
    }

    func isShown(in wc: BrowserWindowController) -> Bool { state(in: wc) != nil }

    /// Показать заметки в колонке окна. nil — в колонке идёт звонок или видео на весь экран (человеку сказано).
    @discardableResult
    func open(in wc: BrowserWindowController) -> NotesWindowState? {
        if let s = state(in: wc) { return s }
        guard ProfileSidePages.shared.close(in: wc), WorkChatsModel.shared.close(in: wc) else { return nil }
        let s = NotesWindowState(ref: wc.ref)
        s.window = { [weak wc] in wc?.window }
        states[ObjectIdentifier(wc)] = (WeakBrowserWindow(wc), s)
        wc.openSideColumn()
        NoteStore.shared.sync(.shared)
        s.scopes.dropFirst().forEach(NoteStore.shared.sync)
        objectWillChange.send()
        wc.layoutSidePanel()
        wc.sideStrip?.tools?.needsDisplay = true
        return s
    }

    /// Значок «Заметки»: показать; показаны — закрыть колонку.
    func toggle(in wc: BrowserWindowController) {
        if isShown(in: wc) { wc.closeSideColumnAsked() } else { open(in: wc) }
    }

    /// Колонку закрыли или окно закрывается.
    func leave(_ wc: BrowserWindowController) {
        guard let s = states.removeValue(forKey: ObjectIdentifier(wc)) else { return }
        s.state.show(nil)
        NoteDocuments.shared.flushAll()
        objectWillChange.send()
        wc.sideStrip?.tools?.needsDisplay = true
    }

    /// Заметки больше нет под этим номером — закрыть её во всех окнах, где она открыта.
    func forget(_ gone: (NoteID) -> Bool) { states.values.forEach { $0.state.forget(gone) }; NotesPult.shared.state.forget(gone) }

    /// Ширина колонки с заметками (своя, отдельно от страниц); nil — в колонке не заметки.
    func width(in wc: BrowserWindowController) -> CGFloat? {
        guard isShown(in: wc) else { return nil }
        let w = CGFloat(UserDefaults.standard.double(forKey: Self.widthKey))
        return w == 0 ? Self.usualWidth : min(max(w, Self.minWidth), SidePanel.maxWidth)
    }

    func setWidth(_ w: CGFloat, in wc: BrowserWindowController) -> Bool {
        guard isShown(in: wc) else { return false }
        UserDefaults.standard.set(Double(min(max(w, Self.minWidth), SidePanel.maxWidth)), forKey: Self.widthKey)
        return true
    }

    // MARK: Новая заметка и «В заметку»

    /// Новая заметка в разделе, который показан в окне (⌃⌘N, ⌘K, кнопка): колонка открывается, курсор — в тексте.
    @discardableResult
    func newNote(in wc: BrowserWindowController, text: String = "") -> NoteID? {
        guard !NoteStore.shared.isLocked(), let s = open(in: wc) else { return nil }
        do {
            let id = try NoteStore.shared.create(in: s.scope, text: text)
            s.query = ""
            s.show(id, focus: true)
            return id
        } catch {
            Toast.show(verbatim: NoteWords.refusal(error as? NoteError ?? .failed), in: wc.window, isError: true)
            return nil
        }
    }

    /// Кусок страницы для заметки: цитата и строка с названием и адресом страницы. Адрес — без меток слежки.
    static func clipping(_ text: String, title: String, url: URL?) -> String {
        let quote = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return quote + "\n" }
        let clean = CleanLink.clean(url).absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29").replacingOccurrences(of: " ", with: "%20")
        var name = title.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        if name.isEmpty { name = url.host ?? clean }
        name = name.replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        return quote + "\n\n[" + String(name.prefix(120)) + "](" + clean + ")\n"
    }

    /// «В заметку»: в открытую в этом окне заметку — только если она из того же раздела, что и вкладка (`scope`):
    /// из окна профиля А выделенное не дописывается в ОБЩУЮ заметку, видимую в окнах других профилей и частном (решение
    /// 27.12.2026). Раздел другой — создаётся заметка в разделе вкладки. Плашка называет, куда легло. В окне профиля —
    /// заметка этого профиля, в частном окне и из общей страницы панели — общая. Возвращает заметку, куда легло.
    @discardableResult
    func clip(_ text: String, title: String, url: URL?, scope: NoteScope, in wc: BrowserWindowController?) -> NoteID? {
        guard !NoteStore.shared.isLocked(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let piece = Self.clipping(text, title: title, url: url)
        if let wc, let s = state(in: wc), let id = s.open, id.scope == scope, let doc = NoteDocuments.shared.existing(id) {
            guard doc.append(piece) else { Toast.show(verbatim: NoteWords.refusal(.tooLong), in: wc.window, isError: true); return nil }
            let name = NoteStore.shared.card(id).map(NoteWords.title) ?? NoteWords.title(doc)
            Toast.show(verbatim: NoteWords.added(to: name, scope: scope), in: wc.window)
            return id
        }
        var head = title.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        if head.isEmpty { head = url?.host ?? String(localized: "Со страницы") }
        do {
            let id = try NoteStore.shared.create(in: scope, text: "# " + String(head.prefix(120)) + "\n\n" + piece)
            let words = NoteWords.saved(scope: scope)
            Toast.show(verbatim: words, in: wc?.window, action: wc.map { wc in Toast.Action(String(localized: "Открыть")) { [weak wc] in
                if let wc, let s = NotesPlace.shared.open(in: wc) { s.show(id) }
            } })
            return id
        } catch {
            Toast.show(verbatim: NoteWords.refusal(error as? NoteError ?? .failed), in: wc?.window, isError: true)
            return nil
        }
    }

    /// Пункт «В заметку» в меню правой кнопки страницы — когда на странице выделен текст.
    static func customize(_ menu: NSMenu, tab: BrowserTab) {
        guard let copy = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierCopy" }), !NoteStore.shared.isLocked() else { return }
        let item = ClosureMenuItem(plain: String(localized: "В заметку")) { [weak tab] in
            guard let tab, let wv = tab.webViewIfLoaded else { return }
            let wc = BrowserApp.shared.windows.controllers.first { $0.window === wv.window }
            // Заметка профиля — только из вкладки профиля; общая страница панели и частное окно пишут в общие.
            let scope: NoteScope = tab.ref.profileID.map { .profile($0) } ?? .shared
            // Название и адрес — на миг команды. Пока шёл ответ, вкладка ушла на другую страницу — выделение уже не
            // оттуда, откуда адрес: такой кусок не сохраняется.
            let title = tab.title, url = tab.url
            wv.evaluateJavaScript("String(window.getSelection())", in: nil, in: .defaultClient) { [weak tab] result in
                MainActor.assumeIsolated {
                    guard case .success(let v) = result, let text = v as? String, tab?.url == url else { return }
                    NotesPlace.shared.clip(text, title: title, url: url, scope: scope, in: wc)
                }
            }
        }
        item.identifier = NSUserInterfaceItemIdentifier("kaban.toNote")
        menu.insertItem(item, at: copy + 1)
    }

    /// Нажали ссылку в заметке: по общим правилам ссылок (`NoteLinkRoute`) — вкладкой этого окна или в профиле по правилу.
    @discardableResult
    static func openLink(_ url: URL, in wc: BrowserWindowController?) -> NoteLinkRoute {
        guard let wc else { return .refused }
        let route = NoteLinkRoute.decide(url, from: wc.ref, locked: NoteStore.shared.isLocked(), rules: LinkRules.shared.all,
                                         active: Set(BrowserApp.shared.profiles.active.map(\.id)))
        switch route {
        case .here(let clean): wc.newTab(url: clean, select: true, byUser: true)
        case .elsewhere(let clean): BrowserApp.shared.openExternal(urls: [clean])
        case .refused: break
        }
        return route
    }

    // MARK: ⌘K

    static let commandPrefix = "note.open."

    static var quickOpenCommands: [QuickOpenCommand] {
        typealias W = BrowserWindowController
        let words = ["заметки", "заметка", "записать", "блокнот", "markdown", "notes", "note", "memo", "notepad"]
        // Из окна профиля — колонка заметок этого окна; из пульта — раздел пульта «Заметки» (общие заметки).
        return [QuickOpenCommand("notes", String(localized: "Заметки"), "note.text", words) { c in
                    if c.origin != nil { c.send(#selector(W.toggleNotes(_:))) } else { ControlCenter.show(.notes) } },
                QuickOpenCommand("notes.new", String(localized: "Новая заметка"), "square.and.pencil", keys: "⌃⌘N", words + ["новая", "быстрая", "new", "quick"]) { c in
                    if c.origin != nil { c.send(#selector(W.quickNote(_:))) } else { NotesHome.new() } }]
    }

    /// Заметки в поиске ⌘K: общие — в любом окне браузера, заметки профиля — только в окне этого профиля.
    static func quickOpenItems(scope: QuickOpenScope, limit: Int = 500) -> [QuickOpenItem] {
        // В пульте — общие заметки (откроются в разделе «Заметки»); заметки профилей — только в окнах своих профилей.
        let scopes: [NoteScope] = if case .browser(let ref) = scope { NotesWindowState.scopes(of: ref) } else { [.shared] }
        return scopes.flatMap { sc in
            NoteStore.shared.list(sc).filter { !$0.archived }.prefix(limit).map { c in
                QuickOpenItem(id: "note:\(c.id.id.uuidString)", group: .materials, symbol: "note.text", title: NoteWords.title(c),
                              subtitle: sc == .shared ? String(localized: "Заметка · общая") : String(localized: "Заметка · этот профиль"),
                              action: .command(commandPrefix + (sc == .shared ? "s." : "p.") + c.id.id.uuidString),
                              keywords: ["заметка", "note", c.preview], searchSubtitle: false,
                              ownerID: sc == .shared ? nil : scope.dataProfileID, modified: c.modified)
            }
        }
    }

    /// Выбрана заметка в ⌘K. false — это не заметка, а обычная команда.
    static func run(_ id: String, origin: BrowserWindowController?) -> Bool {
        guard id.hasPrefix(commandPrefix) else { return false }
        let rest = id.dropFirst(commandPrefix.count)
        guard let note = UUID(uuidString: String(rest.dropFirst(2))) else { AppFocus.beep(); return true }
        guard let wc = origin else {   // выбрано в пульте: общая заметка открывается в его разделе
            if !rest.hasPrefix("s.") || !NotesHome.open(NoteID(scope: .shared, id: note)) { AppFocus.beep() }
            return true
        }
        // Раздел берётся из окна, а не из строки команды: заметка профиля откроется только в окне своего профиля.
        let scope: NoteScope? = rest.hasPrefix("s.") ? .shared : wc.ref.profileID.map { .profile($0) }
        guard let scope, let s = shared.open(in: wc), s.show(NoteID(scope: scope, id: note)) else { AppFocus.beep(); return true }
        wc.window?.makeKeyAndOrderFront(nil)
        return true
    }
}

extension BrowserWindowController {
    /// Вид → «Заметки» и ⌘K: показать заметки в колонке или закрыть её.
    @objc func toggleNotes(_ sender: Any?) { NotesPlace.shared.toggle(in: self) }
    /// Вид → «Новая заметка» (⌃⌘N).
    @objc func quickNote(_ sender: Any?) { NotesPlace.shared.newNote(in: self) }
}

/// Значок «Заметки» над страницами панели: встроенная вещь, не страница — её нельзя удалить или перетащить.
@MainActor
final class NotesStripButton: NSView {
    static let height: CGFloat = SidePanelStrip.topGap + SidePanelStrip.cellHeight + 5
    private weak var controller: BrowserWindowController?
    private var hovered = false
    private var area: NSTrackingArea?

    init(controller: BrowserWindowController) {
        self.controller = controller
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = String(localized: "Заметки")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var isOpen: Bool { controller.map(NotesPlace.shared.isShown(in:)) ?? false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        NSRect(x: 9, y: bounds.height - 1, width: bounds.width - 18, height: 1).fill()   // ниже — страницы панели
        let size = SidePanelStrip.iconSize, open = isOpen
        let box = NSRect(x: (bounds.width - size) / 2, y: SidePanelStrip.topGap + (SidePanelStrip.cellHeight - size) / 2, width: size, height: size)
        if open || hovered {
            (open ? NSColor.controlAccentColor.withAlphaComponent(0.20) : NSColor.labelColor.withAlphaComponent(0.08)).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: -4, dy: -4), xRadius: 8, yRadius: 8).fill()
        }
        if open {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: 1, y: box.midY - 9, width: 3, height: 18), xRadius: 1.5, yRadius: 1.5).fill()
        }
        let conf = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium).applying(.init(paletteColors: [open ? .controlAccentColor : .secondaryLabelColor]))
        if let g = NSImage(systemSymbolName: "note.text", accessibilityDescription: nil)?.withSymbolConfiguration(conf) {
            g.draw(in: NSRect(x: box.midX - g.size.width / 2, y: box.midY - g.size.height / 2, width: g.size.width, height: g.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(a)
        area = a
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        var inside = true
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            inside = bounds.contains(convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp { break }
        }
        if inside { press() }
    }

    func press() {
        if let controller { NotesPlace.shared.toggle(in: controller) }
        needsDisplay = true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { isOpen ? String(localized: "Заметки") + ", " + String(localized: "открыта") : String(localized: "Заметки") }
    override func accessibilityPerformPress() -> Bool { press(); return true }
}

/// Удаление профиля навсегда: что делать с его заметками.
@MainActor
enum NotesFarewell {
    enum Answer { case delete, keep, cancel }

    /// Вопрос человеку (в тестах подменяется). Число — сколько заметок у удаляемых профилей.
    static var ask: @MainActor (Int) -> Answer = { count in
        let a = NSAlert()
        a.messageText = String(localized: "У профиля есть заметки: \(count). Что с ними сделать?")
        a.informativeText = String(localized: "Заметки профиля удаляются вместе с ним — навсегда, как куки и пароли, корзины нет. Их можно оставить: тогда они станут общими и будут видны во всех окнах.")
        a.alertStyle = .warning
        let del = a.addButton(withTitle: String(localized: "Удалить заметки"))
        a.addButton(withTitle: String(localized: "Оставить как общие"))
        a.addButton(withTitle: String(localized: "Отмена")).keyEquivalent = "\u{1b}"
        del.hasDestructiveAction = true
        del.keyEquivalent = ""
        switch a.runModal() {
        case .alertFirstButtonReturn: return .delete
        case .alertSecondButtonReturn: return .keep
        default: return .cancel
        }
    }

    /// Не все заметки перенеслись (в тестах подменяется): названия оставшихся.
    static var refuse: @MainActor ([String]) -> Void = { titles in
        let a = NSAlert()
        a.messageText = String(localized: "Не все заметки перенесены: осталось \(titles.count)")
        let list = titles.prefix(5).map { "• " + $0 }.joined(separator: "\n") + (titles.count > 5 ? "\n…" : "")
        a.informativeText = list + "\n\n" + String(localized: "Профиль не удалён, оставшиеся заметки лежат в нём. Проверьте свободное место на диске и повторите удаление — перенос продолжится.")
        a.alertStyle = .warning
        a.addButton(withTitle: String(localized: "Понятно"))
        a.runModal()
    }

    /// Папку заметок профиля не удалось прочитать (в тестах подменяется): сколько в ней заметок, неизвестно.
    static var unreadable: @MainActor () -> Void = {
        let a = NSAlert()
        a.messageText = String(localized: "Заметки профиля не удалось прочитать")
        a.informativeText = String(localized: "Профиль не удалён: неизвестно, есть ли в нём заметки. Проверьте диск и повторите удаление.")
        a.alertStyle = .warning
        a.addButton(withTitle: String(localized: "Понятно"))
        a.runModal()
    }

    /// Перед удалением профилей навсегда. false — человек передумал: ничего не удаляется.
    static func settle(_ profiles: [UUID]) -> Bool {
        // «Папка не читается» — не «заметок нет»: с таким ответом профиль не удаляется, иначе пропали бы все его заметки.
        guard profiles.allSatisfy({ NoteStore.shared.listing(.profile($0)) != nil }) else { unreadable(); return false }
        let withNotes = profiles.filter { NoteStore.shared.count(.profile($0)) > 0 }
        guard !withNotes.isEmpty else { return true }
        switch ask(withNotes.reduce(0) { $0 + NoteStore.shared.count(.profile($1)) }) {
        case .cancel: return false
        case .keep:
            // Результат переноса проверяется: что не перенеслось, остаётся в профиле, и удалять профиль рано.
            let kept = withNotes.map { NoteStore.shared.keepAsShared(profile: $0) }, left = kept.flatMap(\.left)
            guard !kept.contains(where: \.unread) else { unreadable(); return false }
            guard left.isEmpty else {
                refuse(left.map { NoteStore.shared.card($0).map(NoteWords.title) ?? String(localized: "Без названия") })
                return false
            }
        case .delete: break
        }
        return true
    }
}

/// Слова заметок.
@MainActor
enum NoteWords {
    static var limitText: String { String(localized: "200 тысяч знаков") }

    static func refusal(_ e: NoteError) -> String {
        switch e {
        case .tooLong: String(localized: "Заметка не может быть длиннее 200 тысяч знаков — разделите её на две")
        case .tooMany: String(localized: "В разделе уже 2000 заметок — удалите или экспортируйте лишние")
        case .locked: String(localized: "Kaban заперт")
        case .unreadable: String(localized: "Заметку не удалось прочитать")
        case .failed: String(localized: "Не удалось записать заметку: проверьте свободное место на диске")
        }
    }

    /// Плашка «В заметку»: в какую заметку и в какой раздел легло.
    static func added(to name: String, scope: NoteScope) -> String {
        String(localized: "В заметку «\(name)» · \(section(scope))")
    }

    static func saved(scope: NoteScope) -> String {
        scope == .shared ? String(localized: "Сохранено в общие заметки") : String(localized: "Сохранено в заметки этого профиля")
    }

    static func title(_ d: NoteDocument) -> String { d.title }

    static func title(_ c: NoteCard) -> String { c.title.isEmpty ? String(localized: "Без названия") : c.title }
    static func section(_ s: NoteScope) -> String { s == .shared ? String(localized: "Общие") : String(localized: "Этого профиля") }
    static func whose(_ s: NoteScope) -> String { s == .shared ? String(localized: "Общая заметка — видна во всех окнах") : String(localized: "Заметка этого профиля") }

    static func color(_ c: NoteColor) -> String {
        switch c {
        case .red: String(localized: "Красный")
        case .orange: String(localized: "Оранжевый")
        case .yellow: String(localized: "Жёлтый")
        case .green: String(localized: "Зелёный")
        case .blue: String(localized: "Синий")
        case .purple: String(localized: "Фиолетовый")
        }
    }

    /// Значок кнопки «Цвет-метка»: палитра, пока цвета нет (пустой кружок никто не понимал, U9), и цветной кружок, когда выбран.
    static func colorSymbol(_ c: NoteColor?) -> String { c == nil ? "paintpalette" : "circle.fill" }

    static func nsColor(_ c: NoteColor) -> NSColor {
        switch c {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        }
    }

    /// Дата на карточке: сегодня — время, вчера — «Вчера», в этом году — «12 дек.», раньше — с годом.
    static func date(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current, f = DateFormatter()
        if cal.isDate(d, inSameDayAs: now) { f.dateStyle = .none; f.timeStyle = .short; return f.string(from: d) }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(d, inSameDayAs: y) { return String(localized: "Вчера") }
        f.setLocalizedDateFormatFromTemplate(cal.component(.year, from: d) == cal.component(.year, from: now) ? "dMMM" : "dMMMyyyy")
        return f.string(from: d)
    }
}
