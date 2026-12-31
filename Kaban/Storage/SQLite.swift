import Foundation
import SQLite3

/// Тонкая обёртка над системным SQLite (режим WAL). Все вызовы — с главного потока:
/// объём метаданных браузера маленький, а так нет гонок.
enum SQLValue: Equatable, Sendable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    var string: String? { if case .text(let s) = self { return s }; return nil }
    var int: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int64(d)
        default: return nil
        }
    }
    var double: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }
    var data: Data? { if case .blob(let d) = self { return d }; return nil }
    var bool: Bool { (int ?? 0) != 0 }
}

protocol SQLConvertible { var sqlValue: SQLValue { get } }
extension String: SQLConvertible { var sqlValue: SQLValue { .text(self) } }
extension Int: SQLConvertible { var sqlValue: SQLValue { .int(Int64(self)) } }
extension Int64: SQLConvertible { var sqlValue: SQLValue { .int(self) } }
extension Double: SQLConvertible { var sqlValue: SQLValue { .double(self) } }
extension Bool: SQLConvertible { var sqlValue: SQLValue { .int(self ? 1 : 0) } }
extension Data: SQLConvertible { var sqlValue: SQLValue { .blob(self) } }
extension UUID: SQLConvertible { var sqlValue: SQLValue { .text(uuidString) } }
extension Date: SQLConvertible { var sqlValue: SQLValue { .double(timeIntervalSince1970) } }
extension Optional: SQLConvertible where Wrapped: SQLConvertible {
    var sqlValue: SQLValue { self?.sqlValue ?? .null }
}
extension [UUID] {
    /// Список номеров одним аргументом: `WHERE id IN (SELECT value FROM json_each(?))`.
    var sqlList: String { "[" + map { "\"\($0.uuidString)\"" }.joined(separator: ",") + "]" }
}
extension SQLValue: SQLConvertible { var sqlValue: SQLValue { self } }

struct SQLRow {
    /// Имена столбцов — одни на весь ответ: на 5000 профилей по 20 столбцов это сто тысяч строк и пять тысяч словарей,
    /// которые больше не создаются.
    final class Header: Sendable {
        let index: [String: Int]
        init(_ names: [String]) { index = Dictionary(names.enumerated().map { ($1, $0) }, uniquingKeysWith: { _, last in last }) }
    }
    let header: Header
    let values: [SQLValue]
    /// Вся строка словарём — для сверок целиком; обычное чтение идёт по имени столбца.
    var columns: [String: SQLValue] { header.index.mapValues { values[$0] } }
    subscript(_ name: String) -> SQLValue { header.index[name].map { values[$0] } ?? .null }
    func string(_ n: String) -> String { self[n].string ?? "" }
    func optString(_ n: String) -> String? { self[n].string }
    func int(_ n: String) -> Int { Int(self[n].int ?? 0) }
    func bool(_ n: String) -> Bool { self[n].bool }
    func date(_ n: String) -> Date? { self[n].double.map { Date(timeIntervalSince1970: $0) } }
    func uuid(_ n: String) -> UUID? { self[n].string.flatMap(UUID.init(uuidString:)) }
    func data(_ n: String) -> Data? { self[n].data }
}

struct SQLError: Error, CustomStringConvertible {
    let message: String
    /// Код SQLite (основной, без расширения): по нему отличаем «база испорчена» от «занята» или «нет места».
    var code: Int32 = SQLITE_ERROR
    var description: String { message }

    /// Файл действительно испорчен или это вовсе не база. Только в этом случае базу можно отодвинуть и начать заново.
    var isCorruption: Bool { code == SQLITE_CORRUPT || code == SQLITE_NOTADB }
    /// Диск не принял запись. «Занята» и нарушенное правило таблицы сюда не входят: их разбирает тот, кто писал.
    var isWriteFailure: Bool { isCorruption || [SQLITE_FULL, SQLITE_IOERR, SQLITE_READONLY, SQLITE_CANTOPEN].contains(code) }
    /// База занята другим соединением (например, второй копией программы) — надо подождать и повторить.
    var isBusy: Bool { code == SQLITE_BUSY || code == SQLITE_LOCKED }
}

final class SQLiteDatabase {
    private var handle: OpaquePointer?
    private var savepointCounter = 0
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Запись не удалась из-за диска или порчи файла (нет места, ошибка чтения, нет прав). Большинство хранилищ такую
    /// ошибку не показывают сами — без этого человек работал бы дальше, не зная, что ничего не сохраняется.
    var onWriteFailure: ((SQLError) -> Void)?

    /// `busyTimeout` — сколько миллисекунд ждать, пока другое соединение отпустит базу.
    /// `readOnly` — только прочесть (спасение данных из повреждённой копии): сам файл не меняется.
    init(path: String, busyTimeout: Int32 = 3000, readOnly: Bool = false) throws {
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE) | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close_v2(handle)
            handle = nil
            throw SQLError(message: msg, code: rc & 0xFF)
        }
        // Ожидание — первой командой: переход в WAL при чужом чтении без него сразу даёт «database is locked».
        sqlite3_busy_timeout(handle, busyTimeout)
        // LIKE меняет регистр только у ASCII. Функция действует на соединение, схема базы прежняя.
        let result = sqlite3_create_function_v2(handle, "kaban_contains", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC | SQLITE_DIRECTONLY, nil, { context, _, args in
            guard let args, let title = sqlite3_value_text(args[0]), let query = sqlite3_value_text(args[1]) else {
                sqlite3_result_int(context, 0)
                return
            }
            let found = String(cString: title).range(of: String(cString: query), options: .caseInsensitive) != nil
            sqlite3_result_int(context, found ? 1 : 0)
        }, nil, nil, nil)
        guard result == SQLITE_OK else { throw lastError("kaban_contains") }
        if readOnly { return }
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA foreign_keys=ON")
    }

    /// База в памяти — для тестов.
    static func inMemory() throws -> SQLiteDatabase { try SQLiteDatabase(path: ":memory:") }

    /// Сколько строк это соединение изменило за всё время (вставки, правки, удаления, в том числе каскадные):
    /// не изменилось — прочитанное раньше ещё верно. Откат транзакции число не уменьшает.
    var changeCount: Int { Int(sqlite3_total_changes(handle)) }

    deinit { sqlite3_close_v2(handle) }

    /// Файл открылся только для чтения (нет прав, том защищён от записи): SQLite об этом при открытии не говорит.
    func requireWritable() throws {
        if sqlite3_db_readonly(handle, "main") == 1 { throw Self.readOnlyError }
    }
    static var readOnlyError: SQLError { SQLError(message: "attempt to write a readonly database", code: SQLITE_READONLY) }

    func execute(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw reported(SQLError(message: msg + " — " + sql, code: rc & 0xFF))
        }
    }

    @discardableResult
    func run(_ sql: String, _ args: [SQLConvertible] = []) throws -> Int64 {
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw reported(lastError(sql)) }
        return sqlite3_last_insert_rowid(handle)
    }

    func query(_ sql: String, _ args: [SQLConvertible] = []) throws -> [SQLRow] {
        var rows: [SQLRow] = []
        try read(sql, args) { rows.append($0) }
        return rows
    }

    /// Построчное чтение: при ошибке посередине всё, что успело прочитаться, уже отдано в `row`.
    /// Условие для `cancellable`: только на соединении с одним владельцем (актёр, как `MailIndex`). Обработчик хода
    /// (`sqlite3_progress_handler`) один на соединение: при общем соединении отмена одной задачи прервала бы чужой запрос,
    /// а конец одного чтения снял бы обработчик у другого.
    func read(_ sql: String, _ args: [SQLConvertible] = [], cancellable: Bool = false, row: (SQLRow) -> Void) throws {
        let stmt = try prepare(sql, args)
        defer { sqlite3_finalize(stmt) }
        // Устанавливаем только на время длинного чтения. Замена запроса не прерывает записи или следующее чтение.
        if cancellable {
            try Task.checkCancellation()
            sqlite3_progress_handler(handle, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        }
        defer { if cancellable { sqlite3_progress_handler(handle, 0, nil, nil) } }
        var header: SQLRow.Header?
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            if cancellable, rc == SQLITE_INTERRUPT, Task.isCancelled { throw CancellationError() }
            guard rc == SQLITE_ROW else { throw lastError(sql) }
            let count = sqlite3_column_count(stmt)
            // Имена — после первого шага: если таблицу успели изменить, SQLite готовит запрос заново именно на нём.
            let names = header ?? SQLRow.Header((0..<count).map { sqlite3_column_name(stmt, $0).map { String(cString: $0) } ?? "" })
            header = names
            var values: [SQLValue] = []
            values.reserveCapacity(Int(count))
            for i in 0..<count {
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: values.append(.int(sqlite3_column_int64(stmt, i)))
                case SQLITE_FLOAT: values.append(.double(sqlite3_column_double(stmt, i)))
                case SQLITE_TEXT: values.append(.text(sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""))
                case SQLITE_BLOB:
                    let n = Int(sqlite3_column_bytes(stmt, i))
                    if let p = sqlite3_column_blob(stmt, i), n > 0 { values.append(.blob(Data(bytes: p, count: n))) } else { values.append(.blob(Data())) }
                default: values.append(.null)
                }
            }
            row(SQLRow(header: names, values: values))
        }
    }

    func scalar(_ sql: String, _ args: [SQLConvertible] = []) throws -> SQLValue {
        try query(sql, args).first?.values.first ?? .null
    }

    /// Транзакция. Внутри уже идущей — вложенная (SAVEPOINT): пакетные операции разных хранилищ можно
    /// собрать в одну общую транзакцию, и сбой любой части откатывает всё.
    func transaction(_ body: () throws -> Void) throws {
        if let handle, sqlite3_get_autocommit(handle) == 0 {
            savepointCounter += 1
            let name = "kaban_sp_\(savepointCounter)"
            try execute("SAVEPOINT \(name)")
            do { try body(); try execute("RELEASE \(name)") } catch {
                try? execute("ROLLBACK TO \(name)"); try? execute("RELEASE \(name)"); throw error
            }
            return
        }
        try execute("BEGIN IMMEDIATE")
        do { try body(); try execute("COMMIT") } catch { try? execute("ROLLBACK"); throw error }
    }

    var userVersion: Int {
        get { Int((try? scalar("PRAGMA user_version").int) ?? 0) }
        set { try? execute("PRAGMA user_version=\(newValue)") }
    }

    private func prepare(_ sql: String, _ args: [SQLConvertible]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else { throw lastError(sql) }
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a.sqlValue {
            case .null: sqlite3_bind_null(stmt, idx)
            case .int(let v): sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): sqlite3_bind_double(stmt, idx, v)
            case .text(let v): sqlite3_bind_text(stmt, idx, v, -1, Self.transient)
            case .blob(let v):
                _ = v.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(v.count), Self.transient) }
            }
        }
        return stmt
    }

    private func reported(_ e: SQLError) -> SQLError {
        if e.isWriteFailure { onWriteFailure?(e) }
        return e
    }

    private func lastError(_ sql: String) -> SQLError {
        SQLError(message: String(cString: sqlite3_errmsg(handle)) + " — " + sql, code: sqlite3_errcode(handle) & 0xFF)
    }
}
