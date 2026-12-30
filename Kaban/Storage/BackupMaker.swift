// Снятие копии базы, папка для копий и копии по расписанию.
import Foundation

/// Откуда снимать копию базы.
enum BackupSource {
    /// Файл базы на диске: снимок снимает отдельное соединение не на главном потоке — окна не подвисают.
    case file(URL)
    /// Уже открытое соединение (база в памяти в тестах): снимок снимается на месте.
    case connection(SQLiteDatabase)
}

/// Готовая копия: байты файла и описание.
struct BackupProduct: Sendable {
    let data: Data
    let manifest: BackupFile.Manifest
    /// Записи Связки ключей, которые не прочитались и в копию не вошли (имена; в файл копии не пишутся).
    var unreadableKeys: [String] = []
    var encrypted: Bool { manifest.hasSecrets }
}

/// Делает копию всей базы: согласованный снимок средствами SQLite (`VACUUM INTO`, а не копирование открытого файла),
/// записи Связки ключей — только в копию с паролем.
///
/// Что входит: вся база (профили, прокси, группы, теги, шаблоны, записи «Паролей», закладки, история, окна и вкладки
/// прошлого сеанса, настройки). С паролем — ещё все записи Связки ключей программы: пароли сайтов и прокси, ключи кодов
/// входа, запасные коды. Что не входит никогда: куки и данные сайтов (они лежат в хранилищах WebKit, читать которые
/// можно только открыв каждое, а WebKit обслуживает не больше 150 хранилищ за запуск) — их переносит файл профиля.
/// Копия без пароля: записей Связки ключей нет, ссылки смены адреса прокси стёрты (в них ключ поставщика).
@MainActor
enum BackupMaker {
    /// Записи самой копии в Связке ключей (пароль копий по расписанию, одноразовый ключ замены): в копию не входят.
    nonisolated static let ownPrefix = "backup."
    /// Записи почты в Связке ключей: пароли ящиков (`mail.<номер>`) и ключ установки временной почты (`tempmail.…`).
    /// Почта в копию базы не входит (список ящиков и письма в ней не лежат), поэтому и эти записи в копию не идут,
    /// а при возврате из копии нынешние не затираются: ключ временной почты этого Mac остаётся своим.
    nonisolated static let mailPrefixes = ["mail.", "tempmail."]

    /// Переносится ли запись Связки ключей копией базы: и при сборе копии, и при возврате из неё (в том числе из копии,
    /// сделанной до этого правила).
    nonisolated static func isCarried(_ key: String) -> Bool {
        !key.hasPrefix(ownPrefix) && !mailPrefixes.contains(where: key.hasPrefix)
    }

    /// Сделать копию. `key` — ключ из пароля; nil — копия без пароля и без записей Связки ключей.
    /// База и Связка ключей читаются не в один миг. Если за это время пароли менялись, в копии мог бы оказаться вход
    /// с чужим или пропавшим паролем, — тогда копия снимается заново (до `attempts` раз). Пароли менялись и на
    /// последней попытке — ошибка: несогласованная копия за готовую не выдаётся.
    static func make(source: BackupSource, secrets: SecretStore, key: ProfileCipher.Key?, reason: BackupFile.Reason,
                     now: Date = Date()) async throws -> BackupProduct {
        var product: BackupProduct
        var tries = 0
        repeat {
            let before = secrets.revision
            product = try await makeOnce(source: source, secrets: secrets, key: key, reason: reason, now: now)
            tries += 1
            if key == nil || secrets.revision == before { return product }
        } while tries < attempts
        throw BackupError.keychainUnavailable
    }

    static let attempts = 3

    private static func makeOnce(source: BackupSource, secrets: SecretStore, key: ProfileCipher.Key?, reason: BackupFile.Reason,
                                 now: Date) async throws -> BackupProduct {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(workPrefix + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { throw BackupError.writeFailed }
        defer { try? FileManager.default.removeItem(at: work) }
        let first = work.appendingPathComponent("snapshot.sqlite")
        let clean = work.appendingPathComponent("clean.sqlite")
        let plain = key == nil

        // 1. Снимок базы. Файл — отдельным соединением в фоне; открытое соединение — на месте.
        switch source {
        case .file(let url):
            try await Task.detached(priority: .utility) { try snapshot(file: url, to: first) }.value
        case .connection(let db):
            do { try vacuum(db, into: first) } catch { throw BackupError.databaseUnavailable }
        }
        // 2. Чистовой файл: без ссылок смены адреса (копия без пароля), подсчёт, версия схемы.
        let shot = try await Task.detached(priority: .utility) { try finish(snapshot: first, clean: clean, withoutLinks: plain) }.value

        // 3. Записи Связки ключей — только в копию с паролем. Читаются на главном потоке порциями.
        var items: [String: String]?
        var unreadable = 0
        var unreadableKeys: [String] = []
        if !plain {
            let read = try await gather(secrets)
            items = read.items
            unreadable = read.unreadable
            unreadableKeys = read.names
        }

        // 4. Коробка и шифр — в фоне.
        var manifest = BackupFile.Manifest(createdAt: now.timeIntervalSince1970, appVersion: appVersion, build: appBuild,
                                           schema: shot.schema, reason: reason, hasSecrets: !plain)
        manifest.unreadableSecrets = unreadable
        manifest.counts = shot.counts
        let draft = manifest
        let secretItems = items
        var product = try await Task.detached(priority: .utility) {
            let box = try BackupFile.pack(manifest: draft, database: shot.data, secrets: secretItems)
            let done = try BackupFile.unpack(box).manifest   // описание с проставленными размерами; заодно проверка сборки
            guard let key else { return BackupProduct(data: box, manifest: done) }
            guard let sealed = try? ProfileCipher.seal(box, with: key) else { throw BackupError.databaseUnavailable }
            guard sealed.count <= BackupFile.maxFileSize else { throw BackupError.tooLarge }
            return BackupProduct(data: sealed, manifest: done)
        }.value
        product.unreadableKeys = unreadableKeys
        return product
    }

    /// Рабочая папка одной копии во временной папке программы: в ней снимок базы (без паролей, но с именами и логинами).
    nonisolated static let workPrefix = "kaban-backup-"

    /// Рабочие папки, оставшиеся после падения программы посреди копии: при обычном конце их убирает сама копия,
    /// после падения — некому. Зовётся при запуске, когда ни одна копия ещё не идёт. Возвращает, сколько убрано.
    @discardableResult
    nonisolated static func sweepWorkFolders(in dir: URL = FileManager.default.temporaryDirectory) -> Int {
        let fm = FileManager.default
        var removed = 0
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix(workPrefix) {
            if (try? fm.removeItem(at: dir.appendingPathComponent(name))) != nil { removed += 1 }
        }
        return removed
    }

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    static var appBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    // MARK: Снимок базы

    struct Shot: Sendable {
        var data: Data
        var counts: BackupFile.Counts
        var schema: Int
    }

    nonisolated static func vacuum(_ db: SQLiteDatabase, into url: URL) throws {
        try db.execute("VACUUM INTO '\(url.path.replacingOccurrences(of: "'", with: "''"))'")
    }

    /// Снимок файла базы отдельным соединением: читает только зафиксированное, пишущему соединению программы не мешает.
    nonisolated static func snapshot(file url: URL, to target: URL) throws {
        // Нет файла — нечего копировать (а открытие создало бы пустую базу на его месте).
        guard FileManager.default.fileExists(atPath: url.path) else { throw BackupError.databaseUnavailable }
        do {
            let db = try SQLiteDatabase(path: url.path, busyTimeout: 10_000)
            try vacuum(db, into: target)
        } catch { throw BackupError.databaseUnavailable }
    }

    /// Из снимка — чистовой файл. Ссылки смены адреса стираются в снимке, а чистовой файл собирается заново:
    /// в нём нет ни стёртого значения, ни свободных страниц с его следами.
    nonisolated static func finish(snapshot: URL, clean: URL, withoutLinks: Bool) throws -> Shot {
        var counts = BackupFile.Counts()
        var schema = 0
        do {
            let db = try SQLiteDatabase(path: snapshot.path)
            if withoutLinks { try db.run("UPDATE proxies SET change_ip_url='' WHERE change_ip_url<>''") }
            counts = BackupMaker.counts(db)
            schema = db.userVersion
            try vacuum(db, into: clean)
        } catch { throw BackupError.databaseUnavailable }
        guard let data = try? Data(contentsOf: clean), !data.isEmpty else { throw BackupError.databaseUnavailable }
        return Shot(data: data, counts: counts, schema: schema)
    }

    /// Сколько чего в базе. Таблицы, которой в старой базе ещё нет, — ноль.
    nonisolated static func counts(_ db: SQLiteDatabase) -> BackupFile.Counts {
        func n(_ sql: String) -> Int { Int((try? db.scalar(sql).int) ?? 0) }
        return BackupFile.Counts(profiles: n("SELECT COUNT(*) FROM profiles WHERE state<>'pendingDeletion'"),
                                 proxies: n("SELECT COUNT(*) FROM proxies"),
                                 logins: n("SELECT COUNT(*) FROM logins"),
                                 groups: n("SELECT COUNT(*) FROM profile_groups"),
                                 tags: n("SELECT COUNT(*) FROM tags"),
                                 templates: n("SELECT COUNT(*) FROM profile_templates"))
    }

    // MARK: Связка ключей

    /// Все записи Связки ключей программы, кроме собственных записей копии и записей почты (`isCarried`). Список не прочитался — ошибка: копия
    /// «с паролями», в которой паролей молча нет, хуже отказа. Отдельная запись не прочиталась — считаем и идём дальше.
    static func gather(_ store: SecretStore) async throws -> (items: [String: String], unreadable: Int, names: [String]) {
        guard let keys = store.readableKeys(prefix: "") else { throw BackupError.keychainUnavailable }
        var items: [String: String] = [:]
        var names: [String] = []
        for (i, key) in keys.enumerated() where isCarried(key) {
            if let value = store.get(key) { items[key] = value } else { names.append(key) }
            // Тысячи записей читаются порциями: между ними главный поток обслуживает окна.
            if i % 100 == 99 { try? await Task.sleep(nanoseconds: 1_000_000) }
        }
        return (items, names.count, names)
    }
}

// MARK: - Папка копий

/// Папка копий внутри данных программы: копии по расписанию и копии «перед заменой». Новых прав песочницы не нужно.
enum BackupFolder {
    static var url: URL { AppPaths.support.appendingPathComponent("Backups", isDirectory: true) }

    enum Kind: String, Sendable {
        case schedule = "auto"
        case beforeRestore = "before-restore"
        /// Копия по расписанию, в которую вошли не все пароли (часть записей Связки ключей не прочиталась). Хранится
        /// одна и полные копии не вытесняет.
        case partial = "auto-partial"

        init(_ reason: BackupFile.Reason) { self = reason == .beforeRestore ? .beforeRestore : .schedule }
    }

    struct Entry: Equatable, Sendable {
        var url: URL
        var kind: Kind
        var size: Int
        var name: String { url.lastPathComponent }
    }

    /// Имя файла: время в начале, поэтому порядок по имени — порядок по времени.
    static func name(_ kind: Kind, at date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Kaban-\(f.string(from: date))-\(kind.rawValue).\(BackupFile.fileExtension)"
    }

    /// Имя для копии, которую человек сохраняет сам.
    static func manualName(at date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return "Kaban-\(f.string(from: date)).\(BackupFile.fileExtension)"
    }

    /// Записать копию в папку: сначала во временный файл (права только у владельца), потом переименование —
    /// недописанной копии с настоящим именем не бывает.
    static func write(_ data: Data, kind: Kind, at date: Date, in dir: URL, createDirectory: Bool = true) throws -> URL {
        let fm = FileManager.default
        do {
            if createDirectory {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            var target = dir.appendingPathComponent(name(kind, at: date))
            var n = 2
            while fm.fileExists(atPath: target.path) {
                let base = name(kind, at: date).dropLast(BackupFile.fileExtension.count + 1)
                target = dir.appendingPathComponent("\(base)-\(n).\(BackupFile.fileExtension)")
                n += 1
            }
            let temp = dir.appendingPathComponent(".writing-\(UUID().uuidString)")
            do {
                try SecureFile.write(data, to: temp)
                let handle = try FileHandle(forWritingTo: temp)
                do { try handle.synchronize() } catch { try? handle.close(); throw error }
                try handle.close()
                try fm.moveItem(at: temp, to: target)
            } catch {
                try? fm.removeItem(at: temp)
                throw error
            }
            return target
        } catch { throw BackupError.writeFailed }
    }

    /// Вид копии по имени файла — только по точному образцу, который пишет сама программа:
    /// `Kaban-ГГГГ-ММ-ДД-ЧЧММСС-auto.kabanbackup`, `…-auto-partial.kabanbackup` или `…-before-restore.kabanbackup`, с необязательным `-N` перед
    /// расширением. Дубль из Finder («…-auto copy.kabanbackup») и любой другой файл человека копией программы
    /// не считается — и при чистке не удаляется.
    static func kind(ofName name: String) -> Kind? {
        let suffix = "." + BackupFile.fileExtension
        guard name.hasPrefix("Kaban-"), name.hasSuffix(suffix) else { return nil }
        var stem = Substring(name.dropFirst("Kaban-".count).dropLast(suffix.count))
        // Время: ГГГГ-ММ-ДД-ЧЧММСС — 17 знаков, цифры и дефисы на своих местах.
        let stamp = Array(stem.prefix(17))
        guard stamp.count == 17 else { return nil }
        for (i, ch) in stamp.enumerated() {
            if [4, 7, 10].contains(i) { guard ch == "-" else { return nil } } else { guard ch.isASCII, ch.isNumber else { return nil } }
        }
        stem = stem.dropFirst(17)
        for kind in [Kind.beforeRestore, .partial, .schedule] where stem.hasPrefix("-" + kind.rawValue) {
            let tail = stem.dropFirst(kind.rawValue.count + 1)
            if tail.isEmpty { return kind }
            // Вторая копия в ту же секунду: «-2», «-3»…
            if tail.first == "-", tail.count > 1, tail.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) { return kind }
        }
        return nil
    }

    /// Копии в папке, новые первыми. Недописанные временные файлы и посторонние файлы не считаются.
    static func list(in dir: URL) -> [Entry] {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.sorted(by: >).compactMap { name in
            guard let kind = kind(ofName: name) else { return nil }
            let url = dir.appendingPathComponent(name)
            let size = ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
            return Entry(url: url, kind: kind, size: size)
        }
    }

    /// Оставить последние `keep` копий этого вида, остальные удалить. Возвращает удалённые.
    /// `protecting` — только что записанная копия: её чистка не удаляет никогда. Порядок «новые первыми» идёт по имени,
    /// то есть по часам Mac; если часы были переведены вперёд, а потом исправлены, свежая копия оказалась бы «самой
    /// старой» и ушла бы сразу после записи.
    @discardableResult
    static func prune(_ kind: Kind, keep: Int, in dir: URL, protecting: URL? = nil) -> [URL] {
        let all = list(in: dir).filter { $0.kind == kind }
        let fresh = protecting?.lastPathComponent
        let hasFresh = all.contains { $0.name == fresh }
        // Свежая копия входит в счёт «хранить столько-то», но в очередь на удаление не встаёт.
        let old = all.filter { $0.name != fresh }.dropFirst(max(hasFresh ? 0 : 1, keep - (hasFresh ? 1 : 0)))
        var removed: [URL] = []
        for e in old where (try? FileManager.default.removeItem(at: e.url)) != nil { removed.append(e.url) }
        // Недописанные файлы прошлых запусков (программу закрыли посреди записи).
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasPrefix(".writing-") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
        return removed
    }
}

// MARK: - Расписание

/// Копия сама по расписанию.
enum BackupSchedule: String, CaseIterable, Sendable {
    case off, daily, weekly

    var interval: TimeInterval? {
        switch self {
        case .off: nil
        case .daily: 86400
        case .weekly: 7 * 86400
        }
    }

    var title: String {
        switch self {
        case .off: String(localized: "Выключена")
        case .daily: String(localized: "Раз в день")
        case .weekly: String(localized: "Раз в неделю")
        }
    }

    /// Пора ли делать копию. Копии ещё не было — пора. Часы перевели назад (прошлая копия «из будущего») — тоже пора:
    /// лишняя копия безвредна, а ждать неделю по сбитым часам нельзя.
    func isDue(last: Date?, now: Date) -> Bool {
        guard let interval else { return false }
        guard let last else { return true }
        let passed = now.timeIntervalSince(last)
        return passed >= interval || passed < -60
    }
}
