// Закладки и их папки в базе: общие и у каждого профиля свои.
import Foundation

struct Bookmark: Identifiable, Equatable, Sendable {
    var id = UUID()
    var profileID: UUID?      // nil — общая закладка для всех профилей
    var folderID: UUID?
    var title: String
    var url: String
    var sortOrder = 0
    var createdAt = Date()
}

struct BookmarkFolder: Identifiable, Equatable, Sendable {
    var id = UUID()
    var profileID: UUID?
    var parentID: UUID?
    var title: String
    var isFavorites = false
    var sortOrder = 0
}

/// Закладки: общие (profile_id IS NULL) + свои у каждого профиля.
/// «Избранное» — общая папка, её содержимое видно на панели и на стартовой странице.
@MainActor
final class BookmarkStore {
    private let db: SQLiteDatabase
    var onChange: (() -> Void)?

    init(database: AppDatabase) { db = database.db }

    /// Закладки изменились: панели окон (`onChange`) и раздел пульта (уведомление) перерисовываются.
    nonisolated static let didChange = Notification.Name("KabanBookmarksDidChange")
    func changed() {
        onChange?()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    /// Папка «Избранное», которую не удалось ни прочитать, ни записать (база отказала): живёт до конца запуска, чтобы
    /// панель закладок получала один и тот же номер, а не новую папку на каждый вопрос.
    private var unsavedFavorites: BookmarkFolder?

    /// База не читается — новую папку не заводим (иначе после сбоя их стало бы две). Запись не прошла — окна не
    /// зовём: панель закладок в ответ снова спросила бы «Избранное», и так по кругу до падения.
    @discardableResult
    func ensureFavorites() -> BookmarkFolder {
        if let all = try? readFolders(profile: nil) {
            if let f = all.first(where: \.isFavorites) { unsavedFavorites = nil; return f }
            let f = unsavedFavorites ?? BookmarkFolder(title: String(localized: "Избранное"), isFavorites: true)
            unsavedFavorites = f
            if saveFolder(f) { unsavedFavorites = nil }
            return f
        }
        let f = unsavedFavorites ?? BookmarkFolder(title: String(localized: "Избранное"), isFavorites: true)
        unsavedFavorites = f
        return f
    }

    var favoritesID: UUID { ensureFavorites().id }

    // MARK: - Чтение

    /// Что видно в профиле: свои + общие, только если в профиле включено «Показывать общие закладки».
    /// Частное окно (profileID == nil) видит общие. Ответ привязан к профилю — правило 4.3.13.
    func visible(in profileID: UUID?) -> (folders: [BookmarkFolder], bookmarks: [Bookmark]) {
        guard let pid = profileID else { return (folders(profile: nil), bookmarks(profile: nil)) }
        let showShared = showsShared(in: pid)
        let sharedFolders = folders(profile: nil).filter { showShared || $0.isFavorites }   // «Избранное» — общая папка-контейнер
        let f = sharedFolders + folders(profile: pid)
        let b = (showShared ? bookmarks(profile: nil) : []) + bookmarks(profile: pid)
        return (f, b)
    }

    func children(of folderID: UUID?, in profileID: UUID?) -> (folders: [BookmarkFolder], bookmarks: [Bookmark]) {
        Self.children(of: folderID, in: visible(in: profileID))
    }

    /// Видны ли профилю общие закладки: во всех профилях сразу (`SharedBookmarks.everywhere`, так по умолчанию)
    /// или, когда это выключено, только там, где включено «Показывать в этом профиле общие закладки».
    func showsShared(in pid: UUID) -> Bool {
        SharedBookmarks.everywhere || (BrowserApp.shared.profiles.profile(pid)?.sharedBookmarks ?? false)
    }

    /// Один набор без примеси другого: общие (nil) или закладки одного профиля. «Избранное» — общая папка-контейнер,
    /// она есть в каждом наборе: в ней лежат и общие закладки, и закладки каждого профиля.
    func set(_ profile: UUID?) -> (folders: [BookmarkFolder], bookmarks: [Bookmark]) {
        guard let profile else { return (folders(profile: nil), bookmarks(profile: nil)) }
        return (folders(profile: nil).filter(\.isFavorites) + folders(profile: profile), bookmarks(profile: profile))
    }

    /// Свои закладки окна: у профиля — его набор, у частного окна — общие. Общие для профиля идут отдельной
    /// группой (`sharedGroup`), а не вперемешку со своими.
    func own(in profileID: UUID?) -> (folders: [BookmarkFolder], bookmarks: [Bookmark]) { set(profileID) }

    /// Группа «Общие» в окне профиля: nil — показывать нечего (частное окно, общие выключены или их нет).
    func sharedGroup(in profileID: UUID?) -> (folders: [BookmarkFolder], bookmarks: [Bookmark])? {
        guard let pid = profileID, showsShared(in: pid) else { return nil }
        let s = set(nil)
        return s.bookmarks.isEmpty ? nil : s
    }

    /// Что лежит в папке (nil — корень) среди видимого. Закладка или папка, чья родительская папка не видна (общая
    /// закладка осталась в личной папке другого профиля), показывается в корне: иначе поиск её находит, а меню и
    /// экспорт — нет. Название чужой личной папки при этом нигде не появляется.
    nonisolated static func children(of folderID: UUID?, in v: (folders: [BookmarkFolder], bookmarks: [Bookmark])) -> (folders: [BookmarkFolder], bookmarks: [Bookmark]) {
        var folders = v.folders.filter { $0.parentID == folderID && !$0.isFavorites }
        var bookmarks = v.bookmarks.filter { $0.folderID == folderID }
        if folderID == nil {
            let seen = Set(v.folders.map(\.id))
            folders += v.folders.filter { f in !f.isFavorites && f.parentID.map { !seen.contains($0) } == true }
            bookmarks += v.bookmarks.filter { b in b.folderID.map { !seen.contains($0) } == true }
        }
        return (folders.sorted { $0.sortOrder < $1.sortOrder }, bookmarks.sorted { $0.sortOrder < $1.sortOrder })
    }

    func favorites(in profileID: UUID?) -> [Bookmark] { children(of: favoritesID, in: profileID).bookmarks }

    func search(_ q: String, in profileID: UUID?) -> [Bookmark] {
        let s = q.lowercased()
        return visible(in: profileID).bookmarks.filter { $0.title.lowercased().contains(s) || $0.url.lowercased().contains(s) }
    }

    func isBookmarked(_ url: String, in profileID: UUID?) -> Bookmark? {
        visible(in: profileID).bookmarks.first { $0.url == url }
    }

    func folders(profile: UUID?) -> [BookmarkFolder] { rows(profile)?.folders ?? [] }
    func bookmarks(profile: UUID?) -> [Bookmark] { rows(profile)?.bookmarks ?? [] }

    /// Прочитанное держится, пока база не менялась (`SQLiteDatabase.changeCount`): меню закладок спрашивает каждую
    /// папку отдельно, и 500 папок перечитывали бы всю таблицу 500 раз подряд в главном потоке.
    private var held: (stamp: Int, rows: [UUID?: (folders: [BookmarkFolder], bookmarks: [Bookmark])]) = (-1, [:])
    /// Сколько раз таблицы читались целиком (для проверок).
    private(set) var fullReads = 0

    private func rows(_ profile: UUID?) -> (folders: [BookmarkFolder], bookmarks: [Bookmark])? {
        let stamp = db.changeCount
        if held.stamp != stamp { held = (stamp, [:]) }
        if let hit = held.rows[profile] { return hit }
        guard let f = try? readFolders(profile: profile), let b = try? readBookmarks(profile: profile) else { return nil }
        fullReads += 1
        held.rows[profile] = (f, b)
        return (f, b)
    }

    /// Чтение с ошибкой наружу: «папок нет» и «база не ответила» — разное (экспорт, «Избранное»).
    private func readFolders(profile: UUID?) throws -> [BookmarkFolder] {
        let sql = profile == nil ? "SELECT * FROM bookmark_folders WHERE profile_id IS NULL ORDER BY sort_order"
                                 : "SELECT * FROM bookmark_folders WHERE profile_id=? ORDER BY sort_order"
        return try db.query(sql, profile.map { [$0] } ?? []).map(Self.folder)
    }

    private static func folder(_ r: SQLRow) -> BookmarkFolder {
        BookmarkFolder(id: r.uuid("id") ?? UUID(), profileID: r.uuid("profile_id"), parentID: r.uuid("parent_id"),
                       title: r.string("title"), isFavorites: r.bool("is_favorites"), sortOrder: r.int("sort_order"))
    }

    private static func bookmark(_ r: SQLRow) -> Bookmark {
        Bookmark(id: r.uuid("id") ?? UUID(), profileID: r.uuid("profile_id"), folderID: r.uuid("folder_id"),
                 title: r.string("title"), url: r.string("url"), sortOrder: r.int("sort_order"), createdAt: r.date("created_at") ?? Date())
    }

    private func readBookmarks(profile: UUID?) throws -> [Bookmark] {
        let sql = profile == nil ? "SELECT * FROM bookmarks WHERE profile_id IS NULL ORDER BY sort_order"
                                 : "SELECT * FROM bookmarks WHERE profile_id=? ORDER BY sort_order"
        return try db.query(sql, profile.map { [$0] } ?? []).map(Self.bookmark)
    }

    // MARK: - Запись

    @discardableResult
    func add(title: String, url: String, folderID: UUID?, profileID: UUID?) -> Bookmark {
        let order = Int((try? db.scalar("SELECT COALESCE(MAX(sort_order),0)+1 FROM bookmarks").int) ?? 1)
        let b = Bookmark(profileID: profileID, folderID: folderID, title: title.isEmpty ? url : title, url: url, sortOrder: order)
        save(b)
        return b
    }

    @discardableResult
    func addFolder(title: String, parentID: UUID?, profileID: UUID?) -> BookmarkFolder {
        let order = Int((try? db.scalar("SELECT COALESCE(MAX(sort_order),0)+1 FROM bookmark_folders").int) ?? 1)
        let f = BookmarkFolder(profileID: profileID, parentID: parentID, title: title, sortOrder: order)
        saveFolder(f)
        return f
    }

    func save(_ b: Bookmark) {
        try? insert(b)
        changed()
    }

    private func insert(_ b: Bookmark) throws {
        _ = try db.run("""
            INSERT INTO bookmarks(id,profile_id,folder_id,title,url,sort_order,created_at) VALUES(?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET profile_id=excluded.profile_id,folder_id=excluded.folder_id,title=excluded.title,url=excluded.url,sort_order=excluded.sort_order
            """, [b.id, b.profileID?.uuidString, b.folderID?.uuidString, b.title, b.url, b.sortOrder, b.createdAt])
    }

    private func insert(_ f: BookmarkFolder) throws {
        _ = try db.run("""
            INSERT INTO bookmark_folders(id,profile_id,parent_id,title,is_favorites,sort_order) VALUES(?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET profile_id=excluded.profile_id,parent_id=excluded.parent_id,title=excluded.title,sort_order=excluded.sort_order
            """, [f.id, f.profileID?.uuidString, f.parentID?.uuidString, f.title, f.isFavorites, f.sortOrder])
    }

    /// false — база запись не приняла; окна тогда не зовём: менять им нечего.
    @discardableResult
    func saveFolder(_ f: BookmarkFolder) -> Bool {
        let saved = (try? insert(f)) != nil
        if saved { changed() }
        return saved
    }

    func delete(bookmark id: UUID) { _ = try? db.run("DELETE FROM bookmarks WHERE id=?", [id]); changed() }

    /// Следующий свободный номер порядка (один на закладки и папки: хватает того, что он больше всех прежних).
    func nextOrder() -> Int {
        let b = Int((try? db.scalar("SELECT COALESCE(MAX(sort_order),0)+1 FROM bookmarks").int) ?? 1)
        let f = Int((try? db.scalar("SELECT COALESCE(MAX(sort_order),0)+1 FROM bookmark_folders").int) ?? 1)
        return max(b, f)
    }

    /// Правка дерева одним куском: всё или ничего, окна перерисовываются один раз. Возвращает обратную правку
    /// (для ⌘Z): что было записано поверх — прежним, чего не было — удалить, что удалено — вернуть. nil — база
    /// правку не приняла, в ней всё по-старому. «Избранное» не удаляется и не переписывается.
    @discardableResult
    func perform(_ e: BookmarkEdit) -> BookmarkEdit? {
        guard !e.isEmpty else { return BookmarkEdit() }
        var back = BookmarkEdit()
        defer { held = (-1, [:]) }
        do {
            try db.transaction {
                for f in e.saveFolders where !f.isFavorites {
                    if let old = try folder(f.id) {
                        if old.isFavorites { continue }
                        back.saveFolders.append(old)
                    } else { back.dropFolders.append(f.id) }
                    try insert(f)
                }
                for b in e.saveBookmarks {
                    if let old = try bookmark(b.id) { back.saveBookmarks.append(old) } else { back.dropBookmarks.append(b.id) }
                    try insert(b)
                }
                for id in e.dropBookmarks {
                    guard let old = try bookmark(id) else { continue }
                    back.saveBookmarks.append(old)
                    _ = try db.run("DELETE FROM bookmarks WHERE id=?", [id])
                }
                for id in e.dropFolders {
                    guard let old = try folder(id), !old.isFavorites else { continue }
                    back.saveFolders.append(old)
                    _ = try db.run("DELETE FROM bookmark_folders WHERE id=?", [id])
                }
            }
        } catch { return nil }
        changed()
        return back
    }

    private func folder(_ id: UUID) throws -> BookmarkFolder? {
        try db.query("SELECT * FROM bookmark_folders WHERE id=?", [id]).first.map(Self.folder)
    }

    private func bookmark(_ id: UUID) throws -> Bookmark? {
        try db.query("SELECT * FROM bookmarks WHERE id=?", [id]).first.map(Self.bookmark)
    }

    // MARK: - Импорт/экспорт HTML (формат Netscape, как у Safari/Chrome/Firefox)

    /// Закладки читаются один раз и с ошибкой наружу: база не ответила — файла нет вовсе, а не пустой документ,
    /// которым человек заменил бы исправную копию.
    func exportHTML(profileID: UUID?) throws -> String {
        var seen = (folders: try readFolders(profile: nil), bookmarks: try readBookmarks(profile: nil))
        if let pid = profileID {
            let showShared = showsShared(in: pid)
            seen.folders = seen.folders.filter { showShared || $0.isFavorites } + (try readFolders(profile: pid))
            seen.bookmarks = (showShared ? seen.bookmarks : []) + (try readBookmarks(profile: pid))
        }
        return Self.html(seen)
    }

    /// Файл одного набора (раздел пульта): только общие или только закладки профиля, без примеси.
    func exportHTML(set profile: UUID?) throws -> String {
        guard let profile else { return try exportHTML(profileID: nil) }
        return Self.html((try readFolders(profile: nil).filter(\.isFavorites) + readFolders(profile: profile), try readBookmarks(profile: profile)))
    }

    nonisolated static func html(_ seen: (folders: [BookmarkFolder], bookmarks: [Bookmark])) -> String {
        // Один проход по списку вместо перебора всего списка на каждую папку.
        let visibleIDs = Set(seen.folders.map(\.id))
        let byParent = Dictionary(grouping: seen.folders.filter { !$0.isFavorites }) { f in f.parentID.flatMap { visibleIDs.contains($0) ? $0 : nil } }
        let byFolder = Dictionary(grouping: seen.bookmarks) { b in b.folderID.flatMap { visibleIDs.contains($0) ? $0 : nil } }
        func children(of folder: UUID?) -> (folders: [BookmarkFolder], bookmarks: [Bookmark]) {
            ((byParent[folder] ?? []).sorted { $0.sortOrder < $1.sortOrder }, (byFolder[folder] ?? []).sorted { $0.sortOrder < $1.sortOrder })
        }
        var out = "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n<DL><p>\n"
        var open: Set<UUID> = []   // папка внутри себя самой (испорченные данные) второй раз не раскрывается
        func walk(_ folder: UUID?, _ depth: Int) {
            let pad = String(repeating: "    ", count: depth)
            let c = children(of: folder)
            if folder == nil, let fav = seen.folders.first(where: \.isFavorites) {
                out += "\(pad)<DT><H3 PERSONAL_TOOLBAR_FOLDER=\"true\">\(ErrorPage.esc(fav.title))</H3>\n\(pad)<DL><p>\n"
                walk(fav.id, depth + 1)
                out += "\(pad)</DL><p>\n"
            }
            for f in c.folders where open.insert(f.id).inserted {
                out += "\(pad)<DT><H3>\(ErrorPage.esc(f.title))</H3>\n\(pad)<DL><p>\n"
                walk(f.id, depth + 1)
                out += "\(pad)</DL><p>\n"
            }
            for b in c.bookmarks {
                out += "\(pad)<DT><A HREF=\"\(ErrorPage.esc(b.url))\" ADD_DATE=\"\(Int(b.createdAt.timeIntervalSince1970))\">\(ErrorPage.esc(b.title))</A>\n"
            }
        }
        walk(nil, 1)
        out += "</DL><p>\n"
        return out
    }

    /// Сколько закладок добавлено и сколько уже лежало в тех же папках: второй импорт того же файла их не удваивает.
    struct Imported: Equatable { var added = 0, already = 0 }

    /// Панель закладок источника идёт в «Избранное». Запись одна на весь файл, и окна перерисовываются один раз.
    @discardableResult
    func importHTML(_ html: String, profileID: UUID?) throws -> Imported {
        struct Place: Hashable { let folder: UUID?, name: String }
        let items = BookmarkHTMLParser.parse(html), toolbarID = favoritesID
        var out = Imported()
        var here = Set(bookmarks(profile: profileID).map { Place(folder: $0.folderID, name: $0.url) })
        var folderIDs = Dictionary(folders(profile: profileID).filter { !$0.isFavorites }.map { (Place(folder: $0.parentID, name: $0.title), $0.id) },
                                   uniquingKeysWith: { a, _ in a })
        // Номера порядка считаются один раз на файл, а не запросом на каждую строку.
        var nextBookmark = Int((try db.scalar("SELECT COALESCE(MAX(sort_order),0)+1 FROM bookmarks").int) ?? 1)
        var nextFolder = Int((try db.scalar("SELECT COALESCE(MAX(sort_order),0)+1 FROM bookmark_folders").int) ?? 1)
        // Запись с ошибкой наружу: строка не легла — файл не принят целиком (транзакция откатывается), счётчики не
        // сообщают о том, чего в базе нет, и окна не перерисовываются.
        defer { held = (-1, [:]) }   // откат не меняет счёт изменений базы: прочитанное до него не держим
        try db.transaction {
            var stack: [UUID?] = [nil]
            for item in items {
                let folder = stack.last ?? nil
                switch item {
                case .folderStart(let title, let toolbar):
                    let place = Place(folder: folder, name: title)
                    var id = toolbar ? toolbarID : folderIDs[place]
                    if id == nil {
                        let f = BookmarkFolder(profileID: profileID, parentID: folder, title: title, sortOrder: nextFolder)
                        try insert(f)
                        nextFolder += 1
                        id = f.id
                    }
                    if !toolbar { folderIDs[place] = id }
                    stack.append(id)
                case .folderEnd:
                    if stack.count > 1 { stack.removeLast() }
                case .link(let title, let url):
                    guard here.insert(Place(folder: folder, name: url)).inserted else { out.already += 1; continue }
                    try insert(Bookmark(profileID: profileID, folderID: folder, title: title.isEmpty ? url : title, url: url, sortOrder: nextBookmark))
                    nextBookmark += 1
                    out.added += 1
                }
            }
        }
        changed()
        return out
    }
}

/// Правка дерева закладок одним куском (`BookmarkStore.perform`).
struct BookmarkEdit: Equatable, Sendable {
    var saveFolders: [BookmarkFolder] = [], saveBookmarks: [Bookmark] = []
    var dropFolders: [UUID] = [], dropBookmarks: [UUID] = []
    var isEmpty: Bool { saveFolders.isEmpty && saveBookmarks.isEmpty && dropFolders.isEmpty && dropBookmarks.isEmpty }
}

/// Общие закладки видны во всех профилях — так по умолчанию (слова владельца 28.12.2026: «закладки, которые будут во
/// всех браузерах»). Выключено — их видит только профиль с отметкой «Показывать в этом профиле общие закладки».
@MainActor
enum SharedBookmarks {
    static let key = "bookmarks.sharedEverywhere"
    static var everywhere: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
            BrowserApp.shared.bookmarks.changed()
        }
    }
}

enum BookmarkHTMLParser {
    enum Item: Equatable { case folderStart(String, toolbar: Bool), folderEnd, link(String, String) }

    static func parse(_ html: String) -> [Item] {
        var items: [Item] = []
        let scanner = html as NSString
        let pattern = #"<H3([^>]*)>(.*?)</H3>|<A\s+([^>]*)>(.*?)</A>|</DL>"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        var openFolders = 0
        for m in re.matches(in: html, range: NSRange(location: 0, length: scanner.length)) {
            let whole = scanner.substring(with: m.range)
            if whole.uppercased() == "</DL>" {
                if openFolders > 0 { items.append(.folderEnd); openFolders -= 1 }
            } else if m.range(at: 2).location != NSNotFound {
                let attrs = scanner.substring(with: m.range(at: 1)).uppercased()
                items.append(.folderStart(unescape(scanner.substring(with: m.range(at: 2))), toolbar: attrs.contains("PERSONAL_TOOLBAR_FOLDER")))
                openFolders += 1
            } else if m.range(at: 3).location != NSNotFound {
                let attrs = scanner.substring(with: m.range(at: 3))
                if let href = attr("HREF", in: attrs), href.lowercased().hasPrefix("http") || href.lowercased().hasPrefix("file") {
                    items.append(.link(unescape(scanner.substring(with: m.range(at: 4))), unescape(href)))
                }
            }
        }
        return items
    }

    private static func attr(_ name: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: name + #"\s*=\s*"([^"]*)""#, options: .caseInsensitive),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    static func unescape(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        for (k, v) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: k, with: v)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
