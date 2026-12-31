// Почта, хранилище (ML3): указатели писем в отдельном файле `Mail/mail.sqlite`.
// Это кэш: заголовки, местные отметки, «закладки» папок. Файл можно стереть — синхронизация соберёт его заново.
// Основная база программы и её схема здесь не участвуют никак: свой файл, своя нумерация версий (`schemaVersion`).
import Foundation
import SQLite3

/// Вид списка писем. «Сломанные» — список ящиков, а не писем: его даёт `MailBoxStore`.
/// Заполняет: ML5. Читает: ML3 (`MailIndex`), ML5 (имя для `MailBoxStore.viewSettings` — `rawValue`).
enum MailView: String, Sendable, CaseIterable {
    /// «Все письма».
    case all
    /// «Коды»: письма с кодом за последний час по всем ящикам и обеим папкам.
    case codes
    /// «Важное»: отмеченные рукой, из закреплённых ящиков и от закреплённых отправителей.
    case important
    /// «Непрочитанные».
    case unread
}

/// Запрос страницы списка: вид, фильтры, поиск, сортировка.
/// Заполняет: ML5. Читает: ML3 (`MailIndex.page`, `count`).
struct MailQuery: Sendable, Hashable {
    /// Строк на странице.
    static let pageSize = 200
    /// Окно вида «Коды», секунд.
    static let codesWindow: TimeInterval = 3600

    var view = MailView.all
    /// Ящики: `nil` — все; один ящик — набор из одного.
    var boxes: Set<UUID>?
    /// Папка: `nil` — обе; `.spam` — быстрый фильтр «спам».
    var folder: MailFolder?
    var unreadOnly = false
    var withCode = false
    var withLink = false
    /// Быстрый фильтр «важные»: то же правило, что у вида «Важное».
    var importantOnly = false
    /// Только письма от закреплённых отправителей (`pinned.senders`).
    var pinnedSendersOnly = false
    /// Поиск по отправителю, теме и началу текста; слова через пробел — должны найтись все.
    var search = ""
    var sort = MailSort.date
    /// Закреплённое из `MailBoxStore.pinned`: нужно виду «Важное» и фильтрам «важные», «отправители из закреплённых».
    var pinned = MailPinned.none
    /// Порядок ящиков для сортировки «по ящику» (обычно по адресу). Письма ящиков, которых в списке нет, при этой сортировке не показываются.
    var boxOrder: [UUID] = []
    /// «Сейчас» для вида «Коды».
    var now = Date()

    init() {}
}

/// Страница списка.
struct MailPage: Sendable {
    var rows: [MailHeader]
    /// За этой страницей есть ещё строки.
    var hasMore: Bool
}

/// Указатели писем. Актор: вся работа с файлом идёт вне главного потока.
/// - Запертый Kaban: всё, кроме функций с приставкой `sync`, бросает `MailError(.locked)`.
/// - Функции `sync…` — вход для синхронизации и уборки: замок не спрашивают (письма складываются и при запертом Kaban).
/// - Повреждённый файл (или файл другой версии) стирается и создаётся пустым; `rebuilds` считает такие случаи.
/// Заполняет: ML4 (через `MailSyncDoor`), ML5 (отметки). Читает: ML5 (страницы, счётчики), ML4 (закладки).
actor MailIndex {
    /// Версия схемы файла `mail.sqlite` — своя, к основной базе отношения не имеет.
    static let schemaVersion = 1

    nonisolated let paths: MailPaths
    private let isLocked: MailLockCheck
    private var db: SQLiteDatabase?
    /// Порядок ящиков, записанный во вспомогательную таблицу (для сортировки «по ящику»).
    private var storedOrder: [UUID]?
    /// Сколько раз файл пересоздавался из-за порчи.
    private(set) var rebuilds = 0

    init(paths: MailPaths = .standard, isLocked: @escaping MailLockCheck = MailLock.kaban) {
        (self.paths, self.isLocked) = (paths, isLocked)
    }

    // MARK: Файл

    private static let schema = """
        CREATE TABLE IF NOT EXISTS messages(
            box TEXT NOT NULL, folder INTEGER NOT NULL, validity INTEGER NOT NULL, uid INTEGER NOT NULL,
            from_name TEXT NOT NULL, from_addr TEXT NOT NULL, from_key TEXT NOT NULL, sort_from TEXT NOT NULL,
            to_list TEXT NOT NULL, subject TEXT NOT NULL, date REAL NOT NULL, size INTEGER NOT NULL, preview TEXT NOT NULL,
            code TEXT, link TEXT, has_code INTEGER NOT NULL, has_link INTEGER NOT NULL, attachments INTEGER NOT NULL,
            is_read INTEGER NOT NULL, is_important INTEGER NOT NULL, search TEXT NOT NULL,
            PRIMARY KEY(box, folder, validity, uid)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS m_date ON messages(date DESC, box, folder, validity, uid, is_read, is_important, has_code, has_link, from_key);
        CREATE INDEX IF NOT EXISTS m_box_date ON messages(box, date DESC);
        CREATE INDEX IF NOT EXISTS m_sender ON messages(sort_from, date DESC);
        CREATE INDEX IF NOT EXISTS m_unread ON messages(box, folder) WHERE is_read=0;
        CREATE TABLE IF NOT EXISTS cursors(
            box TEXT NOT NULL, folder INTEGER NOT NULL, server_name TEXT NOT NULL, validity INTEGER NOT NULL,
            highest INTEGER NOT NULL, synced REAL, PRIMARY KEY(box, folder)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS boxorder(pos INTEGER PRIMARY KEY, box TEXT NOT NULL);
        """

    private func database() throws -> SQLiteDatabase {
        if let db { return db }
        try MailPaths.ensureFolder(paths.root)
        do {
            let opened: SQLiteDatabase
            do { opened = try open() } catch let e as SQLError where e.isCorruption {
                wipe()
                rebuilds += 1
                opened = try open()
            }
            db = opened
            return opened
        } catch {
            throw MailError(.other, detail: "mail index does not open")
        }
    }

    private func open() throws -> SQLiteDatabase {
        let d = try SQLiteDatabase(path: paths.indexFile.path)
        let version = d.userVersion
        // Файл другой версии (новее или незнакомый) — это кэш: проще собрать заново, чем гадать о его устройстве.
        if version != 0, version != Self.schemaVersion { throw SQLError(message: "mail index of another version", code: SQLITE_NOTADB) }
        try d.execute(Self.schema)
        if version == 0 { d.userVersion = Self.schemaVersion }
        try? FileManager.default.setAttributes([.posixPermissions: SecureFile.permissions], ofItemAtPath: paths.indexFile.path)
        return d
    }

    /// Стереть файл указателей вместе со спутниками.
    private func wipe() {
        db = nil
        storedOrder = nil
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: paths.indexFile.path + suffix) }
    }

    /// Работа с базой. Порча файла — он стирается (следующий вызов создаст пустой), наружу уходит `MailError`.
    private func with<T>(_ body: (SQLiteDatabase) throws -> T) throws -> T {
        let d = try database()
        do { return try body(d) } catch let e as SQLError {
            if e.isCorruption {
                wipe()
                rebuilds += 1
            }
            throw MailError(.other, detail: "mail index error \(e.code)")
        }
    }

    private func gate() async throws {
        if await isLocked() { throw MailError(.locked) }
    }

    /// Закрыть файл (тесты, выход). Следующее обращение откроет его снова.
    func close() {
        db = nil
        storedOrder = nil
    }

    // MARK: Строка ↔ заголовок

    private static let columns = "m.box, m.folder, m.validity, m.uid, m.from_name, m.from_addr, m.to_list, m.subject, m.date, m.size, m.preview, m.code, m.link, m.attachments, m.is_read, m.is_important"
    private static let insertColumns = "box, folder, validity, uid, from_name, from_addr, from_key, sort_from, to_list, subject, date, size, preview, code, link, has_code, has_link, attachments, is_read, is_important, search"
    private static let insertWidth = 21
    /// Повторная запись письма из синхронизации: местные отметки остаются; начало текста и найденное не затираются пустым.
    private static let onConflict = """
         ON CONFLICT(box, folder, validity, uid) DO UPDATE SET
            from_name=excluded.from_name, from_addr=excluded.from_addr, from_key=excluded.from_key, sort_from=excluded.sort_from,
            to_list=excluded.to_list, subject=excluded.subject, date=excluded.date, size=excluded.size,
            search=CASE WHEN excluded.preview='' AND messages.preview<>'' THEN messages.search ELSE excluded.search END,
            preview=CASE WHEN excluded.preview='' THEN messages.preview ELSE excluded.preview END,
            code=COALESCE(excluded.code, messages.code), link=COALESCE(excluded.link, messages.link),
            has_code=MAX(excluded.has_code, messages.has_code), has_link=MAX(excluded.has_link, messages.has_link),
            attachments=excluded.attachments
        """

    private static func number(_ folder: MailFolder) -> Int { folder == .inbox ? 0 : 1 }
    private static func folder(_ number: Int) -> MailFolder { number == 0 ? .inbox : .spam }

    /// Получатели одной строкой: имя и адрес через знак U+001F, записи через U+001E (сами эти знаки из текста убираются).
    private static func pack(_ list: [MailAddress]) -> String {
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "\u{1F}", with: " ").replacingOccurrences(of: "\u{1E}", with: " ") }
        return list.map { clean($0.name) + "\u{1F}" + clean($0.address) }.joined(separator: "\u{1E}")
    }

    private static func unpack(_ s: String) -> [MailAddress] {
        guard !s.isEmpty else { return [] }
        return s.split(separator: "\u{1E}", omittingEmptySubsequences: false).map {
            let parts = $0.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            return MailAddress(name: String(parts.first ?? ""), address: parts.count > 1 ? String(parts[1]) : "")
        }
    }

    private static func values(_ h: MailHeader) -> [SQLConvertible] {
        let search = [h.from.name, h.from.address, h.subject, h.preview].joined(separator: "\n").lowercased()
        return [h.box.uuidString, number(h.folder), Int(h.uidValidity), Int(h.uid), h.from.name, h.from.address, h.from.key, h.from.shown.lowercased(),
                pack(h.to), h.subject, h.date, h.size, h.preview, h.found.code, h.found.link?.absoluteString,
                h.found.code != nil, h.found.link != nil, h.hasAttachments, h.isRead, h.isImportant, search]
    }

    private static func header(_ r: SQLRow) -> MailHeader? {
        guard let box = r.uuid("box"), let date = r.date("date") else { return nil }
        let key = MailMessageKey(box: box, folder: folder(r.int("folder")), uidValidity: UInt32(clamping: r.int("validity")), uid: UInt32(clamping: r.int("uid")))
        return MailHeader(key: key, from: MailAddress(name: r.string("from_name"), address: r.string("from_addr")), to: unpack(r.string("to_list")),
                          subject: r.string("subject"), date: date, size: r.int("size"), preview: r.string("preview"),
                          found: MailFound(code: r.optString("code"), link: r.optString("link").flatMap(URL.init(string:))),
                          hasAttachments: r.bool("attachments"), isRead: r.bool("is_read"), isImportant: r.bool("is_important"))
    }

    private static func json(_ strings: [String]) -> String {
        (try? JSONEncoder().encode(strings)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private static let keyMatch = "box=? AND folder=? AND validity=? AND uid=?"
    private static func keyArgs(_ k: MailMessageKey) -> [SQLConvertible] { [k.box.uuidString, number(k.folder), Int(k.uidValidity), Int(k.uid)] }

    // MARK: Запрос списка

    /// Условия запроса и их значения.
    private static func conditions(_ q: MailQuery) -> (sql: String, args: [SQLConvertible]) {
        var parts: [String] = []
        var args: [SQLConvertible] = []
        let senderKeys = q.pinned.senders.flatMap { box, list in list.map { box.uuidString + "|" + $0.lowercased() } }
        func important() {
            parts.append("(m.is_important=1 OR m.box IN (SELECT value FROM json_each(?)) OR (m.box || '|' || m.from_key) IN (SELECT value FROM json_each(?)))")
            args.append(Array(q.pinned.boxes).sqlList)
            args.append(json(senderKeys))
        }
        switch q.view {
        case .all: break
        case .codes:
            parts.append("m.has_code=1 AND m.date>=?")
            args.append(q.now.addingTimeInterval(-MailQuery.codesWindow))
        case .important: important()
        case .unread: parts.append("m.is_read=0")
        }
        if let boxes = q.boxes {
            if boxes.count == 1, let one = boxes.first {
                parts.append("m.box=?")
                args.append(one.uuidString)
            } else {
                parts.append("m.box IN (SELECT value FROM json_each(?))")
                args.append(Array(boxes).sqlList)
            }
        }
        if let folder = q.folder { parts.append("m.folder=\(number(folder))") }
        if q.unreadOnly, q.view != .unread { parts.append("m.is_read=0") }
        if q.withCode, q.view != .codes { parts.append("m.has_code=1") }
        if q.withLink { parts.append("m.has_link=1") }
        if q.importantOnly, q.view != .important { important() }
        if q.pinnedSendersOnly {
            parts.append("(m.box || '|' || m.from_key) IN (SELECT value FROM json_each(?))")
            args.append(json(senderKeys))
        }
        for word in q.search.lowercased().split(whereSeparator: \.isWhitespace) {
            parts.append("instr(m.search, ?) > 0")
            args.append(String(word))
        }
        return (parts.isEmpty ? "" : " WHERE " + parts.joined(separator: " AND "), args)
    }

    /// Порядок ящиков — во вспомогательную таблицу; переписывается, только когда изменился.
    private func storeOrder(_ order: [UUID], _ d: SQLiteDatabase) throws {
        guard storedOrder != order else { return }
        try d.transaction {
            try d.run("DELETE FROM boxorder")
            var seen: Set<UUID> = []
            let unique = order.filter { seen.insert($0).inserted }
            for start in stride(from: 0, to: unique.count, by: 200) {
                let chunk = unique[start..<min(start + 200, unique.count)]
                var args: [SQLConvertible] = []
                for (i, id) in chunk.enumerated() {
                    args.append(start + i)
                    args.append(id.uuidString)
                }
                try d.run("INSERT INTO boxorder(pos, box) VALUES " + Array(repeating: "(?,?)", count: chunk.count).joined(separator: ","), args)
            }
        }
        storedOrder = order
    }

    /// Для ⌘K читаем только тему и отправителя. Никаких тел, кодов, ссылок и адресов получателей.
    struct QuickHeader: Sendable {
        let key: MailMessageKey
        let subject: String
        let from: MailAddress
        let date: Date
    }

    /// Короче этого запрос по письмам не ищем: одна буква есть почти в каждом письме, а перебор идёт по всей базе.
    static let quickMinLength = 2
    static func quickSearchable(_ words: [String]) -> Bool {
        words.isEmpty || words.contains { $0.count >= quickMinLength }
    }

    /// Запрос для ⌘K. Один ящик — `box = ?`: свежие письма идут по индексу `m_box_date`, а не по `m_date` всей базы
    /// (иначе окно профиля с маленьким ящиком перебирало чужие письма, пока не наберёт своих).
    static func quickSQL(words: [String], boxes: Set<UUID>, limit: Int) -> (sql: String, args: [SQLConvertible]) {
        var args: [SQLConvertible] = []
        var sql = "SELECT box, folder, validity, uid, subject, from_name, from_addr, date FROM messages WHERE "
        if boxes.count == 1, let one = boxes.first {
            sql += "box = ?"
            args.append(one)
        } else {
            sql += "box IN (SELECT value FROM json_each(?))"
            args.append(Array(boxes).sqlList)
        }
        for word in words.prefix(QuickOpenText.termLimit) {
            // Поле search включает начало текста. Само по себе совпадение в нём не годится.
            sql += " AND instr(search, ?) > 0 AND kaban_contains(subject || char(10) || from_name || char(10) || from_addr, ?)"
            args.append(word.lowercased())
            args.append(word)
        }
        sql += " ORDER BY \(words.isEmpty ? "" : "+")date DESC, box, folder, validity, uid LIMIT ?"
        args.append(limit)
        return (sql, args)
    }

    /// Каким путём база пойдёт по запросу ⌘K (для тестов: какой индекс выбран).
    func quickPlan(words: [String], boxes: Set<UUID>, limit: Int) throws -> [String] {
        let q = Self.quickSQL(words: words, boxes: boxes, limit: limit)
        return try with { try $0.query("EXPLAIN QUERY PLAN " + q.sql, q.args).map { $0.string("detail") } }
    }

    func quickHeaders(words: [String], boxes: Set<UUID>, limit: Int) async throws -> [QuickHeader] {
        try Task.checkCancellation()
        try await gate()
        guard !boxes.isEmpty, limit > 0, Self.quickSearchable(words) else { return [] }
        let (sql, args) = Self.quickSQL(words: words, boxes: boxes, limit: limit)
        let result = try with { d -> [QuickHeader] in
            var rows: [QuickHeader] = []
            try d.read(sql, args, cancellable: true) { row in
                guard let box = row.uuid("box"), let date = row.date("date") else { return }
                let key = MailMessageKey(box: box, folder: Self.folder(row.int("folder")),
                                         uidValidity: UInt32(clamping: row.int("validity")), uid: UInt32(clamping: row.int("uid")))
                let from = MailAddress(name: row.string("from_name"), address: row.string("from_addr"))
                rows.append(QuickHeader(key: key, subject: row.string("subject"), from: from, date: date))
            }
            return rows
        }
        try Task.checkCancellation()
        try await gate()
        return result
    }

    /// Страница списка: `MailQuery.pageSize` строк, `number` с нуля.
    func page(_ query: MailQuery, number: Int = 0) async throws -> MailPage {
        try await gate()
        return try with { d in
            let (filter, args) = Self.conditions(query)
            var sql = "SELECT \(Self.columns) FROM "
            let scan = query.search.contains { !$0.isWhitespace } ? "+" : ""
            switch query.sort {
            // Поиск читает текст каждой строки. Идти при этом по порядку сортировки — сто тысяч прыжков по файлу ради редкой
            // находки; знак «+» велит читать таблицу подряд и отсортировать только найденное.
            case .date: sql += "messages m" + filter + " ORDER BY \(scan)m.date DESC, m.box, m.folder, m.validity, m.uid"
            case .sender: sql += "messages m" + filter + " ORDER BY \(scan)m.sort_from, m.date DESC, m.box, m.folder, m.validity, m.uid"
            case .box:
                try storeOrder(query.boxOrder, d)
                sql += "boxorder o CROSS JOIN messages m ON m.box=o.box" + filter + " ORDER BY o.pos, m.date DESC, m.folder, m.validity, m.uid"
            }
            sql += " LIMIT \(MailQuery.pageSize + 1) OFFSET \(max(0, number) * MailQuery.pageSize)"
            var rows: [MailHeader] = []
            rows.reserveCapacity(MailQuery.pageSize + 1)
            try d.read(sql, args) { if let h = Self.header($0) { rows.append(h) } }
            let more = rows.count > MailQuery.pageSize
            if more { rows.removeLast(rows.count - MailQuery.pageSize) }
            return MailPage(rows: rows, hasMore: more)
        }
    }

    /// Сколько писем подходит под запрос (для полосы прокрутки и подписи «найдено N»).
    func count(_ query: MailQuery) async throws -> Int {
        try await gate()
        return try with { d in
            let (filter, args) = Self.conditions(query)
            if query.sort == .box {
                try storeOrder(query.boxOrder, d)
                return Int(try d.scalar("SELECT COUNT(*) FROM boxorder o CROSS JOIN messages m ON m.box=o.box" + filter, args).int ?? 0)
            }
            return Int(try d.scalar("SELECT COUNT(*) FROM messages m" + filter, args).int ?? 0)
        }
    }

    /// Счётчики непрочитанного по всем ящикам одним запросом; ящики без непрочитанного в ответ не входят.
    func unreadCounts(folder: MailFolder? = nil) async throws -> [UUID: Int] {
        try await gate()
        return try with { d in
            var out: [UUID: Int] = [:]
            let only = folder.map { " AND folder=\(Self.number($0))" } ?? ""
            try d.read("SELECT box, COUNT(*) AS n FROM messages WHERE is_read=0\(only) GROUP BY box") { r in
                if let id = r.uuid("box") { out[id] = r.int("n") }
            }
            return out
        }
    }

    /// Один заголовок; `nil` — такого письма в кэше нет.
    func header(_ key: MailMessageKey) async throws -> MailHeader? {
        try await gate()
        return try syncHeader(key)
    }

    // MARK: Местные отметки

    /// Отметка «прочитано» (местная: сервер о ней не узнаёт).
    func setRead(_ read: Bool, _ keys: [MailMessageKey]) async throws {
        try await gate()
        try mark("is_read", read, keys)
    }

    /// Отметка «важное», поставленная рукой.
    func setImportant(_ important: Bool, _ keys: [MailMessageKey]) async throws {
        try await gate()
        try mark("is_important", important, keys)
    }

    /// Отметить прочитанным всё в ящиках; `nil` — во всех.
    func setAllRead(in boxes: Set<UUID>?) async throws {
        try await gate()
        try with { d -> Void in
            if let boxes {
                try d.run("UPDATE messages SET is_read=1 WHERE is_read=0 AND box IN (SELECT value FROM json_each(?))", [Array(boxes).sqlList])
            } else {
                try d.run("UPDATE messages SET is_read=1 WHERE is_read=0")
            }
        }
    }

    private func mark(_ column: String, _ on: Bool, _ keys: [MailMessageKey]) throws {
        try with { d in
            try d.transaction {
                for k in keys { try d.run("UPDATE messages SET \(column)=? WHERE \(Self.keyMatch)", [on as SQLConvertible] + Self.keyArgs(k)) }
            }
        }
    }

    /// Убрать письма из кэша (тела стирает `MailBodies.delete`).
    func delete(_ keys: [MailMessageKey]) async throws {
        try await gate()
        try syncDelete(keys)
    }

    // MARK: Вход для синхронизации и уборки (замок не спрашивается)

    /// Записать заголовки пачкой — одной операцией. Письмо, которое уже есть, обновляется; отметки «прочитано» и
    /// «важное» остаются местными, начало текста и найденный код пустым значением не затираются.
    func syncSave(_ headers: [MailHeader]) throws {
        guard !headers.isEmpty else { return }
        try with { d in
            try d.transaction {
                let step = 100
                let row = "(" + Array(repeating: "?", count: Self.insertWidth).joined(separator: ",") + ")"
                let full = "INSERT INTO messages(\(Self.insertColumns)) VALUES " + Array(repeating: row, count: step).joined(separator: ",") + Self.onConflict
                for start in stride(from: 0, to: headers.count, by: step) {
                    let chunk = headers[start..<min(start + step, headers.count)]
                    var args: [SQLConvertible] = []
                    args.reserveCapacity(chunk.count * Self.insertWidth)
                    for h in chunk { args.append(contentsOf: Self.values(h)) }
                    let sql = chunk.count == step ? full
                        : "INSERT INTO messages(\(Self.insertColumns)) VALUES " + Array(repeating: row, count: chunk.count).joined(separator: ",") + Self.onConflict
                    try d.run(sql, args)
                }
            }
        }
    }

    func syncHeader(_ key: MailMessageKey) throws -> MailHeader? {
        try with { d in
            try d.query("SELECT \(Self.columns) FROM messages m WHERE m.box=? AND m.folder=? AND m.validity=? AND m.uid=?", Self.keyArgs(key)).first.flatMap(Self.header)
        }
    }

    func syncDelete(_ keys: [MailMessageKey]) throws {
        guard !keys.isEmpty else { return }
        try with { d in
            try d.transaction {
                for k in keys { try d.run("DELETE FROM messages WHERE \(Self.keyMatch)", Self.keyArgs(k)) }
            }
        }
    }

    /// «Закладка» папки; `nil` — папку ещё не читали (или кэш пересоздан).
    func syncCursor(box: UUID, folder: MailFolder) throws -> MailFolderCursor? {
        try with { d in
            try d.query("SELECT * FROM cursors WHERE box=? AND folder=?", [box.uuidString, Self.number(folder)]).first.map {
                MailFolderCursor(box: box, folder: folder, serverName: $0.string("server_name"), uidValidity: UInt32(clamping: $0.int("validity")),
                                 highestUID: UInt32(clamping: $0.int("highest")), syncedAt: $0.date("synced"))
            }
        }
    }

    /// Записать «закладку». Если поколение папки (UIDVALIDITY) сменилось, кэш папки сбрасывается: указатели прежних
    /// поколений стираются (тела стирает `MailSyncDoor.saveCursor` / `MailBodies.syncDropFolder`). Возвращает «поколение сменилось».
    @discardableResult
    func syncSaveCursor(_ cursor: MailFolderCursor) throws -> Bool {
        let before = try syncCursor(box: cursor.box, folder: cursor.folder)
        let changed = before.map { $0.uidValidity != cursor.uidValidity } ?? false
        try with { d in
            try d.transaction {
                let folder = Self.number(cursor.folder)
                try d.run("DELETE FROM messages WHERE box=? AND folder=? AND validity<>?", [cursor.box.uuidString, folder, Int(cursor.uidValidity)])
                try d.run("""
                    INSERT INTO cursors(box, folder, server_name, validity, highest, synced) VALUES (?,?,?,?,?,?)
                    ON CONFLICT(box, folder) DO UPDATE SET server_name=excluded.server_name, validity=excluded.validity, highest=excluded.highest, synced=excluded.synced
                    """, [cursor.box.uuidString, folder, cursor.serverName, Int(cursor.uidValidity), Int(cursor.highestUID), cursor.syncedAt])
            }
        }
        return changed
    }

    /// Номера писем папки, уже лежащие в кэше.
    func syncUIDs(box: UUID, folder: MailFolder, uidValidity: UInt32) throws -> Set<UInt32> {
        try with { d in
            var out: Set<UInt32> = []
            try d.read("SELECT uid FROM messages WHERE box=? AND folder=? AND validity=?", [box.uuidString, Self.number(folder), Int(uidValidity)]) {
                out.insert(UInt32(clamping: $0.int("uid")))
            }
            return out
        }
    }

    /// Стереть всё о ящике: указатели и «закладки».
    func syncDropBox(_ box: UUID) throws {
        try with { d in
            try d.transaction {
                try d.run("DELETE FROM messages WHERE box=?", [box.uuidString])
                try d.run("DELETE FROM cursors WHERE box=?", [box.uuidString])
            }
        }
    }

    /// Уборка по сроку: стереть указатели писем старше даты. Возвращает число стёртых.
    func syncDropOlder(than date: Date) throws -> Int {
        try with { d in
            let before = d.changeCount
            try d.run("DELETE FROM messages WHERE date<?", [date])
            return d.changeCount - before
        }
    }

    /// Уборка: стереть указатели и «закладки» ящиков, которых нет в списке живых. Возвращает число стёртых указателей.
    func syncDropBoxes(except known: Set<UUID>) throws -> Int {
        try with { d in
            var gone = 0
            let list = Array(known).sqlList
            try d.transaction {
                let before = d.changeCount
                try d.run("DELETE FROM messages WHERE box NOT IN (SELECT value FROM json_each(?))", [list])
                gone = d.changeCount - before
                try d.run("DELETE FROM cursors WHERE box NOT IN (SELECT value FROM json_each(?))", [list])
            }
            return gone
        }
    }

    /// Уборка: имена файлов тел (`<папка>/<поколение>-<номер>.eml`), у которых есть указатель, — по ящику.
    func syncBodyNames(box: UUID) throws -> Set<String> {
        try with { d in
            var out: Set<String> = []
            try d.read("SELECT folder, validity, uid FROM messages WHERE box=?", [box.uuidString]) {
                out.insert(Self.folder($0.int("folder")).rawValue + "/\($0.int("validity"))-\($0.int("uid")).eml")
            }
            return out
        }
    }

    /// Сколько всего указателей (тесты, отчёт уборки).
    func syncTotal() throws -> Int {
        try with { Int(try $0.scalar("SELECT COUNT(*) FROM messages").int ?? 0) }
    }
}
