// Закладка в одно нажатие (⌘D) и окошко её правки.
import AppKit

// MARK: - ⌘D: сразу в «Избранное», правка — поповером

@MainActor
enum QuickBookmark {
    static let barKey = "bookmark"

    static let privateBarKey = "bookmark.private"

    /// ⌘D: страница сразу попадает в «Избранное» профиля окна; полоска «Добавлено в избранное · Изменить».
    /// В частном окне — ничего не сохраняется: у него нет своего профиля, и закладка без профиля стала бы общей —
    /// адрес из частного окна появился бы во «Избранном» каждого профиля. Сигнал и полоска с объяснением.
    @discardableResult
    static func add(in wc: BrowserWindowController) -> Bookmark? {
        guard let t = wc.selectedTab, let u = t.url, !t.isStartPage, !t.isShowingErrorPage,
              u.scheme?.lowercased() != WebViewFactory.internalScheme else { AppFocus.beep(); return nil }
        guard !wc.ref.isPrivate, wc.ref.profileID != nil else {
            AppFocus.beep()
            wc.showInfoBar(InfoBarView(key: privateBarKey, symbol: "star.slash", tint: .secondaryLabelColor,
                                       text: String(localized: "В частном окне закладки не сохраняются"), actions: []), expireAfter: 6)
            return nil
        }
        let store = BrowserApp.shared.bookmarks
        let pid = wc.ref.profileID
        let existing = store.isBookmarked(u.absoluteString, in: pid)
        let bm = existing ?? store.add(title: t.title.isEmpty ? AddressParser.displayHost(u) : t.title, url: u.absoluteString,
                                       folderID: store.favoritesID, profileID: pid)
        // База запись могла не принять (ошибки хранилище глотает): об успехе говорим только по тому, что в ней лежит.
        guard existing != nil || isStored(bm) else {
            AppFocus.beep()
            wc.showInfoBar(InfoBarView(key: barKey, symbol: "exclamationmark.triangle", tint: .systemOrange,
                                       text: notSaved, actions: []), expireAfter: 6)
            return nil
        }
        wc.refreshBookmarksBar()
        let text = existing == nil ? String(localized: "Добавлено в избранное") : String(localized: "Уже в закладках")
        // Куда добавить, спрашивается без лишнего шага: закладка уже лежит в профиле, а «В общие» на той же полоске
        // одним нажатием делает её общей для всех профилей.
        var actions = [InfoBarAction(title: String(localized: "Изменить")) { [weak wc] in
            guard let wc else { return }
            edit(bm.id, in: wc)
        }]
        if bm.profileID != nil {
            actions.insert(InfoBarAction(title: String(localized: "В общие")) { [weak wc] in
                guard let wc else { return }
                makeShared(bm.id, in: wc)
            }, at: 0)
        }
        let bar = InfoBarView(key: barKey, symbol: "star.fill", tint: .systemYellow, text: text, detail: bm.title, actions: actions)
        wc.showInfoBar(bar, expireAfter: 6)
        return bm
    }

    /// «В общие» на полоске ⌘D: закладка профиля становится общей — её видят все профили.
    @discardableResult
    static func makeShared(_ id: UUID, in wc: BrowserWindowController) -> Bool {
        let store = BrowserApp.shared.bookmarks
        guard var bm = store.bookmarks(profile: wc.ref.profileID).first(where: { $0.id == id }), bm.profileID != nil else { return false }
        bm.profileID = nil
        store.save(bm)
        guard isStored(bm) else {
            AppFocus.beep()
            wc.showInfoBar(InfoBarView(key: barKey, symbol: "exclamationmark.triangle", tint: .systemOrange, text: notSaved, actions: []), expireAfter: 6)
            return false
        }
        wc.showInfoBar(InfoBarView(key: barKey, symbol: BookmarkMenus.sharedSymbol, tint: .controlAccentColor,
                                   text: String(localized: "Закладка стала общей — её видят все профили"), detail: bm.title,
                                   actions: [InfoBarAction(title: String(localized: "Изменить")) { [weak wc] in
                                       guard let wc else { return }
                                       edit(bm.id, in: wc)
                                   }]), expireAfter: 6)
        return true
    }

    static var notSaved: String { String(localized: "Закладка не сохранилась. Попробуйте ещё раз.") }
    static var notDeleted: String { String(localized: "Закладка не удалилась. Попробуйте ещё раз.") }

    /// Закладка лежит в базе именно такой (название, адрес, папка, чья).
    static func isStored(_ b: Bookmark) -> Bool {
        guard let now = BrowserApp.shared.bookmarks.bookmarks(profile: b.profileID).first(where: { $0.id == b.id }) else { return false }
        return now.title == b.title && now.url == b.url && now.folderID == b.folderID
    }

    static func exists(_ id: UUID, profile: UUID?) -> Bool {
        BrowserApp.shared.bookmarks.bookmarks(profile: profile).contains { $0.id == id }
    }

    /// Поповер правки у адресной строки: название, папка, «общая для всех профилей», удалить.
    static func edit(_ id: UUID, in wc: BrowserWindowController) {
        let store = BrowserApp.shared.bookmarks
        guard let bm = store.bookmarks(profile: wc.ref.profileID).first(where: { $0.id == id })
                ?? store.bookmarks(profile: nil).first(where: { $0.id == id }) else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = NSViewController()
        p.contentViewController?.view = BookmarkEditView(bookmark: bm, ref: wc.ref) { [weak wc, weak p] in p?.close(); wc?.refreshBookmarksBar() }
        guard let anchor = wc.popoverAnchor(wc.addressBar) else { return }
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }
}

@MainActor
final class BookmarkEditView: NSView {
    private var bm: Bookmark
    private let titleField: NSTextField
    private let folder = NSPopUpButton(frame: .zero, pullsDown: false)
    private let scope: NSButton
    private let done: () -> Void
    private let ownProfile: UUID?
    private let header = NSTextField.label(String(localized: "Закладка"), .boldSystemFont(ofSize: 13))
    /// Папки закладки нет среди пунктов: пока человек сам не выбрал другую, «Готово» её не меняет.
    private var folderMissing = false
    private var shownFolderIndex = -1

    /// Название папки; у одноимённых — с родителями: «Работа / Новости».
    static func path(of f: BookmarkFolder, in all: [BookmarkFolder]) -> String {
        guard all.filter({ $0.title == f.title }).count > 1 else { return f.title }
        var parts = [f.title], seen: Set<UUID> = [f.id], parent = f.parentID
        while let id = parent, !seen.contains(id), let p = all.first(where: { $0.id == id }) {
            parts.insert(p.title, at: 0); seen.insert(id); parent = p.parentID
        }
        return parts.joined(separator: " / ")
    }

    /// Выбрать папку и нажать «Готово» (для проверок); nil — папку не трогать.
    func pressDone(choosing index: Int? = nil) {
        if let index { folder.selectItem(at: index) }
        saveTapped()
    }
    var folderChoices: [(title: String, id: UUID?)] { folder.itemArray.map { ($0.title, $0.representedObject as? UUID) } }

    init(bookmark: Bookmark, ref: ProfileRef, done: @escaping () -> Void) {
        bm = bookmark
        self.done = done
        ownProfile = ref.profileID
        let app = BrowserApp.shared
        titleField = NSTextField(string: bookmark.title)
        titleField.placeholderString = String(localized: "Название")
        scope = NSButton(checkboxWithTitle: String(localized: "Общая для всех профилей"), target: nil, action: nil)
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 150))
        // Пункты — своими NSMenuItem: `addItem(withTitle:)` выбрасывает прежний пункт с тем же названием, и из двух
        // папок «Новости» оставалась одна. Одноимённые папки различаются путём.
        let folders = app.bookmarks.visible(in: ref.profileID).folders.filter { !$0.isFavorites }
        var choices: [(String, UUID?)] = [(String(localized: "★ Избранное"), app.bookmarks.favoritesID), (String(localized: "Закладки"), nil)]
        choices += folders.map { ("📁 " + Self.path(of: $0, in: folders), $0.id) }
        for (title, id) in choices {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = id
            folder.menu?.addItem(item)
        }
        if let i = folder.itemArray.firstIndex(where: { ($0.representedObject as? UUID) == bookmark.folderID }) { folder.selectItem(at: i) }
        else { folderMissing = true }   // папка этому профилю не видна (общая закладка в чужой личной папке)
        shownFolderIndex = folder.indexOfSelectedItem
        scope.state = bookmark.profileID == nil ? .on : .off
        scope.isEnabled = ref.profileID != nil
        let remove = NSButton(title: String(localized: "Удалить"), target: self, action: #selector(removeTapped))
        let ok = NSButton(title: String(localized: "Готово"), target: self, action: #selector(saveTapped))
        ok.keyEquivalent = "\r"
        let buttons = NSStackView.row([remove, NSView(), ok])
        fill(with: NSStackView.column([header, titleField, folder, scope, buttons], insets: NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)))
        fix(width: 300)
        for v in [titleField, buttons] { v.widthAnchor.constraint(equalTo: widthAnchor, constant: -28).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func saveTapped() {
        let t = titleField.stringValue.trimmingCharacters(in: .whitespaces)
        let was = bm
        if !t.isEmpty { bm.title = t }
        if !folderMissing || folder.indexOfSelectedItem != shownFolderIndex { bm.folderID = folder.selectedItem?.representedObject as? UUID }
        if scope.isEnabled { bm.profileID = scope.state == .on ? nil : ownProfile }
        BrowserApp.shared.bookmarks.save(bm)
        // Запись не прошла — окошко остаётся с введённым: «Готово» не должно выглядеть успехом.
        guard QuickBookmark.isStored(bm) else { bm = was; fail(QuickBookmark.notSaved); return }
        done()
    }

    @objc private func removeTapped() {
        BrowserApp.shared.bookmarks.delete(bookmark: bm.id)
        guard !QuickBookmark.exists(bm.id, profile: bm.profileID) else { fail(QuickBookmark.notDeleted); return }
        done()
    }

    /// Строка об отказе записи (и для проверок).
    private(set) var problem: String?
    private func fail(_ text: String) {
        problem = text
        AppFocus.beep()
        header.stringValue = text
        header.textColor = .systemOrange
    }
}
