// Дерево закладок одного набора (общие или профиль): строки для показа и правки — переместить, удалить, перенести.
import Foundation

/// Строка дерева закладок в пульте.
struct BookmarkNode: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case favorites, folder, bookmark }
    let id: UUID
    let kind: Kind
    let title: String
    var url = ""
    var depth = 0
    /// Папка, в которой лежит строка (nil — корень).
    var parent: UUID?
    /// У папки: сколько закладок внутри со всеми вложенными.
    var count = 0
    var hasChildren = false
    /// В поиске: где лежит («Работа / Новости»).
    var path = ""
    var isFolder: Bool { kind != .bookmark }
}

/// Логика дерева без окон и без базы: на вход — набор (`BookmarkStore.set`), на выход — строки или правка.
enum BookmarkTree {
    typealias Content = (folders: [BookmarkFolder], bookmarks: [Bookmark])
    /// Глубже папки не вкладываются: дерево остаётся обозримым, а меню — без десятка вложенных меню.
    static let depthLimit = 8
    /// «Открыть все во вкладках»: сверх этого — вопрос; больше предела не открываем вовсе.
    static let openAsk = 10, openLimit = 50

    private struct Index {
        let favorites: UUID?
        var foldersIn: [UUID?: [BookmarkFolder]] = [:]
        var marksIn: [UUID?: [Bookmark]] = [:]
        var byID: [UUID: BookmarkFolder] = [:]

        init(_ c: Content) {
            favorites = c.folders.first(where: \.isFavorites)?.id
            let known = Set(c.folders.map(\.id))
            for f in c.folders where !f.isFavorites {
                byID[f.id] = f
                foldersIn[f.parentID.flatMap { known.contains($0) ? $0 : nil }, default: []].append(f)
            }
            for b in c.bookmarks { marksIn[b.folderID.flatMap { known.contains($0) ? $0 : nil }, default: []].append(b) }
            foldersIn = foldersIn.mapValues { $0.sorted { ($0.sortOrder, $0.id.uuidString) < ($1.sortOrder, $1.id.uuidString) } }
            marksIn = marksIn.mapValues { $0.sorted { ($0.sortOrder, $0.id.uuidString) < ($1.sortOrder, $1.id.uuidString) } }
        }

        /// Папки внутри (сверху вниз) и закладки в них; сама папка не входит. Петля в данных обходится один раз.
        func inside(_ folder: UUID) -> Content {
            var folders: [BookmarkFolder] = [], marks = marksIn[folder] ?? [], seen: Set<UUID> = [folder], queue = [folder]
            while !queue.isEmpty {
                let id = queue.removeFirst()
                for f in foldersIn[id] ?? [] where seen.insert(f.id).inserted {
                    folders.append(f)
                    marks += marksIn[f.id] ?? []
                    queue.append(f.id)
                }
            }
            return (folders, marks)
        }

        /// На каком уровне лежит содержимое папки: корень — 0, «Избранное» и папка в корне — 1.
        func level(of folder: UUID?) -> Int {
            var n = 0, at = folder, seen: Set<UUID> = []
            while let id = at, seen.insert(id).inserted {
                n += 1
                at = id == favorites ? nil : byID[id].flatMap { f in f.parentID.flatMap { $0 == favorites || byID[$0] != nil ? $0 : nil } }
            }
            return n
        }

        /// Сколько уровней папок внутри (пустая папка — 0).
        func height(of folder: UUID) -> Int {
            func go(_ id: UUID, _ seen: Set<UUID>) -> Int {
                (foldersIn[id] ?? []).filter { !seen.contains($0.id) }.map { 1 + go($0.id, seen.union([$0.id])) }.max() ?? 0
            }
            return go(folder, [folder])
        }

        func path(of folder: UUID?) -> String {
            var parts: [String] = [], at = folder, seen: Set<UUID> = []
            while let id = at, seen.insert(id).inserted {
                if id == favorites { parts.insert(String(localized: "Избранное"), at: 0); break }
                guard let f = byID[id] else { break }
                parts.insert(f.title, at: 0)
                at = f.parentID
            }
            return parts.joined(separator: " / ")
        }
    }

    /// Строки дерева сверху вниз: «Избранное», папки, закладки; у раскрытых папок — их содержимое. В поиске — плоский
    /// список папок и закладок, у которых слово есть в названии или адресе, по всему дереву.
    static func rows(_ c: Content, expanded: Set<UUID>, query: String = "") -> [BookmarkNode] {
        let ix = Index(c)
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            let folders = c.folders.filter { !$0.isFavorites && $0.title.lowercased().contains(q) }
                .map { BookmarkNode(id: $0.id, kind: .folder, title: $0.title, parent: $0.parentID, count: ix.inside($0.id).bookmarks.count, path: ix.path(of: $0.parentID)) }
            let marks = c.bookmarks.filter { $0.title.lowercased().contains(q) || $0.url.lowercased().contains(q) }
                .map { BookmarkNode(id: $0.id, kind: .bookmark, title: $0.title, url: $0.url, parent: $0.folderID, path: ix.path(of: $0.folderID)) }
            return folders + marks
        }
        var out: [BookmarkNode] = [], open: Set<UUID> = []
        func walk(_ folder: UUID?, _ depth: Int) {
            for f in ix.foldersIn[folder] ?? [] {
                let inside = ix.inside(f.id)
                out.append(BookmarkNode(id: f.id, kind: .folder, title: f.title, depth: depth, parent: folder, count: inside.bookmarks.count,
                                        hasChildren: !(ix.foldersIn[f.id] ?? []).isEmpty || !(ix.marksIn[f.id] ?? []).isEmpty))
                if expanded.contains(f.id), open.insert(f.id).inserted { walk(f.id, depth + 1) }
            }
            for b in ix.marksIn[folder] ?? [] {
                out.append(BookmarkNode(id: b.id, kind: .bookmark, title: b.title, url: b.url, depth: depth, parent: folder))
            }
        }
        if let fav = ix.favorites {
            let inside = ix.inside(fav)
            out.append(BookmarkNode(id: fav, kind: .favorites, title: String(localized: "Избранное"), count: inside.bookmarks.count,
                                    hasChildren: !inside.bookmarks.isEmpty || !inside.folders.isEmpty))
            if expanded.contains(fav) { walk(fav, 1) }
        }
        walk(nil, 0)
        return out
    }

    /// Пуст ли набор (кроме самого «Избранного»).
    static func isEmpty(_ c: Content) -> Bool { c.bookmarks.isEmpty && !c.folders.contains { !$0.isFavorites } }

    /// Куда можно положить закладку или папку: «Избранное», корень (nil), папки по порядку дерева с путём.
    /// `moving` — папки, которые переносят: сами они, их содержимое и слишком глубокие места не предлагаются;
    /// `folder` — место ищут для новой папки. `depth` — уровень папки (в корне — 1, в «Избранном» — 2).
    static func places(_ c: Content, moving: Set<UUID> = [], folder: Bool = false) -> [(id: UUID?, title: String, depth: Int)] {
        let ix = Index(c)
        let banned = moving.reduce(into: moving) { $0.formUnion(ix.inside($1).folders.map(\.id)) }
        let tall = max(moving.map { ix.height(of: $0) + 1 }.max() ?? 0, folder ? 1 : 0)
        var out: [(id: UUID?, title: String, depth: Int)] = []
        func walk(_ folder: UUID?, _ depth: Int, _ seen: Set<UUID>) {
            for f in ix.foldersIn[folder] ?? [] where !banned.contains(f.id) && !seen.contains(f.id) && depth + tall <= depthLimit {
                out.append((f.id, f.title, depth))
                walk(f.id, depth + 1, seen.union([f.id]))
            }
        }
        if let fav = ix.favorites, 1 + tall <= depthLimit { out.append((fav, String(localized: "Избранное"), 0)); walk(fav, 2, []) }
        out.append((nil, String(localized: "Закладки"), 0))
        walk(nil, 1, [])
        return out
    }

    /// Все закладки папки со вложенными, по порядку дерева (для «Открыть все во вкладках»).
    static func bookmarks(inside folder: UUID, _ c: Content) -> [Bookmark] {
        let ix = Index(c)
        var out: [Bookmark] = [], seen: Set<UUID> = [folder]
        func walk(_ id: UUID) {
            out += ix.marksIn[id] ?? []
            for f in ix.foldersIn[id] ?? [] where seen.insert(f.id).inserted { walk(f.id) }
        }
        walk(folder)
        return out
    }

    /// Выбранное без лишнего: строка, чья папка тоже выбрана, уйдёт вместе с папкой.
    private static func tops(_ ids: Set<UUID>, _ ix: Index, _ c: Content) -> (folders: [BookmarkFolder], bookmarks: [Bookmark]) {
        let picked = c.folders.filter { ids.contains($0.id) && !$0.isFavorites }
        let covered = picked.reduce(into: Set<UUID>()) { $0.formUnion(ix.inside($1.id).folders.map(\.id)) }
        let folders = picked.filter { !covered.contains($0.id) }
        let within = covered.union(folders.map(\.id))
        return (folders, c.bookmarks.filter { ids.contains($0.id) && !($0.folderID.map(within.contains) ?? false) })
    }

    /// Удалить выбранное: папки — со всем, что внутри. «Избранное» не удаляется.
    static func delete(_ ids: Set<UUID>, _ c: Content) -> BookmarkEdit {
        let ix = Index(c), top = tops(ids, ix, c)
        var e = BookmarkEdit()
        for f in top.folders {
            let inside = ix.inside(f.id)
            e.dropBookmarks += inside.bookmarks.map(\.id)
            e.dropFolders += inside.folders.reversed().map(\.id) + [f.id]
        }
        e.dropBookmarks += top.bookmarks.map(\.id)
        return e
    }

    /// Сколько закладок уйдёт при удалении и есть ли среди выбранного папки (для вопроса).
    static func deleteCount(_ ids: Set<UUID>, _ c: Content) -> (bookmarks: Int, folders: Int) {
        let e = delete(ids, c)
        return (e.dropBookmarks.count, e.dropFolders.count)
    }

    /// Переместить выбранное в папку (nil — корень) и поставить перед строкой `before` (nil — в конец). Закладка встаёт
    /// среди закладок, папка — среди папок: папки в каждой папке идут первыми. nil — так нельзя (папка в саму себя,
    /// слишком глубоко) или менять нечего.
    static func move(_ ids: Set<UUID>, into target: UUID?, before: UUID? = nil, _ c: Content) -> BookmarkEdit? {
        let ix = Index(c), top = tops(ids, ix, c)
        guard !top.folders.isEmpty || !top.bookmarks.isEmpty else { return nil }
        guard target == nil || target == ix.favorites || ix.byID[target!] != nil else { return nil }
        for f in top.folders {
            if f.id == target || (target.map { t in ix.inside(f.id).folders.contains { $0.id == t } } ?? false) { return nil }
            if ix.level(of: target) + 1 + ix.height(of: f.id) > depthLimit { return nil }
        }
        var e = BookmarkEdit()
        func place<T>(_ moved: [T], among all: [T], id: KeyPath<T, UUID>, order: WritableKeyPath<T, Int>, set: (inout T) -> Void) -> [T] {
            guard !moved.isEmpty else { return [] }
            let movedIDs = Set(moved.map { $0[keyPath: id] })
            var line = all.filter { !movedIDs.contains($0[keyPath: id]) }
            let at = before.flatMap { b in line.firstIndex { $0[keyPath: id] == b } } ?? line.count
            line.insert(contentsOf: moved, at: at)
            var orders = line.map { $0[keyPath: order] }.sorted()
            for i in orders.indices.dropFirst() where orders[i] <= orders[i - 1] { orders[i] = orders[i - 1] + 1 }
            var changed: [T] = []
            for (i, item) in line.enumerated() {
                var now = item
                if movedIDs.contains(item[keyPath: id]) { set(&now) }
                now[keyPath: order] = orders[i]
                changed.append(now)
            }
            return changed
        }
        let folders = place(top.folders, among: ix.foldersIn[target] ?? [], id: \.id, order: \.sortOrder) { $0.parentID = target }
        let marks = place(top.bookmarks, among: ix.marksIn[target] ?? [], id: \.id, order: \.sortOrder) { $0.folderID = target }
        let wasF = Dictionary(c.folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let wasB = Dictionary(c.bookmarks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        e.saveFolders = folders.filter { wasF[$0.id] != $0 }
        e.saveBookmarks = marks.filter { wasB[$0.id] != $0 }
        return e.isEmpty ? nil : e
    }

    /// Сдвинуть строку на одну выше (−1) или ниже (+1) среди соседей того же вида в её папке.
    static func shift(_ id: UUID, by step: Int, _ c: Content) -> BookmarkEdit? {
        let ix = Index(c)
        func swap<T>(_ line: [T], _ key: KeyPath<T, UUID>, _ order: WritableKeyPath<T, Int>) -> [T]? {
            guard let i = line.firstIndex(where: { $0[keyPath: key] == id }), line.indices.contains(i + step) else { return nil }
            var a = line[i], b = line[i + step]
            let (x, y) = (a[keyPath: order], b[keyPath: order])
            if x == y { a[keyPath: order] = step < 0 ? y - 1 : y + 1 } else { a[keyPath: order] = y; b[keyPath: order] = x }
            return [a, b]
        }
        if let f = ix.byID[id] {
            let parent = f.parentID.flatMap { $0 == ix.favorites || ix.byID[$0] != nil ? $0 : nil }
            return swap(ix.foldersIn[parent] ?? [], \.id, \.sortOrder).map { BookmarkEdit(saveFolders: $0) }
        }
        guard let b = c.bookmarks.first(where: { $0.id == id }) else { return nil }
        let parent = b.folderID.flatMap { $0 == ix.favorites || ix.byID[$0] != nil ? $0 : nil }
        return swap(ix.marksIn[parent] ?? [], \.id, \.sortOrder).map { BookmarkEdit(saveBookmarks: $0) }
    }

    /// Перенести выбранное в другой набор (nil — общие). `copy == false` — те же строки меняют хозяина («Сделать
    /// общей»); `copy == true` — в наборе появляются копии, а что там уже есть (та же папка по названию, тот же адрес
    /// в той же папке), второй раз не заводится. Что лежало в «Избранном», остаётся в «Избранном»; остальное — в корне.
    static func transfer(_ ids: Set<UUID>, from c: Content, to owner: UUID?, existing dest: Content, copy: Bool, nextOrder: Int) -> BookmarkEdit {
        let ix = Index(c), top = tops(ids, ix, c), fav = ix.favorites
        var e = BookmarkEdit(), order = nextOrder
        func next() -> Int { order += 1; return order - 1 }
        if !copy {
            for f in top.folders {
                var root = f
                root.profileID = owner
                root.parentID = f.parentID == fav ? fav : nil
                root.sortOrder = next()
                e.saveFolders.append(root)
                let inside = ix.inside(f.id)
                e.saveFolders += inside.folders.map { var x = $0; x.profileID = owner; return x }
                e.saveBookmarks += inside.bookmarks.map { var x = $0; x.profileID = owner; return x }
            }
            for b in top.bookmarks {
                var x = b
                x.profileID = owner
                x.folderID = b.folderID == fav ? fav : nil
                x.sortOrder = next()
                e.saveBookmarks.append(x)
            }
            return e
        }
        struct Place: Hashable { let folder: UUID?, name: String }
        var folderAt = Dictionary(dest.folders.filter { !$0.isFavorites }.map { (Place(folder: $0.parentID, name: $0.title), $0.id) }, uniquingKeysWith: { a, _ in a })
        var urlAt = Set(dest.bookmarks.map { Place(folder: $0.folderID, name: $0.url) })
        var newID: [UUID: UUID] = [:]
        func put(_ f: BookmarkFolder, under parent: UUID?) {
            let place = Place(folder: parent, name: f.title)
            if let have = folderAt[place] { newID[f.id] = have; return }
            let made = BookmarkFolder(profileID: owner, parentID: parent, title: f.title, sortOrder: next())
            folderAt[place] = made.id
            newID[f.id] = made.id
            e.saveFolders.append(made)
        }
        func put(_ b: Bookmark, under parent: UUID?) {
            guard urlAt.insert(Place(folder: parent, name: b.url)).inserted else { return }
            e.saveBookmarks.append(Bookmark(profileID: owner, folderID: parent, title: b.title, url: b.url, sortOrder: next()))
        }
        for f in top.folders {
            put(f, under: f.parentID == fav ? fav : nil)
            let inside = ix.inside(f.id)
            for x in inside.folders { put(x, under: x.parentID.flatMap { newID[$0] }) }
            for b in inside.bookmarks { put(b, under: b.folderID.flatMap { newID[$0] }) }
        }
        for b in top.bookmarks { put(b, under: b.folderID == fav ? fav : nil) }
        return e
    }

    /// Адрес из поля «Адрес»: без схемы — https; годится только веб-адрес с именем сайта (и файл).
    static func address(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(" ") else { return nil }
        let full = t.contains("://") ? t : "https://" + t
        guard let u = URL(string: full), let scheme = u.scheme?.lowercased() else { return nil }
        if scheme == "file" { return full }
        guard ["http", "https"].contains(scheme), let host = u.host, !host.isEmpty else { return nil }
        return full
    }
}
