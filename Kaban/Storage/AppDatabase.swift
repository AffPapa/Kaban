import AppKit

/// Единственная база приложения. В тестах создаётся в памяти.
@MainActor
final class AppDatabase {
    let db: SQLiteDatabase
    /// Таблица `settings` в памяти: читается один раз, запись идёт «сквозь» неё в базу.
    private var settingsCache: [String: String]?

    init(db: SQLiteDatabase) throws {
        self.db = db
        try Schema.migrate(db)
    }

    // MARK: - Открытие файла базы

    enum OpenResult {
        /// База открыта. `backup` — куда отодвинута испорченная база (nil — ничего не отодвигали).
        case opened(AppDatabase, backup: URL?)
        /// Открыть не удалось (занята, нет места, нет прав, ошибка диска). Файлы не тронуты.
        case failed(SQLError)
    }

    /// Открыть базу по пути.
    /// - Занята — ждём (`busyTimeout`) и повторяем `attempts` раз.
    /// - Испорчена (`SQLITE_CORRUPT`/`SQLITE_NOTADB`) — отодвигаем вместе с `-wal` и `-shm` и создаём новую.
    /// - Любая другая ошибка — ничего не трогаем и возвращаем её.
    static func open(at url: URL, attempts: Int = 3, busyTimeout: Int32 = 3000, retryDelay: TimeInterval = 0.5) -> OpenResult {
        // Прошлый запуск оборвали посреди спасения повреждённой базы. Базы на месте нет — перенос повторяется с той же
        // отодвинутой копии (иначе открылась бы пустая база); база уже встала на место — остаётся сказать об этом.
        var resumed: URL?
        if let pending = pendingRescue(of: url) {
            guard FileManager.default.fileExists(atPath: url.path) else { return rescue(from: pending, to: url, busyTimeout: busyTimeout) }
            resumed = pending
        }
        var lastError = SQLError(message: "open failed")
        for attempt in 0..<max(1, attempts) {
            do {
                let database = try openFile(url, busyTimeout: busyTimeout)
                if resumed != nil {
                    database.setSetting(AutomationSettingKey.cleanupHold, "1")
                    try? FileManager.default.removeItem(at: rescueMark(for: url))
                }
                return .opened(database, backup: resumed)
            } catch {
                lastError = asSQLError(error)
                if lastError.isCorruption { break }
                guard lastError.isBusy else { return .failed(lastError) }
                if attempt + 1 < attempts { Thread.sleep(forTimeInterval: retryDelay) }
            }
        }
        guard lastError.isCorruption else { return .failed(lastError) }
        // Запись о начатом спасении — до того, как файлы тронуты: после обрыва её найдёт следующий запуск.
        let target = asideTarget(for: url)
        try? SecureFile.write(Data(target.lastPathComponent.utf8), to: rescueMark(for: url))
        guard let backup = moveAside(url, to: target) else {
            try? FileManager.default.removeItem(at: rescueMark(for: url))
            return .failed(lastError)
        }
        return rescue(from: backup, to: url, busyTimeout: busyTimeout)
    }

    /// Запись «идёт спасение»: имя отодвинутой повреждённой копии. Лежит рядом с базой, пока новая база не открыта.
    static func rescueMark(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-rescue.mark")
    }

    /// Новая база собирается здесь и встаёт под рабочим именем только целиком.
    static func rescueFile(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-rescue.sqlite")
    }

    /// Отодвинутая копия, спасение из которой не довели до конца. nil — спасение не шло или его копии рядом нет.
    static func pendingRescue(of url: URL) -> URL? {
        let mark = rescueMark(for: url)
        guard let name = try? String(contentsOf: mark, encoding: .utf8) else { return nil }
        let copy = url.deletingLastPathComponent().appendingPathComponent(name)
        let prefix = url.deletingPathExtension().lastPathComponent + "-broken-"
        // Имя — только нашего вида и без пути: по чужой записи посторонний файл базой не становится.
        guard name.hasPrefix(prefix), !name.contains("/"), FileManager.default.fileExists(atPath: copy.path) else {
            try? FileManager.default.removeItem(at: mark)
            return nil
        }
        return copy
    }

    /// Всё, что читается в отодвинутой повреждённой базе, — в новую. Новая собирается в стороне (`rescueFile`) и
    /// встаёт на место одним переименованием: оборванное спасение не оставляет под рабочим именем полупустую базу.
    static func rescue(from backup: URL, to url: URL, busyTimeout: Int32 = 3000) -> OpenResult {
        let fm = FileManager.default
        let temp = rescueFile(for: url)
        companionFiles(temp).forEach { try? fm.removeItem(at: $0) }
        do {
            do { try DatabaseRescue.copy(from: backup, to: temp, busyTimeout: busyTimeout) } catch {
                NSLog("Kaban: данные повреждённой базы не прочитались: %@", String(describing: error))
                companionFiles(temp).forEach { try? fm.removeItem(at: $0) }
                // Нет места, копия занята или закрыта правами — это не порча: прежний файл — обратно, перенос повторится
                // при следующей попытке. Пустой список профилей хуже.
                if let e = error as? SQLError, e.isWriteFailure || DatabaseRescue.isPassing(e), !e.isCorruption {
                    for (from, to) in zip(companionFiles(backup), companionFiles(url)) { try? fm.moveItem(at: from, to: to) }
                    try? fm.removeItem(at: rescueMark(for: url))
                    return .failed(e)
                }
            }
            // Не прочиталось ничего — просто новая база, копия всё равно цела.
            if fm.fileExists(atPath: temp.path) { try fm.moveItem(at: temp, to: url) }
            companionFiles(temp).forEach { try? fm.removeItem(at: $0) }
            let fresh = try openFile(url, busyTimeout: busyTimeout)
            // Профилей прежней базы в новой нет — обслуживание не должно счесть их данные сайтов и пароли «без владельца».
            fresh.setSetting(AutomationSettingKey.cleanupHold, "1")
            try? fm.removeItem(at: rescueMark(for: url))
            return .opened(fresh, backup: backup)
        } catch {
            return .failed(asSQLError(error))
        }
    }

    private static func openFile(_ url: URL, busyTimeout: Int32) throws -> AppDatabase {
        // База только для чтения: Kaban работал бы как обычно, а всё сделанное молча не записывалось бы. Проверка — до открытия:
        // SQLite положил бы рядом журнал с теми же правами, и база не открылась бы и после возврата прав.
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path), !fm.isWritableFile(atPath: url.path) { throw SQLiteDatabase.readOnlyError }
        let db = try SQLiteDatabase(path: url.path, busyTimeout: busyTimeout)
        try db.requireWritable()
        let database = try AppDatabase(db: db)
        try DatabaseRescue.requireReadable(db)
        try database.loadSettings()
        return database
    }

    private static func asSQLError(_ error: Error) -> SQLError {
        (error as? SQLError) ?? SQLError(message: String(describing: error))
    }

    /// Файлы, из которых состоит база в режиме WAL: сама база, журнал и общая память.
    nonisolated static func companionFiles(_ url: URL) -> [URL] {
        ["", "-wal", "-shm"].map { URL(fileURLWithPath: url.path + $0) }
    }

    /// Отодвинуть испорченную базу вместе с `-wal` и `-shm` (имена копии сохраняют пару «база + журнал»).
    /// nil — отодвинуть не вышло; тогда новую базу не создаём, чтобы не смешать её со старым журналом.
    static func moveAside(_ url: URL, now: Date = Date()) -> URL? { moveAside(url, to: asideTarget(for: url, now: now)) }

    /// Свободное имя для отодвинутой повреждённой базы: `имя-broken-<время>.sqlite`.
    static func asideTarget(for url: URL, now: Date = Date()) -> URL {
        let fm = FileManager.default
        let stamp = Int(now.timeIntervalSince1970)
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "sqlite" : url.pathExtension
        var backup = url.deletingLastPathComponent().appendingPathComponent("\(name)-broken-\(stamp).\(ext)")
        var n = 1
        while fm.fileExists(atPath: backup.path) {
            backup = url.deletingLastPathComponent().appendingPathComponent("\(name)-broken-\(stamp)-\(n).\(ext)")
            n += 1
        }
        return backup
    }

    static func moveAside(_ url: URL, to backup: URL) -> URL? {
        let fm = FileManager.default
        var moved: [(from: URL, to: URL)] = []
        for (from, to) in zip(companionFiles(url), companionFiles(backup)) where fm.fileExists(atPath: from.path) {
            do {
                try fm.moveItem(at: from, to: to)
                moved.append((from, to))
            } catch {
                // Вернуть уже отодвинутое: лучше «не открылась», чем новая база со старым журналом.
                for m in moved.reversed() { try? fm.moveItem(at: m.to, to: m.from) }
                NSLog("Kaban: не удалось отодвинуть %@: %@", from.lastPathComponent, String(describing: error))
                return nil
            }
        }
        return moved.isEmpty ? nil : backup
    }

    /// Рядом с базой лежит её отодвинутая повреждённая копия (`имя-broken-…`).
    static func hasBrokenCopy(of url: URL) -> Bool {
        let prefix = url.deletingPathExtension().lastPathComponent + "-broken-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)) ?? []
        return names.contains { $0.hasPrefix(prefix) }
    }

    /// База приложения в контейнере. Занята или недоступна — окно «Повторить / Выйти», без сброса данных.
    /// Испорчена — новая база и окно с путём к сохранённой копии.
    static func openDefault() -> AppDatabase {
        PendingRestore.applyAtLaunch()   // подготовленная замена данных из копии — до открытия базы
        let url = AppPaths.database
        while true {
            switch open(at: url) {
            case .opened(let database, let backup):
                // Базу пересоздавала прежняя версия (отметки тогда не было), а отодвинутая копия лежит рядом — та же осторожность.
                if backup == nil, hasBrokenCopy(of: url) { database.setSetting(AutomationSettingKey.cleanupHold, "1") }
                if let backup { showRecovered(backup, profiles: (try? database.db.scalar("SELECT COUNT(*) FROM profiles").int).flatMap(Int.init) ?? 0) }
                database.db.onWriteFailure = { WriteFailureNotice.shared.show($0) }
                return database
            case .failed(let error):
                NSLog("Kaban: база не открылась: %@", error.message)
                if !askRetry(error, url: url) { exit(1) }
            }
        }
    }

    /// Что сказать о повреждённой базе: сколько профилей удалось перенести в новую.
    static func recoveredText(_ backup: URL, profiles: Int) -> String {
        profiles > 0
            ? String(localized: "Всё, что удалось прочитать, перенесено в новую базу: профилей — \(profiles). Часть данных могла пропасть — проверьте список профилей и прокси.\n\nПовреждённая копия сохранена здесь:\n\(backup.path)")
            : String(localized: "Создана новая пустая база. Повреждённая копия сохранена здесь:\n\(backup.path)\n\nДанные сайтов профилей остались на диске.")
    }

    private static func showRecovered(_ backup: URL, profiles: Int) {
        NSLog("Kaban: база была повреждена, копия: %@", backup.path)
        let go = NSAlert.ask(String(localized: "База Kaban была повреждена"), recoveredText(backup, profiles: profiles),
                             yes: String(localized: "Продолжить"), no: String(localized: "Показать копию в Finder"))
        if !go { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
    }

    /// true — повторить, false — выйти.
    static func askRetry(_ error: SQLError, url: URL) -> Bool {
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = String(localized: "Не удалось открыть базу Kaban")
        if error.isBusy {
            a.informativeText = String(localized: "База занята другой программой — скорее всего, запущена вторая копия Kaban. Закройте её и нажмите «Повторить попытку».\n\nДанные не тронуты: \(url.path)")
        } else {
            a.informativeText = String(localized: "Причина: \(error.message)\n\nДанные не тронуты: \(url.path)\nПроверьте свободное место на диске и нажмите «Повторить попытку».")
        }
        a.addButton(withTitle: String(localized: "Повторить попытку"))
        a.addButton(withTitle: String(localized: "Выйти"))
        return a.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Общие настройки «ключ → значение»

    /// Таблица настроек не прочиталась (база занята или повреждена). Пустой ответ тогда — не «настройки нет»: замок
    /// Kaban считает себя включённым (`LockSettings.isEnabled`). Неудачное чтение не запоминается — следующее повторит.
    private(set) var settingsUnreadable = false

    /// Прочитать настройки сейчас. Ошибка чтения — ошибка, а не «настроек нет»: пустой набор значил бы и «замок выключен».
    /// Зовётся при открытии файла базы: не прочиталось — база не открыта (повтор), а не открыта без защиты.
    func loadSettings() throws {
        var all: [String: String] = [:]
        do { for r in try db.query("SELECT key,value FROM settings") { all[r.string("key")] = r.string("value") } }
        catch { settingsUnreadable = true; throw error }
        settingsUnreadable = false
        settingsCache = all
    }

    private func loadedSettings() -> [String: String] {
        if let settingsCache { return settingsCache }
        // Не прочиталось — пусто на этот раз и без запоминания: следующее обращение читает заново.
        try? loadSettings()
        return settingsCache ?? [:]
    }

    func setting(_ key: String) -> String? { loadedSettings()[key] }

    /// Ключи настроек с таким началом (уборка записей памяти вида, у которых не осталось раздела).
    func settingKeys(prefix: String) -> [String] { loadedSettings().keys.filter { $0.hasPrefix(prefix) } }

    func setSetting(_ key: String, _ value: String?) {
        // Словарь меняется на месте: копия всего словаря на каждую запись растёт вместе с числом профилей.
        if settingsCache == nil { _ = loadedSettings() }
        // Настройки так и не прочитались: что лежит в базе, неизвестно — пишем мимо памяти, без сверки с ней.
        guard settingsCache != nil else {
            if let value {
                _ = try? db.run("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [key, value])
            } else {
                _ = try? db.run("DELETE FROM settings WHERE key=?", [key])
            }
            return
        }
        if let value {
            guard settingsCache?[key] != value else { return }
            guard (try? db.run("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [key, value])) != nil else { return }
            settingsCache?[key] = value
        } else {
            guard settingsCache?[key] != nil else { return }
            guard (try? db.run("DELETE FROM settings WHERE key=?", [key])) != nil else { return }
            settingsCache?[key] = nil
        }
    }

    /// Настройка в виде JSON; повреждённая запись — как будто её нет.
    func json<T: Decodable>(_ key: String) -> T? { setting(key).flatMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) } }

    func setJSON<T: Encodable>(_ key: String, _ value: T?) {
        guard let value else { setSetting(key, nil); return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(value) { setSetting(key, String(decoding: data, as: UTF8.self)) }
    }
}
