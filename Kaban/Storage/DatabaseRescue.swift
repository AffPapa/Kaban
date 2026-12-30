import AppKit
import SQLite3

/// Повреждённая база: заметить порчу при открытии и перенести в новую базу всё, что читается.
/// Без этого одна испорченная страница файла означала пустой список профилей.
@MainActor
enum DatabaseRescue {
    /// Файл базы цел. Порчу SQLite замечает, только дойдя до испорченной страницы, — а это было бы уже в хранилищах,
    /// которые принимают ошибку чтения за «записей нет».
    static func requireReadable(_ db: SQLiteDatabase) throws {
        let found = try db.query("PRAGMA quick_check").compactMap { $0.values.first?.string }
        // «NULL value in …» — нарушенное правило столбца, а не порча файла.
        if let bad = found.first(where: { $0 != "ok" && !$0.hasPrefix("NULL value") }) { throw SQLError(message: bad, code: SQLITE_CORRUPT) }
    }

    /// Новая база той же версии, что повреждённая, — со всеми строками, которые удалось прочитать. До нынешней версии её
    /// доводит обычный перенос при открытии. Повреждённый файл только читается.
    static func copy(from broken: URL, to url: URL, busyTimeout: Int32 = 3000) throws {
        let old = try SQLiteDatabase(path: broken.path, busyTimeout: busyTimeout, readOnly: true)
        let version = Int(try old.scalar("PRAGMA user_version").int ?? 0)
        guard version > 0 else { return }
        let new = try SQLiteDatabase(path: url.path)
        try Schema.migrate(new, upTo: version)
        ProfileStore.addMissingColumns(new)
        // Постоянные номера профилей живут в таблице вне миграций (01-Н45): без неё спасённая база раздала бы номера заново.
        if (try? old.scalar("SELECT 1 FROM sqlite_master WHERE type='table' AND name='profile_numbers'").int) == 1 { ProfileNumbers.ensureTable(new) }
        try new.execute("PRAGMA foreign_keys=OFF")
        let tables = try new.query("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'").map { $0.string("name") }
        try new.transaction {
            for table in tables { try copy(table, from: old, to: new) }
            // Строки, чья «родительская» запись не прочиталась: профиль остаётся (без группы), остальное без неё не имеет смысла.
            try new.run("UPDATE profiles SET group_id=NULL WHERE group_id NOT IN (SELECT id FROM profile_groups)")
            for r in try new.query("PRAGMA foreign_key_check") {
                try new.run("DELETE FROM \(r.string("table")) WHERE rowid=?", [r["rowid"]])
            }
        }
        // Один файл без журнала рядом: новая база встаёт на место одним переименованием.
        try new.execute("PRAGMA journal_mode=DELETE")
    }

    /// Ошибка не о порче файла, а о том, что он сейчас недоступен (занят, закрыт правами, не хватило памяти):
    /// таблицу из-за неё «пустой» считать нельзя — спасение прерывается и повторяется позже.
    static func isPassing(_ error: Error) -> Bool {
        guard let e = error as? SQLError else { return false }
        return e.isBusy || [SQLITE_PERM, SQLITE_AUTH, SQLITE_CANTOPEN, SQLITE_NOMEM, SQLITE_INTERRUPT, SQLITE_PROTOCOL].contains(e.code)
    }

    private static func copy(_ table: String, from old: SQLiteDatabase, to new: SQLiteDatabase) throws {
        let known = Set(try new.query("PRAGMA table_info(\(table))").map { $0.string("name") })
        var columns: [SQLRow] = []
        do { columns = try old.query("PRAGMA table_info(\(table))") } catch {
            if isPassing(error) { throw error }
        }
        let names = columns.map { $0.string("name") }.filter(known.contains)
        guard !names.isEmpty else { return }
        // С начала до испорченного места, затем с конца до него же.
        var rows: [Int64: SQLRow] = [:]
        for order in ["ASC", "DESC"] {
            do {
                try old.read("SELECT rowid AS rescue_id,\(names.joined(separator: ",")) FROM \(table) NOT INDEXED ORDER BY rowid \(order)") { r in
                    if let id = r["rescue_id"].int { rows[id] = r }
                }
                break
            } catch {
                if isPassing(error) { throw error }
                continue
            }
        }
        // Готовые этапы новая база заводит сама; прочитались прежние — удалённые человеком не возвращаем.
        if table == "profile_stages", !rows.isEmpty { try new.run("DELETE FROM profile_stages") }
        let marks = Array(repeating: "?", count: names.count).joined(separator: ",")
        for (_, r) in rows.sorted(by: { $0.key < $1.key }) {
            // Строка с мусором вместо значений базой не принимается — остальные из-за неё не теряем.
            do { try new.run("INSERT OR REPLACE INTO \(table)(\(names.joined(separator: ","))) VALUES(\(marks))", names.map { r[$0] }) } catch {
                if let e = error as? SQLError, e.isWriteFailure { throw e }   // не строка плохая, а диск: половину данных не переносим
            }
        }
    }
}

/// «Изменения не сохраняются»: база перестала принимать записи (кончилось место, диск отключили).
/// Одно окно, повтор — не раньше чем через десять минут: записи идут постоянно, а причина одна.
@MainActor
final class WriteFailureNotice {
    static let shared = WriteFailureNotice()
    static let pause: TimeInterval = 600
    private var shownAt: Date?
    var present: (String) -> Void = { text in
        let a = NSAlert(String(localized: "Изменения не сохраняются"), text)
        a.alertStyle = .critical
        a.runModal()
    }

    static func text(_ error: SQLError) -> String {
        error.code == SQLITE_FULL
            ? String(localized: "На диске закончилось место. Освободите его — Kaban продолжит сохранять сам. То, что вы меняли только что, проверьте.")
            : String(localized: "Не получается записать данные на диск. Перезапустите Kaban; если окно появится снова — проверьте диск в «Дисковой утилите».")
    }

    func show(_ error: SQLError, now: Date = Date()) {
        if let shownAt, now.timeIntervalSince(shownAt) >= 0, now.timeIntervalSince(shownAt) < Self.pause { return }
        shownAt = now
        let text = Self.text(error)
        // Не из середины записи: окно крутит свою очередь событий, а транзакция ещё открыта.
        DispatchQueue.main.async { [present] in present(text) }
    }
}
