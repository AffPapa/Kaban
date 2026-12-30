import Foundation

// Хранение автоматов: ключи общих настроек, очередь прогрева и журнал «сделано само».
// Здесь только данные: вставить, прочитать, отметить, обрезать. Поведение — у автоматов.

/// Ключи таблицы `settings`. Читаются и пишутся через `AppDatabase.setting` / `setSetting`.
enum AutomationSettingKey {
    /// «Прогревать новые профили»: "1" (по умолчанию, когда ключа нет) или "0".
    static let autoWarm = "autoWarm"
    /// Очередь прогрева приостановлена: "1" или "0" (по умолчанию).
    static let autoWarmPaused = "autoWarmPaused"
    /// id профиля «Личный» (строка UUID).
    static let personalProfile = "personalProfile"
    /// Кандидаты чистки: JSON «идентификатор → секунды первого наблюдения».
    static let cleanupCandidates = "cleanupCandidates"
    /// Когда чистка шла в последний раз (секунды с 1970 строкой).
    static let cleanupAt = "cleanupAt"
    /// Итог последней чистки с удалениями: JSON с числами для строки в настройках.
    static let cleanupLast = "cleanupLast"
    /// "1" — база пересоздана после повреждения: обслуживание не замечает и не предлагает удалить данные «без владельца»
    /// (их владельцы — профили отодвинутой копии базы). Сам автомат отметку не снимает.
    static let cleanupHold = "cleanupHold"
}

extension AppDatabase {
    /// Профиль «Личный»: записывается при создании первого профиля и миграцией схемы 4 для старых баз.
    var personalProfileID: UUID? {
        get { setting(AutomationSettingKey.personalProfile).flatMap(UUID.init(uuidString:)) }
        set { setSetting(AutomationSettingKey.personalProfile, newValue?.uuidString) }
    }
}

// MARK: - Очередь прогрева

/// Состояние самостоятельного прогрева профиля. Строки в очереди нет — автомат профиль не трогает.
enum WarmState: String, CaseIterable, Sendable {
    /// Ждёт очереди (или прокси, или времени следующей попытки).
    case wait
    /// Идёт прямо сейчас.
    case run
    /// Прогрет сам.
    case done
    /// Не удалось (попытки кончились).
    case fail
    /// Владелец отменил для этого профиля.
    case off
}

struct WarmEntry: Equatable, Sendable {
    var profileID: UUID
    var state: WarmState
    /// Когда поставлен в очередь.
    var queuedAt: Date
    /// Сколько попыток уже не удалось.
    var attempts: Int
    /// Раньше этого времени не запускать; nil — можно сразу.
    var nextAttemptAt: Date?
    /// Последняя ошибка коротко (не длиннее `WarmQueue.errorLimit` знаков). Паролей и строк прокси сюда не писать.
    var lastError: String
    /// Когда состояние менялось в последний раз.
    var updatedAt: Date
}

/// Таблица `warm_queue`: одна строка на профиль. Удалили профиль — строка уходит с ним (триггер в базе).
@MainActor
final class WarmQueue {
    private let db: SQLiteDatabase
    static let errorLimit = 200

    init(db: SQLiteDatabase) { self.db = db }

    /// Поставить в очередь (или вернуть в неё): состояние `wait`, попытки и ошибка сброшены, время постановки — `date`.
    @discardableResult
    func enqueue(_ ids: [UUID], at date: Date = Date()) -> Bool {
        guard !ids.isEmpty else { return true }
        return (try? db.transaction {
            for id in ids {
                try db.run("""
                    INSERT INTO warm_queue(profile_id,state,queued_at,attempts,next_attempt_at,last_error,updated_at) VALUES(?,?,?,0,NULL,'',?)
                    ON CONFLICT(profile_id) DO UPDATE SET state=excluded.state,queued_at=excluded.queued_at,attempts=0,
                      next_attempt_at=NULL,last_error='',updated_at=excluded.updated_at
                    """, [id, WarmState.wait.rawValue, date, date])
            }
        }) != nil
    }

    @discardableResult
    func enqueue(_ id: UUID, at date: Date = Date()) -> Bool { enqueue([id], at: date) }

    func entry(_ id: UUID) -> WarmEntry? {
        ((try? db.query("SELECT * FROM warm_queue WHERE profile_id=?", [id])) ?? []).first.flatMap(Self.decode)
    }

    /// nil — профиля в очереди нет (автомат его не трогает).
    func state(_ id: UUID) -> WarmState? { entry(id)?.state }

    /// Строки в данном состоянии (nil — все), по порядку постановки.
    func entries(_ state: WarmState? = nil) -> [WarmEntry] {
        let rows = state.map { try? db.query("SELECT * FROM warm_queue WHERE state=? ORDER BY queued_at, profile_id", [$0.rawValue]) }
            ?? (try? db.query("SELECT * FROM warm_queue ORDER BY queued_at, profile_id"))
        return (rows ?? []).compactMap(Self.decode)
    }

    /// Кого можно запускать сейчас: `wait`, время следующей попытки не задано или уже наступило; по порядку постановки.
    func due(at date: Date = Date(), limit: Int = 100) -> [WarmEntry] {
        ((try? db.query("""
            SELECT * FROM warm_queue WHERE state='wait' AND (next_attempt_at IS NULL OR next_attempt_at<=?)
            ORDER BY queued_at, profile_id LIMIT ?
            """, [date, max(0, limit)])) ?? []).compactMap(Self.decode)
    }

    /// Сколько профилей в каждом состоянии (для строки «Прогрев: 12 из 100»).
    func counts() -> [WarmState: Int] {
        var out: [WarmState: Int] = [:]
        for r in (try? db.query("SELECT state, COUNT(*) AS n FROM warm_queue GROUP BY state")) ?? [] {
            if let s = WarmState(rawValue: r.string("state")) { out[s] = r.int("n") }
        }
        return out
    }

    /// Сменить состояние профилей, уже стоящих в очереди (попытки, ошибка и время постановки не трогаются).
    /// Возвращает, сколько строк изменено.
    @discardableResult
    func setState(_ state: WarmState, ids: [UUID], at date: Date = Date()) -> Int {
        var changed = 0
        _ = try? db.transaction {
            for id in ids {
                try db.run("UPDATE warm_queue SET state=?, updated_at=? WHERE profile_id=?", [state.rawValue, date, id])
                changed += Int(try db.scalar("SELECT changes()").int ?? 0)
            }
        }
        return changed
    }

    @discardableResult
    func setState(_ state: WarmState, id: UUID, at date: Date = Date()) -> Bool { setState(state, ids: [id], at: date) == 1 }

    /// Перевести всех из одного состояния в другое (старт программы: `run` → `wait`; «Не прогревать остальные»:
    /// `wait` → `off`). Возвращает id затронутых профилей — их хватит для «Вернуть».
    @discardableResult
    func moveAll(from: WarmState, to: WarmState, at date: Date = Date()) -> [UUID] {
        var ids: [UUID] = []
        do {
            try db.transaction {
                ids = try db.query("SELECT profile_id FROM warm_queue WHERE state=? ORDER BY queued_at, profile_id", [from.rawValue]).compactMap { $0.uuid("profile_id") }
                try db.run("UPDATE warm_queue SET state=?, updated_at=? WHERE state=?", [to.rawValue, date, from.rawValue])
            }
        } catch { return [] }   // запись откатилась — никто никуда не переведён (01-Н44)
        return ids
    }

    /// Неудачная попытка: счётчик +1, ошибка коротко. `retryAt` задано — снова `wait` с этим временем; nil — `fail`.
    /// Возвращает новое число попыток (nil — профиля в очереди нет или запись не удалась).
    @discardableResult
    func recordFailure(_ id: UUID, error: String, retryAt: Date?, at date: Date = Date()) -> Int? {
        let short = String(error.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.errorLimit))
        let state: WarmState = retryAt == nil ? .fail : .wait
        guard (try? db.run("UPDATE warm_queue SET state=?, attempts=attempts+1, next_attempt_at=?, last_error=?, updated_at=? WHERE profile_id=?",
                           [state.rawValue, retryAt, short, date, id])) != nil else { return nil }
        return entry(id)?.attempts
    }

    /// Убрать из очереди совсем (автомат профиль больше не трогает и строки прогрева у него нет).
    func remove(_ ids: [UUID]) {
        _ = try? db.transaction { for id in ids { try db.run("DELETE FROM warm_queue WHERE profile_id=?", [id]) } }
    }

    private static func decode(_ r: SQLRow) -> WarmEntry? {
        guard let id = r.uuid("profile_id"), let state = WarmState(rawValue: r.string("state")) else { return nil }
        return WarmEntry(profileID: id, state: state, queuedAt: r.date("queued_at") ?? Date(timeIntervalSince1970: 0), attempts: r.int("attempts"),
                         nextAttemptAt: r.date("next_attempt_at"), lastError: r.string("last_error"),
                         updatedAt: r.date("updated_at") ?? Date(timeIntervalSince1970: 0))
    }
}

// MARK: - Журнал «сделано само»

/// Виды записей журнала. Вид — свободная строка: автомат может завести свой.
enum AutoActionKind {
    static let deviceFit = "device.fit"
    static let proxyReplace = "proxy.replace"
    static let warmAuto = "warm.auto"
    /// Прогрев оборван или не удался, но часть сайтов пройдена (их куки остались в профиле).
    static let warmBroken = "warm.broken"
    /// «Стереть прогрев»: сколько куки убрано и сколько осталось.
    static let warmErased = "warm.erased"
    /// Обслуживание само убрало старые журналы (общая запись). «Вернуть» у неё нет.
    static let upkeepCleanup = "upkeep.cleanup"
    /// Человек кнопкой удалил данные без владельца (общая запись). «Вернуть» нет.
    static let upkeepRemoved = "upkeep.removed"
    /// Сон вкладок по нехватке памяти (общая запись). «Вернуть» нет — вкладка просыпается по щелчку.
    static let upkeepSleep = "upkeep.sleep"
}

/// Одна строка «сделано само» = одна кнопка отмены.
struct AutoAction: Equatable, Sendable {
    var id: Int64
    /// nil — общая запись (не про один профиль).
    var profileID: UUID?
    var kind: String
    /// Что показать (страна, имена прокси, числа). Готовый текст не хранится — язык интерфейса могут сменить.
    var paramsJSON: String
    /// Что вернуть при отмене (прежние значения).
    var undoJSON: String
    var createdAt: Date
    /// Когда отменено; nil — не отменено.
    var undoneAt: Date?


    func params<T: Decodable>(_ type: T.Type = T.self) -> T? { try? JSONDecoder().decode(type, from: Data(paramsJSON.utf8)) }
    func undo<T: Decodable>(_ type: T.Type = T.self) -> T? { try? JSONDecoder().decode(type, from: Data(undoJSON.utf8)) }
}

/// Таблица `auto_actions`. Размер ограничен: на профиль хранится не больше `keepPerProfile` последних записей,
/// общих — не больше `keepShared`. Удалили профиль — его записи уходят с ним (триггер в базе).
@MainActor
final class AutoActionLog {
    private let db: SQLiteDatabase
    let keepPerProfile: Int
    let keepShared: Int

    init(db: SQLiteDatabase, keepPerProfile: Int = 20, keepShared: Int = 100) {
        self.db = db
        self.keepPerProfile = max(1, keepPerProfile)
        self.keepShared = max(1, keepShared)
    }

    private static func key(_ profileID: UUID?) -> String { profileID?.uuidString ?? "" }

    static func json<T: Encodable>(_ value: T) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Записать действие. `replacing` (по умолчанию да: «одна запись на профиль и вид») — прежние записи
    /// этого вида у этого профиля убираются. Лишние старые записи обрезаются тут же. nil — запись не удалась
    /// (тогда и строку «сделано» показывать нельзя).
    @discardableResult
    func add(profileID: UUID?, kind: String, paramsJSON: String = "{}", undoJSON: String = "{}", at date: Date = Date(), replacing: Bool = true) -> Int64? {
        let pid = Self.key(profileID)
        var id: Int64?
        _ = try? db.transaction {
            if replacing { try db.run("DELETE FROM auto_actions WHERE profile_id=? AND kind=?", [pid, kind]) }
            id = try db.run("INSERT INTO auto_actions(profile_id,kind,params_json,undo_json,created_at) VALUES(?,?,?,?,?)", [pid, kind, paramsJSON, undoJSON, date])
            try db.run("""
                DELETE FROM auto_actions WHERE profile_id=? AND id NOT IN
                  (SELECT id FROM auto_actions WHERE profile_id=? ORDER BY id DESC LIMIT ?)
                """, [pid, pid, profileID == nil ? keepShared : keepPerProfile])
        }
        return id
    }

    /// То же, с данными в виде своих типов (кодируются в JSON).
    @discardableResult
    func add<P: Encodable, U: Encodable>(profileID: UUID?, kind: String, params: P, undo: U, at date: Date = Date(), replacing: Bool = true) -> Int64? {
        add(profileID: profileID, kind: kind, paramsJSON: Self.json(params), undoJSON: Self.json(undo), at: date, replacing: replacing)
    }

    func action(_ id: Int64) -> AutoAction? {
        ((try? db.query("SELECT * FROM auto_actions WHERE id=?", [id])) ?? []).first.flatMap(Self.decode)
    }

    /// Последняя неотменённая запись этого вида у профиля (nil в `profileID` — среди общих).
    func latest(profileID: UUID?, kind: String) -> AutoAction? {
        ((try? db.query("SELECT * FROM auto_actions WHERE profile_id=? AND kind=? AND undone_at IS NULL ORDER BY id DESC LIMIT 1",
                        [Self.key(profileID), kind])) ?? []).first.flatMap(Self.decode)
    }

    /// Записи профиля (nil — общие), новые первыми.
    func list(profileID: UUID?, includeUndone: Bool = false) -> [AutoAction] {
        let filter = includeUndone ? "" : " AND undone_at IS NULL"
        return ((try? db.query("SELECT * FROM auto_actions WHERE profile_id=?\(filter) ORDER BY id DESC", [Self.key(profileID)])) ?? []).compactMap(Self.decode)
    }

    /// Отметить «отменено». false — записи нет или она уже отменена (второй раз отменять нельзя).
    @discardableResult
    func markUndone(_ id: Int64, at date: Date = Date()) -> Bool {
        var ok = false
        _ = try? db.transaction {
            try db.run("UPDATE auto_actions SET undone_at=? WHERE id=? AND undone_at IS NULL", [date, id])
            ok = (try db.scalar("SELECT changes()").int ?? 0) == 1
        }
        return ok
    }

    func remove(_ id: Int64) { _ = try? db.run("DELETE FROM auto_actions WHERE id=?", [id]) }

    /// Убрать все записи вида у профиля (владелец сам поправил поле — строка «Вернуть» больше не нужна).
    func remove(profileID: UUID?, kind: String) {
        _ = try? db.run("DELETE FROM auto_actions WHERE profile_id=? AND kind=?", [Self.key(profileID), kind])
    }

    /// Удалить записи старше даты (чистка раз в сутки: старше 30 дней). Возвращает число удалённых.
    @discardableResult
    func purge(olderThan date: Date) -> Int {
        var n = 0
        _ = try? db.transaction {
            try db.run("DELETE FROM auto_actions WHERE created_at<?", [date])
            n = Int(try db.scalar("SELECT changes()").int ?? 0)
        }
        return n
    }

    private static func decode(_ r: SQLRow) -> AutoAction? {
        guard let id = r["id"].int else { return nil }
        return AutoAction(id: id, profileID: r.uuid("profile_id"), kind: r.string("kind"), paramsJSON: r.string("params_json"),
                          undoJSON: r.string("undo_json"), createdAt: r.date("created_at") ?? Date(timeIntervalSince1970: 0),
                          undoneAt: r.date("undone_at"))
    }
}
