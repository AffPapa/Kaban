// Дерево закладок одного набора в пульте: строки с раскрытием, перетаскивание, меню, листы правки, отмена.
import AppKit
import SwiftUI

struct BookmarkTreeView: View {
    /// nil — общие закладки, иначе — закладки профиля.
    let set: UUID?
    let query: String
    @ObservedObject private var scope = BookmarkScope.shared
    @State private var expanded: Set<UUID> = []
    @State private var selection: Set<UUID> = []
    @State private var form: BookmarkForm?
    @State private var pick: BookmarkProfilePick?
    @State private var stamp = 0
    @Environment(\.undoManager) private var undo

    static let dragPrefix = "kaban-bookmark:"

    /// Профиль, в котором открывать: у закладок профиля — он сам, у общих — выбранный в панели раздела.
    @MainActor private var openTarget: UUID { self.set ?? scope.target }

    var body: some View {
        let _ = stamp
        let content = BookmarkActions.store.set(set)
        let rows = BookmarkTree.rows(content, expanded: expanded, query: query)
        let searching = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let empty = BookmarkTree.isEmpty(content)
        List(selection: $selection) {
            if !empty {
                ForEach(rows) { node in
                    row(node, searching: searching)
                        .tag(node.id)
                        .draggable(Self.dragPrefix + node.id.uuidString)
                        .dropDestination(for: String.self) { items, _ in drop(items, on: node, content) }
                }
            }
        }
        .contextMenu(forSelectionType: UUID.self) { ids in menu(ids, content) } primaryAction: { ids in primary(ids, content) }
        .onDeleteCommand { delete(selection, content) }
        .onKeyPress(.rightArrow) { fold(false, rows) }
        .onKeyPress(.leftArrow) { fold(true, rows) }
        .overlay {
            if empty || rows.isEmpty {
                EmptyPane(set == nil ? "Общих закладок пока нет" : "Закладок нет", "bookmark",
                          set == nil ? "Общие закладки видны во всех профилях: в панели избранного и в меню «Закладки»."
                                     : "Добавьте закладку здесь или в окне профиля (⌘D).", query: empty ? "" : query) {
                    Button("Новая закладка…") { newBookmark(content) }.buttonStyle(.borderedProminent)
                    Button("Импорт из файла…") { BookmarkFiles.importSet(set, window: Toast.controlCenterWindow) }
                }
            }
        }
        .onAppear { expanded.insert(BookmarkActions.store.favoritesID) }
        .onReceive(NotificationCenter.default.publisher(for: BookmarkStore.didChange)) { _ in stamp += 1 }
        .onChange(of: scope.command) { _, command in
            guard let command else { return }
            scope.command = nil
            run(command, content)
        }
        .sheet(item: $form) { f in
            BookmarkFormSheet(form: f, set: set, content: content) { save($0, content) }
        }
        .sheet(item: $pick) { p in
            BookmarkProfileSheet(pick: p, excluded: { if case .copy = p.purpose { return set } else { return nil } }()) { profile in
                switch p.purpose {
                case .open(let marks): BookmarkActions.open(marks, in: profile)
                case .copy(let ids): transfer(ids, to: profile, copy: true, content)
                }
            }
        }
    }

    // MARK: - Строка

    @MainActor private func row(_ node: BookmarkNode, searching: Bool) -> some View {
        let open = expanded.contains(node.id)
        return HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(node.depth) * 16, height: 1)
            if node.isFolder, !searching {
                Button { toggle(node.id) } label: {
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12, height: 16)
                }
                .buttonStyle(.hitPlain)
                .opacity(node.hasChildren ? 1 : 0.3)
                .accessibilityLabel(open ? Text("Свернуть папку «\(node.title)»") : Text("Раскрыть папку «\(node.title)»"))
            } else {
                Color.clear.frame(width: 12, height: 1)
            }
            switch node.kind {
            case .favorites: Image(systemName: "star.fill").foregroundStyle(.yellow).frame(width: 16).accessibilityHidden(true)
            case .folder: Image(systemName: "folder").foregroundStyle(.tint).frame(width: 16).accessibilityHidden(true)
            case .bookmark: SiteLetter(url: node.url)
            }
            Text(verbatim: node.title.isEmpty ? node.url : node.title).lineLimit(1)
            if !node.path.isEmpty {
                Text(verbatim: node.path).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer(minLength: 12)
            if node.isFolder {
                Text(verbatim: "\(node.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Закладок: \(node.count)"))
            } else {
                Text(verbatim: Self.shortAddress(node.url)).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 340, alignment: .trailing)
                    .help(node.url)
            }
        }
        .contentShape(Rectangle())
    }

    /// Адрес без «https://» и хвостовой черты — как в списке закладок Safari.
    static func shortAddress(_ url: String) -> String {
        var s = url
        for p in ["https://", "http://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        if s.hasSuffix("/") { s.removeLast() }
        return s
    }

    // MARK: - Меню правого щелчка

    @MainActor @ViewBuilder private func menu(_ ids: Set<UUID>, _ c: BookmarkTree.Content) -> some View {
        let fav = BookmarkActions.store.favoritesID
        let marks = c.bookmarks.filter { ids.contains($0.id) }
        let folders = c.folders.filter { ids.contains($0.id) }
        let target = BookmarkActions.setName(openTarget)
        if ids.isEmpty {
            Button("Новая закладка…") { newBookmark(c) }
            Button("Новая папка…") { newFolder(c) }
        } else if ids.count == 1, let f = folders.first {
            let inside = BookmarkTree.bookmarks(inside: f.id, c)
            Button("Открыть все во вкладках: \(inside.count)") { BookmarkActions.open(inside, in: openTarget) }.disabled(inside.isEmpty)
            Button("Открыть все в профиле…") { pick = .init(purpose: .open(inside)) }.disabled(inside.isEmpty)
            Divider()
            Button("Новая закладка…") { newBookmark(c, in: f.id) }
            Button("Новая папка…") { newFolder(c, in: f.id) }
            if f.id != fav {
                Button("Изменить…") { form = BookmarkForm(kind: .folder, editing: f.id, title: f.title, folder: knownParent(f.parentID, c)) }
                moveMenu(ids, c)
                Divider()
                transferItems(ids, c)
                Divider()
                Button("Удалить…") { delete(ids, c) }
            }
        } else if ids.count == 1, let b = marks.first {
            Button("Открыть в «\(target)»") { BookmarkActions.open([b], in: openTarget) }
            Button("Открыть в профиле…") { pick = .init(purpose: .open([b])) }
            Divider()
            Button("Изменить…") { form = BookmarkForm(kind: .bookmark, editing: b.id, title: b.title, url: b.url, folder: knownParent(b.folderID, c)) }
            Button("Скопировать адрес") { BookmarkActions.copyAddress([b.url]) }
            moveMenu(ids, c)
            Divider()
            transferItems(ids, c)
            Divider()
            Button("Удалить") { delete(ids, c) }
        } else {
            let all = selectedBookmarks(ids, c)
            Button("Открыть во вкладках: \(all.count)") { BookmarkActions.open(all, in: openTarget) }.disabled(all.isEmpty)
            Button("Открыть в профиле…") { pick = .init(purpose: .open(all)) }.disabled(all.isEmpty)
            Button("Скопировать адреса") { BookmarkActions.copyAddress(all.map(\.url)) }.disabled(all.isEmpty)
            if !ids.contains(fav) {
                moveMenu(ids, c)
                Divider()
                transferItems(ids, c)
                Divider()
                Button("Удалить…") { delete(ids, c) }
            }
        }
    }

    @MainActor private func moveMenu(_ ids: Set<UUID>, _ c: BookmarkTree.Content) -> some View {
        let places = BookmarkTree.places(c, moving: Set(c.folders.filter { ids.contains($0.id) }.map(\.id)))
        return Menu("Переместить в папку") {
            ForEach(places.prefix(200), id: \.id) { p in
                Button { move(ids, into: p.id, c) } label: { Text(verbatim: String(repeating: "    ", count: p.depth) + p.title) }
            }
        }
    }

    @MainActor @ViewBuilder private func transferItems(_ ids: Set<UUID>, _ c: BookmarkTree.Content) -> some View {
        if set != nil {
            Button(ids.count == 1 && c.bookmarks.contains { ids.contains($0.id) } ? "Сделать общей" : "Сделать общими") {
                transfer(ids, to: nil, copy: false, c)
            }
        }
        Button("Скопировать в профиль…") { pick = .init(purpose: .copy(ids)) }
    }

    // MARK: - Действия

    @MainActor private func toggle(_ id: UUID) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    /// → раскрывает выбранную папку, ← сворачивает (как в списке Finder).
    @MainActor private func fold(_ close: Bool, _ rows: [BookmarkNode]) -> KeyPress.Result {
        let folders = rows.filter { selection.contains($0.id) && $0.isFolder }.map(\.id)
        guard !folders.isEmpty else { return .ignored }
        if close { expanded.subtract(folders) } else { expanded.formUnion(folders) }
        return .handled
    }

    /// Двойной щелчок и Ввод: папка раскрывается, закладка открывается в профиле.
    @MainActor private func primary(_ ids: Set<UUID>, _ c: BookmarkTree.Content) {
        if ids.count == 1, let id = ids.first, c.folders.contains(where: { $0.id == id }) { toggle(id); return }
        let marks = c.bookmarks.filter { ids.contains($0.id) }
        if !marks.isEmpty { BookmarkActions.open(marks, in: openTarget) }
    }

    /// Закладки выбранного: сами выбранные и всё, что в выбранных папках, без повторов.
    @MainActor private func selectedBookmarks(_ ids: Set<UUID>, _ c: BookmarkTree.Content) -> [Bookmark] {
        var seen: Set<UUID> = [], out: [Bookmark] = []
        for f in c.folders where ids.contains(f.id) {
            for b in BookmarkTree.bookmarks(inside: f.id, c) where seen.insert(b.id).inserted { out.append(b) }
        }
        for b in c.bookmarks where ids.contains(b.id) && seen.insert(b.id).inserted { out.append(b) }
        return out
    }

    /// Папка строки, если она видна в этом наборе; иначе строка показана в корне.
    @MainActor private func knownParent(_ id: UUID?, _ c: BookmarkTree.Content) -> UUID? {
        id.flatMap { p in c.folders.contains { $0.id == p } ? p : nil }
    }

    /// Куда положить новое: в выбранную папку или рядом с выбранной закладкой.
    @MainActor private func selectedFolder(_ c: BookmarkTree.Content) -> UUID? {
        guard selection.count == 1, let id = selection.first else { return nil }
        if c.folders.contains(where: { $0.id == id }) { return id }
        return knownParent(c.bookmarks.first { $0.id == id }?.folderID, c)
    }

    @MainActor private func newBookmark(_ c: BookmarkTree.Content, in folder: UUID?? = nil) {
        form = BookmarkForm(kind: .bookmark, folder: folder ?? selectedFolder(c))
    }

    @MainActor private func newFolder(_ c: BookmarkTree.Content, in folder: UUID?? = nil) {
        let parent = folder ?? selectedFolder(c)
        let allowed = BookmarkTree.places(c, folder: true).contains { $0.id == parent }
        form = BookmarkForm(kind: .folder, folder: allowed ? parent : nil)
    }

    @MainActor private func run(_ command: BookmarkScope.Command, _ c: BookmarkTree.Content) {
        switch command {
        case .newBookmark: newBookmark(c)
        case .newFolder: newFolder(c)
        case .importFile: BookmarkFiles.importSet(set, window: Toast.controlCenterWindow)
        case .exportFile: BookmarkFiles.exportSet(set)
        case .moveUp, .moveDown:
            guard selection.count == 1, let id = selection.first else { AppFocus.beep(); return }
            let edit = BookmarkTree.shift(id, by: command == .moveUp ? -1 : 1, c)
            if !BookmarkActions.run(edit, name: String(localized: "Порядок закладок"), undo: undo) { AppFocus.beep() }
        }
    }

    /// «Добавить» и «Сохранить» листа.
    @MainActor private func save(_ f: BookmarkForm, _ c: BookmarkTree.Content) {
        let store = BookmarkActions.store
        let title = f.title.trimmingCharacters(in: .whitespaces)
        var edit = BookmarkEdit()
        switch f.kind {
        case .bookmark:
            guard let url = BookmarkTree.address(f.url) else { return }
            if var b = c.bookmarks.first(where: { $0.id == f.editing }) {
                b.title = title.isEmpty ? SiteLetter.host(url) : title
                b.url = url
                if knownParent(b.folderID, c) != f.folder { b.folderID = f.folder; b.sortOrder = store.nextOrder() }
                edit.saveBookmarks = [b]
            } else {
                edit.saveBookmarks = [Bookmark(profileID: set, folderID: f.folder, title: title.isEmpty ? SiteLetter.host(url) : title, url: url, sortOrder: store.nextOrder())]
            }
        case .folder:
            guard !title.isEmpty else { return }
            if var old = c.folders.first(where: { $0.id == f.editing && !$0.isFavorites }) {
                old.title = title
                if knownParent(old.parentID, c) != f.folder {
                    guard BookmarkTree.move([old.id], into: f.folder, c) != nil else { AppFocus.beep(); return }
                    old.parentID = f.folder
                    old.sortOrder = store.nextOrder()
                }
                edit.saveFolders = [old]
            } else {
                let made = BookmarkFolder(profileID: set, parentID: f.folder, title: title, sortOrder: store.nextOrder())
                edit.saveFolders = [made]
                expanded.insert(made.id)
            }
        }
        if let parent = f.folder { expanded.insert(parent) }
        let name = f.editing == nil ? (f.kind == .folder ? String(localized: "Новая папка") : String(localized: "Новая закладка"))
                                    : String(localized: "Правка закладок")
        if BookmarkActions.run(edit, name: name, undo: undo) {
            selection = Set(edit.saveBookmarks.map(\.id) + edit.saveFolders.map(\.id))
        }
    }

    @MainActor private func move(_ ids: Set<UUID>, into folder: UUID?, before: UUID? = nil, _ c: BookmarkTree.Content) {
        guard let edit = BookmarkTree.move(ids, into: folder, before: before, c) else { AppFocus.beep(); return }
        if BookmarkActions.run(edit, name: String(localized: "Перемещение закладок"), undo: undo), let folder { expanded.insert(folder) }
    }

    /// Бросили на строку: на папку — внутрь неё; на закладку — перед ней, в её папку.
    @MainActor private func drop(_ items: [String], on node: BookmarkNode, _ c: BookmarkTree.Content) -> Bool {
        var ids = Set(items.compactMap { $0.hasPrefix(Self.dragPrefix) ? UUID(uuidString: String($0.dropFirst(Self.dragPrefix.count))) : nil })
        guard !ids.isEmpty else { return false }
        if !ids.isDisjoint(with: selection) { ids.formUnion(selection) }   // тянут одну из выбранных — едут все выбранные
        ids.remove(BookmarkActions.store.favoritesID)
        guard !ids.contains(node.id) else { return false }
        let edit = node.isFolder ? BookmarkTree.move(ids, into: node.id, c)
                                 : BookmarkTree.move(ids, into: knownParent(node.parent, c), before: node.id, c)
        guard let edit else { AppFocus.beep(); return false }
        if BookmarkActions.run(edit, name: String(localized: "Перемещение закладок"), undo: undo), node.isFolder { expanded.insert(node.id) }
        return true
    }

    /// Удаление: одна закладка — сразу (⌘Z вернёт), папка или несколько строк — с вопросом.
    @MainActor private func delete(_ ids: Set<UUID>, _ c: BookmarkTree.Content) {
        let n = BookmarkTree.deleteCount(ids, c)
        guard n.bookmarks + n.folders > 0 else { return }
        if n.folders > 0 || n.bookmarks > 1 {
            let title = n.folders > 0 ? String(localized: "Удалить папок: \(n.folders), закладок: \(n.bookmarks)?")
                                      : String(localized: "Удалить закладок: \(n.bookmarks)?")
            guard NSAlert.ask(title, String(localized: "Вернуть можно сразу после удаления: «Правка» → «Отменить» (⌘Z)."),
                              yes: String(localized: "Удалить"), destructive: true) else { return }
        }
        if BookmarkActions.run(BookmarkTree.delete(ids, c), name: String(localized: "Удаление закладок"), undo: undo) { selection = [] }
    }

    /// «Сделать общей» (те же строки меняют хозяина) и «Скопировать в профиль…».
    @MainActor private func transfer(_ ids: Set<UUID>, to owner: UUID?, copy: Bool, _ c: BookmarkTree.Content) {
        let store = BookmarkActions.store
        let edit = BookmarkTree.transfer(ids, from: c, to: owner, existing: store.set(owner), copy: copy, nextOrder: store.nextOrder())
        let name = BookmarkActions.setName(owner)
        guard !edit.isEmpty else {
            Toast.show(verbatim: String(localized: "В «\(name)» это уже есть"), in: Toast.controlCenterWindow)
            return
        }
        guard BookmarkActions.run(edit, name: copy ? String(localized: "Копирование закладок") : String(localized: "Перенос в общие"), undo: undo) else { return }
        let count = edit.saveBookmarks.count
        Toast.show(verbatim: copy ? String(localized: "Скопировано в «\(name)»: закладок \(count)") : String(localized: "Теперь общие: закладок \(count)"),
                   in: Toast.controlCenterWindow)
        if !copy { selection = [] }
    }
}
