// Возврат из копии: предпросмотр, замена базы при следующем запуске, какие настройки не берутся.
import AppKit
import CryptoKit
import Foundation

/// Что лежит в копии — показывается человеку до замены данных.
struct BackupPreview: Equatable, Sendable {
    var date: Date
    var appVersion: String
    var reason: BackupFile.Reason
    /// Посчитано по самой базе из копии, а не взято из описания на веру.
    var counts: BackupFile.Counts
    /// В копии есть пароли и ключи (копия была с паролем).
    var hasSecrets: Bool
    var secretCount: Int
    var unreadableSecrets: Int
    var schema: Int
    var profiles: [BackupProfile] = []
}

/// Возврат данных из копии. Порядок такой, чтобы человек ни в какой миг не остался без данных:
///
/// 1. `open` — файл читается с пределом размера, расшифровывается, разбирается; база из копии кладётся во временный
///    файл и проверяется (целая ли, не новее ли схема). До этого места в данных Kaban не меняется ничего.
/// 2. Перед заменой делается копия нынешнего состояния (`BackupCenter`).
/// 3. `stage` — проверенная база и записи Связки ключей кладутся в папку «к замене»; записи Связки ключей лежат там
///    зашифрованными одноразовым ключом, сам ключ — в Связке ключей. Открытым текстом пароли на диск не пишутся.
///    Пометка «к замене» подписана тем же ключом: подложенную пометку программа не выполняет.
/// 4. Kaban перезапускается, и `PendingRestore.apply` меняет базу до того, как программа её откроет: прежние файлы
///    базы отодвигаются (не удаляются), при любой ошибке — возвращаются на место вместе с прежними записями Связки.
///    Ход замены записывается в пометку: после обрыва (принудительное завершение, питание) следующий запуск
///    доводит замену до конца либо откатывает обе стороны — и говорит, что вышло на самом деле.
/// Настройки защиты этого Mac (`keptSettings`: замок, Touch ID паролей и подобные) из копии не берутся никогда.
enum BackupRestore {
    /// Открытая и проверенная копия. База лежит во временном файле `databaseFile`.
    struct Opened: Sendable {
        var preview: BackupPreview
        var databaseFile: URL
        var secrets: [String: String]?
        /// Ключ, которым файл открылся (nil — копия без пароля): им шифруется копия «перед заменой», если пароль
        /// копий по расписанию не задан.
        var key: ProfileCipher.Key?
        /// Контрольная сумма файла базы в миг проверки: перед заменой сверяется ещё дважды (когда файл кладут
        /// «к замене» и при запуске) — подменённую после проверки базу программа на место не поставит.
        var databaseSHA256 = ""

        func discard() { BackupRestore.removeDatabase(databaseFile) }
    }

    /// Папка «к замене» рядом с базой (тот же том: перенос файла — одно переименование).
    static var stageFolder: URL { AppPaths.support.appendingPathComponent("Restore", isDirectory: true) }

    /// Настройки защиты этого Mac. Из копии они не берутся: после замены остаются нынешние значения (нет ключа сейчас —
    /// не будет и после замены). Иначе возврат копии, сделанной до включения замка, выключал бы замок без подтверждения,
    /// а подготовленный файл — и Touch ID паролей.
    /// — замок Kaban и срок бездействия; Touch ID перед показом паролей; «Скрывать логины»;
    /// — что уведомления сайтов показывают на экране блокировки (текст сообщения, имя профиля);
    /// — режим отладки (открывает страницы профилей инспектору Safari);
    /// — расписание копий базы и его счёт, отметка последней неполной копии (сами копии и пароль расписания тоже
    ///   остаются на этом Mac).
    /// — рабочие чаты: их вход лежит в хранилищах этого Mac, а чужой путь в сеть показал бы не тот адрес.
    static let keptSettings = ["lock.enabled", "lock.idleMinutes", "passwordsTouchID", "hideLogins",
                               "siteNotificationText", "siteNotificationProfile", "developerMode",
                               "backup.schedule", "backup.keep", "backup.lastAt", "backup.lastFailed",
                               "backup.externalPartialAt", "workChats"]
    /// Производные сведения о куки профилей (`CookieStats.key`, `LoginTerms.key`): из копии не берутся — куки нынешние.
    static let derivedCookieKeys = ["cookies.stats", "login.terms"]
    /// То же для настроек с номером в ключе: «сайт мимо прокси» из копии показал бы сайту настоящий адрес без вопроса.
    static let keptPrefixes = ["directSites.", "workChat."]

    /// Что за файл выбрали, до всякого пароля: параметры ключа (нужен пароль) или nil (копия без пароля).
    /// Чужой файл, обрезанный заголовок, более новый шифр — ошибка сразу, пароль не спрашивается.
    static func passwordParams(of data: Data) throws -> ProfileCipher.Params? {
        if BackupFile.isBox(data) { return nil }
        guard ProfileCipher.isEncrypted(data) else { throw BackupError.notBackup }
        do { return try ProfileCipher.params(of: data) } catch { throw map(error) }
    }

    /// Ключ из пароля для этого файла (доли секунды — звать не с главного потока).
    static func key(password: String, for data: Data) throws -> ProfileCipher.Key {
        do { return try ProfileCipher.key(password: password, params: ProfileCipher.params(of: data)) } catch { throw map(error) }
    }

    /// Открыть и проверить копию. `key` — для файла с паролем. Базу кладёт в `workDir`.
    static func open(_ data: Data, key: ProfileCipher.Key?, workDir: URL = stageFolder, currentSchema: Int = Schema.migrations.count) throws -> Opened {
        var box = data
        if !BackupFile.isBox(data) {
            guard ProfileCipher.isEncrypted(data) else { throw BackupError.notBackup }
            guard let key else { throw BackupError.wrongPassword }
            do { box = try ProfileCipher.open(data, with: key) } catch { throw map(error) }
            // Пароль подошёл, но внутри не копия базы: скорее всего, это файл профиля.
            guard BackupFile.isBox(box) else { throw box.first == UInt8(ascii: "{") ? BackupError.profileFile : BackupError.notBackup }
        }
        let contents = try BackupFile.unpack(box)
        // Записи Связки ключей бывают только в зашифрованном файле. Незашифрованный файл с ними собран не программой:
        // его пароли легли бы в Связку ключей поверх нынешних, а копия «перед заменой» вышла бы без паролей.
        if BackupFile.isBox(data), contents.secrets != nil || contents.manifest.hasSecrets { throw BackupError.damaged }
        let fm = FileManager.default
        do { try fm.createDirectory(at: workDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch {
            throw BackupError.stageFailed
        }
        let file = workDir.appendingPathComponent("incoming-\(UUID().uuidString).sqlite")
        // Запись оборвалась — расшифрованный кусок базы на диске не остаётся (01-Н30).
        do { try SecureFile.write(contents.database, to: file) } catch { removeDatabase(file); throw BackupError.stageFailed }
        do {
            let checked = try validate(file, currentSchema: currentSchema)
            let m = contents.manifest
            let preview = BackupPreview(date: m.date, appVersion: m.appVersion, reason: m.reason, counts: checked.counts,
                                        hasSecrets: contents.secrets != nil, secretCount: contents.secrets?.count ?? 0,
                                        unreadableSecrets: m.unreadableSecrets, schema: checked.schema, profiles: checked.profiles)
            // Сумма — после проверки: проверка возвращает файл в режим одного файла и может поправить его заголовок.
            guard let sum = BackupFile.sha256(file: file) else { throw BackupError.stageFailed }
            return Opened(preview: preview, databaseFile: file, secrets: contents.secrets, key: BackupFile.isBox(data) ? nil : key,
                          databaseSHA256: sum)
        } catch {
            removeDatabase(file)
            throw error
        }
    }

    /// База из копии: открывается, проходит проверку целостности, схема не новее нашей; таблицы и столбцы — не меньше,
    /// чем у базы этой версии, а триггеров и представлений, которых программа не создаёт, в ней нет.
    static func validate(_ file: URL, currentSchema: Int) throws -> (counts: BackupFile.Counts, schema: Int, profiles: [BackupProfile]) {
        var schema = 0
        var counts = BackupFile.Counts()
        var profiles: [BackupProfile] = []
        do {
            let db = try SQLiteDatabase(path: file.path)
            // Чужой файл: функциям в его триггерах, представлениях и значениях по умолчанию не доверяем.
            try db.execute("PRAGMA trusted_schema=OFF")
            guard try db.scalar("PRAGMA integrity_check(1)").string == "ok" else { throw BackupError.damaged }
            let tables = Set(try db.query("SELECT name FROM sqlite_master WHERE type='table'").map { $0.string("name") })
            guard tables.isSuperset(of: ["profiles", "proxies", "settings"]) else { throw BackupError.damaged }
            schema = db.userVersion
            // Версию новее нашей сравнить не с чем — её ниже ждёт отказ «более новая версия».
            if schema >= 1, schema <= Schema.migrations.count {
                try checkShape(db, schema: schema)
                // Проверка индексов SQLite не обнаруживает ссылки на удалённые строки.
                guard try db.query("SELECT 1 FROM pragma_foreign_key_check LIMIT 1").isEmpty else {
                    throw BackupError.damaged
                }
            }
            counts = BackupMaker.counts(db)
            if schema >= 1, schema <= currentSchema { profiles = try BackupProfile.choices(db) }
            // Обратно в один файл: рядом не должно остаться журнала, который потом уехал бы отдельно от базы.
            try db.execute("PRAGMA journal_mode=DELETE")
        } catch let e as BackupError {
            throw e
        } catch {
            throw BackupError.damaged
        }
        guard schema >= 1 else { throw BackupError.damaged }
        guard schema <= currentSchema else { throw BackupError.newerVersion }
        return (counts, schema, profiles)
    }

    /// Сверка с эталоном — пустой базой в памяти, доведённой теми же шагами до той же версии схемы:
    /// — каждая таблица эталона есть в копии, и столбцов в ней не меньше (база «версии 5» без нужных столбцов
    ///   встала бы на место, и часть разделов Kaban перестала бы работать);
    /// — триггеров и представлений с именами, которых в эталоне нет, в копии быть не должно.
    /// Лишние таблицы и столбцы не мешают (их добавляют и сами разделы программы).
    static func checkShape(_ db: SQLiteDatabase, schema: Int) throws {
        let reference = try SQLiteDatabase.inMemory()
        for version in 1...schema {
            try reference.transaction {
                try Schema.addColumns(reference, version: version)
                try reference.execute(Schema.migrations[version - 1])
            }
        }
        func code(_ d: SQLiteDatabase) throws -> Set<String> {
            Set(try d.query("SELECT type || ' ' || name AS n FROM sqlite_master WHERE type IN ('trigger','view')").map { $0.string("n") })
        }
        guard try code(db).isSubset(of: try code(reference)) else { throw BackupError.damaged }
        // Имена таблиц берутся из эталона (свои), а не из чужого файла: в текст запроса чужое не попадает.
        let tables = try reference.query("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'").map { $0.string("name") }
        for table in tables {
            let need = Set(try reference.query("PRAGMA table_info(\(table))").map { $0.string("name") })
            let have = Set(try db.query("PRAGMA table_info(\(table))").map { $0.string("name") })
            guard have.isSuperset(of: need) else { throw BackupError.damaged }
        }
    }

    static func removeDatabase(_ file: URL) {
        for f in AppDatabase.companionFiles(file) { try? FileManager.default.removeItem(at: f) }
    }

    static func map(_ error: Error) -> BackupError {
        if let e = error as? BackupError { return e }
        switch error as? ProfileCipher.Failure {
        case .newerVersion: return .newerVersion
        case .wrongPassword: return .wrongPassword
        default: return .damaged
        }
    }

    // MARK: Папка «к замене»

    static let stagedDatabase = "pending.sqlite"
    static let stagedSecrets = "pending.sealed"
    static let stagedMarker = "pending.json"
    /// Прежние значения записей Связки ключей, которые замена перезапишет, — зашифрованы тем же одноразовым ключом.
    /// Нужны, чтобы вернуть пароли как были, даже если замену оборвали и доделывает уже другой запуск.
    static let stagedUndo = "pending.undo"
    static let outcomeFile = "outcome.json"
    /// Одноразовый ключ: им зашифрованы записи Связки ключей в папке «к замене» и подписана пометка.
    static let stageKeyName = BackupMaker.ownPrefix + "stage-key"

    /// Чем закрыта копия «перед заменой» (чтобы через месяц человек знал, каким паролем её открывать).
    enum SafetyLock: String, Codable, Sendable {
        /// Паролем копий по расписанию.
        case schedule
        /// Паролем файла, из которого возвращали.
        case file
    }

    /// Пометка «к замене» — пишется последней: есть пометка, значит, всё остальное уже лежит целиком.
    /// Она же — запись о ходе замены (`phase`), по которой следующий запуск доделывает оборванное.
    struct Marker: Codable, Equatable, Sendable {
        enum Phase: String, Codable, Sendable {
            /// Подготовлено; в данных Kaban ничего не менялось.
            case prepared
            /// Прежние значения паролей и настройки защиты записаны; прежние файлы базы отодвигаются, база из копии
            /// встаёт на место.
            case moving
            /// База из копии стоит на месте; идут смена схемы, настройки и записи Связки ключей.
            case installed
            /// Замена не удалась, идёт возврат прежнего (пароли, потом файлы базы). После обрыва доделывается он же.
            case rollingBack
        }
        var createdAt: Double
        var hasSecrets: Bool
        var counts: BackupFile.Counts
        /// Когда сделана копия, из которой возвращаем (секунды с 1970).
        var backupDate: Double
        /// Имя файла копии «перед заменой» в папке копий (nil — сделать её не просили).
        var safetyCopy: String?
        /// Чем закрыта копия «перед заменой» (nil — она без паролей).
        var safetyLock: SafetyLock?
        /// Контрольная сумма базы «к замене».
        var databaseSHA256 = ""
        var phase = Phase.prepared
        /// Имя, под которым отодвинута прежняя база (с этапа `moving`; nil — прежней базы не было).
        var previous: String?
        /// Нынешние настройки защиты этого Mac (с этапа `moving`; nil — прежней базы не было или она не прочиталась:
        /// тогда остаются значения копии).
        var kept: [String: String]?
        /// Проверочный код (HMAC одноразовым ключом из Связки ключей) от всего остального в пометке.
        var mac = ""
    }

    /// Прежнее значение одной записи Связки ключей (nil — записи не было).
    struct UndoEntry: Codable, Equatable, Sendable {
        var key: String
        var old: String?
    }

    /// Положить проверенную копию «к замене». Ошибка — папка очищена, данные Kaban не тронуты.
    static func stage(_ opened: Opened, in dir: URL = stageFolder, secrets store: SecretStore, safetyCopy: String?,
                      safetyLock: SafetyLock? = nil, now: Date = Date()) throws {
        let fm = FileManager.default
        clearStage(in: dir, secrets: store, keeping: opened.databaseFile)
        do {
            // Записи Связки ключей — только из файла с паролем (см. `open`); второй рубеж на случай иного пути.
            guard opened.secrets == nil || opened.key != nil else { throw BackupError.stageFailed }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // База та же, что показывали человеку: между проверкой и кнопкой файл лежал на диске.
            guard !opened.databaseSHA256.isEmpty, BackupFile.sha256(file: opened.databaseFile) == opened.databaseSHA256 else {
                throw BackupError.stageFailed
            }
            try fm.moveItem(at: opened.databaseFile, to: dir.appendingPathComponent(stagedDatabase))
            // Одноразовый ключ есть у любой замены, и без паролей тоже: им подписана пометка.
            let key = SymmetricKey(size: .bits256)
            if let items = opened.secrets {
                guard writeSealed(items, to: dir.appendingPathComponent(stagedSecrets), key: key) else { throw BackupError.stageFailed }
            }
            let keyText = key.withUnsafeBytes { Data($0).base64EncodedString() }
            guard store.set(stageKeyName, keyText), store.get(stageKeyName) == keyText else { throw BackupError.stageFailed }
            let marker = Marker(createdAt: now.timeIntervalSince1970, hasSecrets: opened.secrets != nil, counts: opened.preview.counts,
                                backupDate: opened.preview.date.timeIntervalSince1970, safetyCopy: safetyCopy, safetyLock: safetyLock,
                                databaseSHA256: opened.databaseSHA256)
            guard writeMarker(marker, key: key, in: dir) else { throw BackupError.stageFailed }
        } catch {
            clearStage(in: dir, secrets: store)
            opened.discard()
            throw BackupError.stageFailed
        }
    }

    /// Убрать всё из папки «к замене» и одноразовый ключ. Остаются итог прошлой замены и файл `keeping`
    /// (только что проверенная база из копии, которую сейчас кладут «к замене»).
    static func clearStage(in dir: URL = stageFolder, secrets store: SecretStore?, keeping: URL? = nil) {
        let fm = FileManager.default
        let kept = Set(keeping.map { AppDatabase.companionFiles($0).map(\.lastPathComponent) } ?? [])
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name != outcomeFile && !kept.contains(name) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
        if let store, store.get(stageKeyName) != nil { store.set(stageKeyName, nil) }
    }

    // MARK: Одноразовый ключ, пометка, зашифрованные файлы

    static func stageKey(_ store: SecretStore) -> SymmetricKey? {
        store.get(stageKeyName).flatMap(stageKey(text:))
    }

    /// Ключ из его записи в Связке ключей (запись уже прочитана).
    static func stageKey(text: String) -> SymmetricKey? {
        guard let data = Data(base64Encoded: text), data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    /// Проверочный код пометки: HMAC-SHA256 от пометки с пустым полем кода (ключи JSON — по алфавиту).
    static func code(for marker: Marker, key: SymmetricKey) -> String? {
        var m = marker
        m.mac = ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let body = try? encoder.encode(m) else { return nil }
        return HMAC<SHA256>.authenticationCode(for: body, using: key).map { String(format: "%02x", $0) }.joined()
    }

    /// Пометка, если она есть, разбирается и подписана ключом из Связки ключей; иначе nil.
    static func verifiedMarker(_ data: Data, key: SymmetricKey?) -> Marker? {
        guard let key, let marker = try? JSONDecoder().decode(Marker.self, from: data), !marker.mac.isEmpty,
              let expected = code(for: marker, key: key), expected == marker.mac else { return nil }
        return marker
    }

    /// Записать пометку: временный файл, сброс на диск, переименование поверх прежней — недописанной пометки не бывает.
    static func writeMarker(_ marker: Marker, key: SymmetricKey, in dir: URL) -> Bool {
        var m = marker
        guard let mac = code(for: m, key: key) else { return false }
        m.mac = mac
        guard let data = try? JSONEncoder().encode(m) else { return false }
        return writeDurably(data, to: dir.appendingPathComponent(stagedMarker))
    }

    /// Запись «временный файл → сброс на диск → переименование»: после обрыва на диске либо прежний файл, либо новый целиком.
    static func writeDurably(_ data: Data, to url: URL) -> Bool {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".writing-\(UUID().uuidString)")
        do {
            try SecureFile.write(data, to: temp)
            // Не сбросилось на диск — журнал записанным не считаем (01-Н27): после сбоя питания он мог бы оказаться пустым.
            let handle = try FileHandle(forWritingTo: temp)
            do { try handle.synchronize() } catch { try? handle.close(); throw error }
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return false
        }
        guard rename(temp.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: temp)
            return false
        }
        return true
    }

    static func writeSealed<T: Encodable>(_ value: T, to url: URL, key: SymmetricKey) -> Bool {
        guard let plain = try? JSONEncoder().encode(value), let sealed = try? AES.GCM.seal(plain, using: key).combined else { return false }
        return writeDurably(sealed, to: url)
    }

    static func readSealed<T: Decodable>(_ type: T.Type, from url: URL, key: SymmetricKey) -> T? {
        guard let sealed = try? Data(contentsOf: url), let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: key) else { return nil }
        return try? JSONDecoder().decode(type, from: plain)
    }
}
