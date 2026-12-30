// Мелкие части окна браузера: полоска цвета профиля, панель закладок, поиск на странице.
import AppKit
import WebKit

// MARK: - Полоска цвета профиля

/// Тонкая полоска цвета профиля под панелью окна. Рисует сама, поэтому цвет следует светлой и тёмной теме.
@MainActor
final class ProfileAccentView: NSView {
    /// nil — полоски нет («Личный», частное окно).
    var color: ProfileColor? {
        didSet {
            guard color != oldValue else { return }
            isHidden = color == nil
            needsDisplay = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        ProfileColorPalette.color(color).setFill()
        bounds.fill()
    }

    /// Полоска — украшение: щелчки проходят сквозь неё.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Панель закладок (Избранное)

/// Полоса окна с тонкой чертой снизу.
class LinedBarView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

@MainActor
final class BookmarksBarView: LinedBarView {
    weak var controller: BrowserWindowController?
    private enum Entry { case shared, folder(BookmarkFolder), bookmark(Bookmark) }
    private var entries: [Entry] = []
    private var buttons: [NSButton] = []
    private var overflow: [Int] = []   // индексы закладок, которые не влезли
    private lazy var moreButton: NSButton = {
        let b = ClosureButton(title: "»") { [weak self] sender in self?.showOverflow(from: sender) }
        b.name(String(localized: "Другие сайты из «Избранного»"))
        return b
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(moreButton)
        moreButton.isHidden = true
        BrowserApp.shared.bookmarks.onChange = { BrowserApp.shared.windows.controllers.forEach { $0.refreshBookmarksBar() } }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Что лежит в «Избранном» профиля окна — только своё: одно чтение на обновление панели (и для «показывать ли»,
    /// и для кнопок). Общие закладки идут отдельной кнопкой «Общие» (`showsShared`), а не вперемешку.
    func favoritesContent() -> (folders: [BookmarkFolder], bookmarks: [Bookmark]) {
        let app = BrowserApp.shared
        return BookmarkStore.children(of: app.bookmarks.favoritesID, in: app.bookmarks.own(in: controller?.ref.profileID))
    }

    /// Есть ли что показать в группе «Общие» этого окна.
    var showsShared: Bool { BrowserApp.shared.bookmarks.sharedGroup(in: controller?.ref.profileID) != nil }

    /// Показывать ли панель: есть своё избранное или общие закладки.
    func hasContent(_ own: (folders: [BookmarkFolder], bookmarks: [Bookmark])) -> Bool {
        !(own.bookmarks.isEmpty && own.folders.isEmpty) || showsShared
    }

    /// Что сейчас нарисовано: то же содержимое кнопки заново не собирает (панель обновляется на каждую новую вкладку).
    private var shown: [String]?
    /// Сколько раз кнопки собирались заново (для проверок).
    private(set) var rebuilds = 0

    func reload(_ given: (folders: [BookmarkFolder], bookmarks: [Bookmark])? = nil) {
        guard !isHidden else { shown = nil; return }
        let content = given ?? favoritesContent()
        let shared = showsShared
        let now = (shared ? ["shared"] : []) + content.folders.map { "f\($0.id.uuidString)\u{1}\($0.title)" }
            + content.bookmarks.prefix(60).map { "b\($0.id.uuidString)\u{1}\($0.title)\u{1}\($0.url)\u{1}\($0.folderID?.uuidString ?? "")\u{1}\($0.profileID?.uuidString ?? "")\u{1}\($0.sortOrder)" }
        if shown == now { return }
        shown = now
        rebuilds += 1
        buttons.forEach { $0.removeFromSuperview() }
        entries = (shared ? [.shared] : []) + content.folders.map(Entry.folder) + content.bookmarks.prefix(60).map(Entry.bookmark)
        buttons = entries.map { e in
            switch e {
            case .shared:
                let b = ClosureButton(title: BookmarkMenus.sharedTitle) { [weak self] sender in self?.sharedMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: sender) }
                b.image = .symbol(BookmarkMenus.sharedSymbol, BookmarkMenus.sharedTitle)
                b.imagePosition = .imageLeading
                b.imageHugsTitle = true
                b.toolTip = String(localized: "Общие закладки — видны во всех профилях")
                return b
            case .folder(let f):
                let b = ClosureButton(title: f.title) { [weak self] sender in self?.showFolder(f.id, from: sender) }
                b.image = .symbol("folder", String(localized: "Папка"))
                b.imagePosition = .imageLeading
                b.imageHugsTitle = true
                return b
            case .bookmark(let bm):
                let b = ClosureButton(title: bm.title) { [weak self] _ in self?.open(bm, newTab: NSEvent.modifierFlags.contains(.command)) }
                b.toolTip = bm.url
                b.menu = menu(for: bm)
                return b
            }
        }
        buttons.forEach { addSubview($0, positioned: .below, relativeTo: moreButton) }
        needsLayout = true
    }

    /// Раскладка вручную: что не влезло по ширине — уходит в меню «»» справа, как в Safari.
    override func layout() {
        super.layout()
        let h = bounds.height - 1
        let moreW: CGFloat = 26
        // Всё влезает — строка по центру (как в Safari); не влезает — от левого края, остаток уходит в «»».
        let widths = buttons.map { min(180, ceil($0.fittingSize.width) + 8) }
        let all = widths.reduce(0, +) + CGFloat(max(0, buttons.count - 1)) * 2
        var x: CGFloat = all <= bounds.width - 16 ? floor((bounds.width - all) / 2) : 8
        overflow = []
        for (i, b) in buttons.enumerated() {
            let w = widths[i]
            let room = bounds.width - 8 - (i == buttons.count - 1 ? 0 : moreW)
            if overflow.isEmpty && x + w <= room {
                b.isHidden = false
                b.frame = NSRect(x: x, y: 1, width: w, height: h)
                x += w + 2
            } else {
                b.isHidden = true
                overflow.append(i)
            }
        }
        moreButton.isHidden = overflow.isEmpty
        moreButton.frame = NSRect(x: bounds.width - moreW - 4, y: 1, width: moreW, height: h)
    }

    private func open(_ bm: Bookmark, newTab: Bool) {
        guard let u = URL(string: bm.url) else { return }
        if newTab { controller?.newTab(url: u, select: false, background: true, byUser: true) } else { controller?.selectedTab?.load(u, byUser: true) }
    }

    /// Меню правого щелчка по закладке.
    private func menu(for bm: Bookmark) -> NSMenu {
        let m = NSMenu()
        m.addItem(ClosureMenuItem(title: "Открыть в новой вкладке") { [weak self] in
            guard let u = URL(string: bm.url) else { return }
            self?.controller?.newTab(url: u, select: true)
        })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Изменить…") { [weak self] in BookmarkEditor.edit(bm, window: self?.window) })
        m.addItem(ClosureMenuItem(title: "Удалить") { BrowserApp.shared.bookmarks.delete(bookmark: bm.id) })
        return m
    }

    private func showOverflow(from view: NSView) {
        let m = NSMenu()
        for i in overflow {
            switch entries[i] {
            case .shared:
                m.addItem(.parent(BookmarkMenus.sharedTitle, sharedMenu(), symbol: BookmarkMenus.sharedSymbol))
            case .folder(let f):
                m.addItem(BookmarkMenus.item(f, folderMenu(f.id)))
            case .bookmark(let bm):
                m.addItem(ClosureMenuItem(plain: bm.title) { [weak self] in self?.open(bm, newTab: NSEvent.modifierFlags.contains(.command)) })
            }
        }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: view)
    }

    private func showFolder(_ id: UUID, from view: NSView) {
        folderMenu(id).popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: view)
    }

    /// Меню кнопки «Общие»: всё дерево общих закладок; страница открывается в этом окне, через его прокси.
    func sharedMenu() -> NSMenu {
        BookmarkMenus.shared(profileID: controller?.ref.profileID) { [weak self] url in
            if NSEvent.modifierFlags.contains(.command) { self?.controller?.newTab(url: url, select: false, background: true, byUser: true) }
            else { self?.controller?.selectedTab?.load(url, byUser: true) }
        } ?? NSMenu()
    }

    private func folderMenu(_ id: UUID) -> NSMenu {
        BookmarkMenus.menu(folder: id, profileID: controller?.ref.profileID) { [weak self] url in self?.controller?.selectedTab?.load(url, byUser: true) }
    }
}

@MainActor
enum BookmarkMenus {
    static var sharedTitle: String { String(localized: "Общие") }
    static let sharedSymbol = "person.2"

    /// Свои закладки окна (у частного окна — общие).
    static func menu(folder: UUID?, profileID: UUID?, open: @escaping @MainActor (URL) -> Void) -> NSMenu {
        menu(folder: folder, in: BrowserApp.shared.bookmarks.own(in: profileID), open: open)
    }

    /// Группа «Общие» одним меню: общее избранное, затем папки и закладки. nil — показывать нечего.
    static func shared(profileID: UUID?, open: @escaping @MainActor (URL) -> Void) -> NSMenu? {
        guard let v = BrowserApp.shared.bookmarks.sharedGroup(in: profileID) else { return nil }
        let m = NSMenu()
        if let fav = v.folders.first(where: \.isFavorites) {
            let inside = menu(folder: fav.id, in: v, open: open)
            if inside.items.contains(where: { $0.action != nil || $0.hasSubmenu }) {
                m.addItem(.parent(String(localized: "Избранное"), inside, symbol: "star"))
            }
        }
        let root = menu(folder: nil, in: v, open: open)
        for it in root.items where it.action != nil || it.hasSubmenu { root.removeItem(it); m.addItem(it) }
        return m
    }

    static func menu(folder: UUID?, in v: (folders: [BookmarkFolder], bookmarks: [Bookmark]), open: @escaping @MainActor (URL) -> Void) -> NSMenu {
        // Закладки читаются один раз на всё дерево: чтение на каждую папку давало сотни запросов на большом дереве.
        let folders = Dictionary(grouping: v.folders.filter { !$0.isFavorites }, by: \.parentID).mapValues { $0.sorted { $0.sortOrder < $1.sortOrder } }
        let known = Set(v.folders.map(\.id))   // закладка из невидимой профилю папки — в корне, как в `children(of:in:)`
        let marks = Dictionary(grouping: v.bookmarks) { $0.folderID.flatMap { known.contains($0) ? $0 : nil } }.mapValues { $0.sorted { $0.sortOrder < $1.sortOrder } }
        var path: Set<UUID> = []
        func build(_ id: UUID?) -> NSMenu {
            let m = NSMenu()
            if let id { path.insert(id) }
            for f in folders[id] ?? [] where !path.contains(f.id) { m.addItem(item(f, build(f.id))) }   // папка внутри себя самой не раскрывается
            if let id { path.remove(id) }
            for b in marks[id] ?? [] {
                m.addItem(ClosureMenuItem(plain: b.title) { if let u = URL(string: b.url) { open(u) } })
            }
            if m.items.isEmpty { m.addItem(NSMenuItem(title: String(localized: "Пусто"), action: nil, keyEquivalent: "")) }
            return m
        }
        return build(folder)
    }

    /// Папка закладок: пункт со значком и вложенным меню.
    static func item(_ f: BookmarkFolder, _ submenu: NSMenu) -> NSMenuItem {
        let it = NSMenuItem(title: f.title, action: nil, keyEquivalent: "")
        it.image = .symbol("folder")
        it.submenu = submenu
        return it
    }
}

// MARK: - Поиск на странице (⌘F)

@MainActor
final class FindBarView: LinedBarView, NSSearchFieldDelegate {
    weak var controller: BrowserWindowController?
    let field = NSSearchField()
    private let counter = NSTextField.label("", .systemFont(ofSize: 11), .secondaryLabelColor)
    private var lastQuery = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.placeholderString = String(localized: "Найти на странице")
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.on(self, #selector(search))
        // Названия не «Назад» и «Далее»: так зовутся кнопки истории браузера, и VoiceOver их путает.
        let prev = NSButton(image: .symbol("chevron.left", String(localized: "Предыдущее совпадение")), target: self, action: #selector(findPrev))
        let next = NSButton(image: .symbol("chevron.right", String(localized: "Следующее совпадение")), target: self, action: #selector(findNext))
        prev.toolTip = String(localized: "Предыдущее совпадение")
        next.toolTip = String(localized: "Следующее совпадение")
        let done = NSButton(title: String(localized: "Готово"), target: self, action: #selector(hide))
        field.fix(width: 260)
        place(NSStackView.row([field, counter, prev, next, done], spacing: 6, insets: NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)), trailing: 0, centerY: 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        if isHidden { if let c = controller { c.animateBars { isHidden = false } } else { isHidden = false } }
        window?.makeFirstResponder(field)
        if !field.stringValue.isEmpty { search() }
    }

    @objc func hide() {
        if !isHidden { if let c = controller { c.animateBars { isHidden = true } } else { isHidden = true } }
        counter.stringValue = ""
        if let wv = controller?.selectedTab?.webView {
            wv.evaluateJavaScript("window.getSelection().removeAllRanges()", completionHandler: nil)
            window?.makeFirstResponder(wv)
        }
    }

    func tabChanged() { if !isHidden { counter.stringValue = "" } }

    @objc func search() { find(backwards: false, restart: field.stringValue != lastQuery) }
    @objc func findNext() { find(backwards: false, restart: false) }
    @objc func findPrev() { find(backwards: true, restart: false) }

    private func find(backwards: Bool, restart: Bool) {
        guard let wv = controller?.selectedTab?.webView else { return }
        let q = field.stringValue
        lastQuery = q
        guard !q.isEmpty else { counter.stringValue = ""; return }
        let cfg = WKFindConfiguration()
        cfg.backwards = backwards
        cfg.caseSensitive = false
        cfg.wraps = true
        wv.find(q, configuration: cfg) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self, self.controller?.selectedTab?.webViewIfLoaded === wv else { return }   // ушли в другую вкладку или половину
                if !r.matchFound { self.counter.stringValue = String(localized: "Не найдено"); return }
                let url = wv.url
                Task { @MainActor in
                    let n = await Self.matchCount(of: q, in: wv)
                    // Ответ к прежней странице или к прежнему запросу счётчик не меняет.
                    guard self.controller?.selectedTab?.webViewIfLoaded === wv, wv.url == url, self.lastQuery == q else { return }
                    self.counter.stringValue = n > 0 ? String(localized: "Совпадений: \(n)") : ""
                }
            }
        }
    }

    /// Счёт совпадений. Запрос — отдельным значением и в своём мире сценариев: странице не видно, что ищут,
    /// и подменёнными `toLowerCase`/`indexOf` она счёт не испортит.
    static let countScript = "const s=String(q).toLowerCase();const t=(document.body&&document.body.innerText||'').toLowerCase();let n=0,i=0;while(s&&(i=t.indexOf(s,i))>=0){n++;i+=s.length;}return n;"

    static func matchCount(of q: String, in wv: WKWebView) async -> Int {
        (try? await wv.callAsyncJavaScript(countScript, arguments: ["q": q], in: nil, contentWorld: .defaultClient)) as? Int ?? 0
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.cancelOperation(_:)) { hide(); return true }
        if sel == #selector(NSResponder.insertNewline(_:)) {
            NSEvent.modifierFlags.contains(.shift) ? findPrev() : findNext()
            return true
        }
        return false
    }
}
