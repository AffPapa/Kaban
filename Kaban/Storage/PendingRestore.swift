// Замена базы при запуске программы: отложенный возврат из копии (отдельный файл от `BackupRestore`, KK42).
import AppKit
import CryptoKit
import Foundation

/// Замена базы при запуске программы — до того, как база открыта. Здесь нет вопросов человеку: всё проверено и
/// подтверждено до перезапуска. Итог записывается в файл и показывается после запуска (`BackupCenter`).
@MainActor
enum PendingRestore {
    /// Замена, подготовленная давнее этого срока, не выполняется: перезапуск занимает секунды, а позже человек уже
    /// работает в прежних данных — заменять их было бы неожиданно. Начатую и оборванную замену срок не останавливает.
    static let freshness: TimeInterval = 15 * 60
    /// Сколько прежних файлов базы «до замены» хранить рядом с базой.
    static let keepPrevious = 2

    struct Outcome: Codable, Equatable, Sendable {
        enum Status: String, Codable, Sendable {
            /// Данные заменены.
            case applied
            /// Не получилось; всё возвращено как было (каждый шаг возврата проверен).
            case failed
            /// Подготовлено слишком давно или программа открылась с прежними данными — не выполнялось.
            case expired
            /// Пометку «к замене» не удалось проверить (её готовил не этот Kaban или пропал ключ) — не выполнялось.
            case rejected
            /// Замена не удалась, и вернуть прежнее удалось не всё: где лежит прежнее — сказано в итоге.
            case partial
        }
        var status: Status
        var at: Double
        var counts = BackupFile.Counts()
        var hasSecrets = false
        var backupDate: Double = 0
        var safetyCopy: String?
        /// Чем закрыта копия «перед заменой» (nil — без паролей).
        var safetyLock: BackupRestore.SafetyLock?
        /// Прежняя база, отодвинутая при замене (имя файла рядом с базой).
        var previousDatabase: String?
        /// Настройки защиты остались нынешними (из копии не взяты).
        var keptProtection = false
        /// Замену оборвали, и её доделал этот запуск.
        var resumed = false
    }

    /// Места, где замену можно «оборвать» в проверках — как принудительным завершением программы.
    enum Checkpoint: Equatable, Sendable {
        /// Прежние значения и ход записаны, файлы ещё не тронуты.
        case journaled
        /// Прежние файлы базы отодвинуты, базы из копии на месте ещё нет.
        case movedAside
        /// База из копии стоит на месте.
        case installed
        /// Записана запись Связки ключей с таким номером по порядку.
        case secret(Int)
        /// Идёт возврат прежнего: 0 — записано «идёт возврат», 1 — прежние пароли возвращены, 2 — база из копии убрана,
        /// 3 — прежние файлы базы стоят на месте (итог ещё не записан).
        case rollback(Int)
    }

    static func isPending(in dir: URL = BackupRestore.stageFolder) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent(BackupRestore.stagedMarker).path)
    }

    /// Запуск настоящей программы: если замена подготовлена — выполнить. Связку ключей открываем, только когда она нужна.
    static func applyAtLaunch() {
        while isPending() {
            // Хранилище — новое на каждую попытку: отказ Связки ключей бывает временным.
            _ = apply(database: AppPaths.database, stageDir: BackupRestore.stageFolder, secrets: KeychainSecretStore(), othersGone: waitForOtherCopies)
            // Замена начата и не доведена: на месте базы сейчас может не быть ничего или стоять база из копии без
            // нынешних настроек защиты. Открывать её рано.
            guard isUnfinished() else { return }
            if !askRetry() { exit(1) }
        }
    }

    /// Начатая замена лежит недоделанной. Подпись здесь не проверяется: Связка ключей могла и не ответить.
    static func isUnfinished(in dir: URL = BackupRestore.stageFolder) -> Bool {
        let url = dir.appendingPathComponent(BackupRestore.stagedMarker)
        // Пометка лежит, а прочитать её не вышло: была ли замена начата, неизвестно — базу открывать рано.
        guard let data = try? Data(contentsOf: url) else { return FileManager.default.fileExists(atPath: url.path) }
        guard let marker = try? JSONDecoder().decode(BackupRestore.Marker.self, from: data) else { return false }
        return marker.phase != .prepared
    }

    private static func askRetry() -> Bool {
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = String(localized: "Возврат из копии ещё не закончен")
        a.informativeText = String(localized: "Связка ключей не отвечает или открыта вторая копия Kaban. Прежние данные сохранены. Нажмите «Повторить попытку» — Kaban доведёт возврат до конца.")
        a.addButton(withTitle: String(localized: "Повторить попытку"))
        a.addButton(withTitle: String(localized: "Выйти"))
        return a.runModal() == .alertFirstButtonReturn
    }

    /// Прежняя копия программы (та, что подготовила замену) ещё закрывается и держит базу — ждём её выхода.
    static func waitForOtherCopies() -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while true {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppPaths.bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
            if others.isEmpty { return true }
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    /// Выполнить подготовленную замену или доделать оборванную. nil — замены нет или её сейчас выполнять нельзя
    /// (подготовленное остаётся лежать). `interrupt` — только для проверок: «оборвать» работу в названном месте.
    @discardableResult
    static func apply(database: URL, stageDir: URL, secrets store: SecretStore, now: Date = Date(),
                      othersGone: () -> Bool = { true }, interrupt: (Checkpoint) -> Bool = { _ in false }) -> Outcome? {
        let fm = FileManager.default
        let markerURL = stageDir.appendingPathComponent(BackupRestore.stagedMarker)
        guard let markerData = try? Data(contentsOf: markerURL) else { return nil }
        func finish(_ outcome: Outcome) -> Outcome {
            BackupRestore.clearStage(in: stageDir, secrets: store)
            if let d = try? JSONEncoder().encode(outcome) { try? SecureFile.write(d, to: stageDir.appendingPathComponent(BackupRestore.outcomeFile)) }
            return outcome
        }
        // Пометка без верной подписи — не наша (подложена или пропал ключ): по ней не делается ничего.
        // Связка ключей не ответила — это не «ключа нет»: подготовленное остаётся лежать до следующей попытки.
        // Ключ читается один раз: второй отказ Связки ключей иначе сошёл бы за «ключа нет».
        let stageKey: SymmetricKey?
        switch store.lookup(BackupRestore.stageKeyName) {
        case .unavailable: return nil
        case .missing: stageKey = nil
        case .value(let text): stageKey = BackupRestore.stageKey(text: text)
        }
        guard let stageKey, var marker = BackupRestore.verifiedMarker(markerData, key: stageKey) else {
            // Ключ пропал посреди замены, и базы на месте нет: прежняя лежит рядом отодвинутой — возвращаем её.
            // Имя берём из папки, а не из непроверенной пометки.
            if !fm.fileExists(atPath: database.path), let previous = previousDatabases(of: database).first {
                _ = moveAside(previous, to: database)
            }
            return finish(Outcome(status: .rejected, at: now.timeIntervalSince1970))
        }
        var outcome = Outcome(status: .failed, at: now.timeIntervalSince1970, counts: marker.counts, hasSecrets: marker.hasSecrets,
                              backupDate: marker.backupDate, safetyCopy: marker.safetyCopy, safetyLock: marker.safetyLock)
        outcome.resumed = marker.phase != .prepared
        if marker.phase == .prepared {
            let age = now.timeIntervalSince1970 - marker.createdAt
            guard age <= freshness, age >= -3600 else {
                outcome.status = .expired
                return finish(outcome)
            }
        }
        guard othersGone() else { return nil }

        let staged = stageDir.appendingPathComponent(BackupRestore.stagedDatabase)
        let undoURL = stageDir.appendingPathComponent(BackupRestore.stagedUndo)
        let folder = database.deletingLastPathComponent()
        // Что уже сделано с файлами базы — от этого зависит, что и как возвращать.
        var previous: URL? { marker.previous.map { folder.appendingPathComponent($0) } }
        var movedAside = false
        var installed = false
        var undo: [BackupRestore.UndoEntry] = []
        var undoKnown = true

        /// Вернуть всё как было: записи Связки ключей (по списку прежних значений) и файлы базы. Каждый шаг проверяется;
        /// итог «всё как было» — только если вернулось всё, иначе «вернуть удалось не всё» с именами того, где прежнее.
        func fail() -> Outcome? {
            // «Идёт возврат» записывается до первого шага: после обрыва следующий запуск продолжит возврат, а не примет
            // вернувшуюся прежнюю базу за базу из копии.
            let resumedRollback = marker.phase == .rollingBack
            if marker.phase != .prepared, !resumedRollback {
                marker.phase = .rollingBack
                _ = BackupRestore.writeMarker(marker, key: stageKey, in: stageDir)
            }
            if interrupt(.rollback(0)) { return nil }
            var clean = undoKnown
            for entry in undo.reversed() {
                if let old = entry.old {
                    if store.get(entry.key) != old, !store.set(entry.key, old) || store.get(entry.key) != old { clean = false }
                } else if store.lookup(entry.key) != .missing {
                    // Записи раньше не было. «Не прочиталась» — не «нет»: пароль из копии мог остаться в Связке ключей,
                    // и «всё как было» говорить можно, только когда Связка подтвердила, что его там нет.
                    if !store.set(entry.key, nil) || store.lookup(entry.key) != .missing { clean = false }
                }
            }
            if interrupt(.rollback(1)) { return nil }
            let previousThere = previous.map { fm.fileExists(atPath: $0.path) } ?? false
            if installed {
                if movedAside, !previousThere {
                    clean = false   // отодвинутой прежней базы нет: база из копии остаётся на месте — другой у человека нет
                } else {
                    BackupRestore.removeDatabase(database)
                    if fm.fileExists(atPath: database.path) { clean = false }
                }
            }
            if interrupt(.rollback(2)) { return nil }
            // Возврат оборвали между файлами: сама база уже на месте, а её журнал ещё лежит отодвинутым.
            let strayJournal = resumedRollback && !previousThere
                && (previous.map { AppDatabase.companionFiles($0).contains { fm.fileExists(atPath: $0.path) } } ?? false)
            if movedAside, let previous, previousThere || strayJournal {
                for (from, to) in zip(AppDatabase.companionFiles(previous), AppDatabase.companionFiles(database)) where fm.fileExists(atPath: from.path) {
                    if fm.fileExists(atPath: to.path) { clean = false; continue }
                    do { try fm.moveItem(at: from, to: to) } catch { clean = false }
                }
            }
            // База была — и должна стоять на месте: иначе «всё как было» говорить нельзя.
            if marker.previous != nil, !fm.fileExists(atPath: database.path) { clean = false }
            if interrupt(.rollback(3)) { return nil }
            outcome.status = clean ? .failed : .partial
            if !clean, let previous, fm.fileExists(atPath: previous.path) { outcome.previousDatabase = previous.lastPathComponent }
            return finish(outcome)
        }

        // Оборванная замена: что уже сделано с файлами базы и какие прежние значения паролей записаны.
        if marker.phase != .prepared {
            movedAside = previous != nil
            // Базы «к замене» в папке нет — значит, она встала на место. На этапе `moving` это ещё надо подтвердить:
            // прежняя база должна лежать отодвинутой (иначе на месте стоит прежняя, а база «к замене» пропала).
            installed = !fm.fileExists(atPath: staged.path) && fm.fileExists(atPath: database.path)
                && (marker.phase == .installed || previous.map { fm.fileExists(atPath: $0.path) } ?? true)
            if let list = BackupRestore.readSealed([BackupRestore.UndoEntry].self, from: undoURL, key: stageKey) {
                undo = list
            } else {
                undoKnown = false   // прежние значения паролей неизвестны: при неудаче честно скажем «вернуть удалось не всё»
            }
        }
        // Прошлый запуск уже возвращал прежнее и не закончил. Отодвинутая прежняя база ещё лежит — на месте стоит база
        // из копии (её и убираем); не лежит — на месте уже прежняя, её не трогаем.
        if marker.phase == .rollingBack {
            installed = fm.fileExists(atPath: database.path) && (previous.map { fm.fileExists(atPath: $0.path) } ?? true)
            return fail()
        }

        // Записи Связки ключей из папки «к замене»: расшифровать до любых перемен. Оборванную замену без них
        // довести нельзя — остаётся вернуть прежнее.
        var items: [String: String] = [:]
        if marker.hasSecrets {
            guard let decoded = BackupRestore.readSealed([String: String].self, from: stageDir.appendingPathComponent(BackupRestore.stagedSecrets),
                                                         key: stageKey) else {
                return marker.phase == .prepared ? finish(outcome) : fail()
            }
            items = decoded.filter { BackupMaker.isCarried($0.key) }   // записи почты из копии нынешние не затирают
        }

        if marker.phase == .prepared {
            // 0. До любых перемен: база «к замене» та же, что проверяли; прежние значения паролей и нынешние настройки
            //    защиты записаны; ход замены записан. Сбой здесь — данные не тронуты.
            guard fm.fileExists(atPath: staged.path), BackupFile.sha256(file: staged) == marker.databaseSHA256 else { return finish(outcome) }
            guard let before = undoList(for: items, in: store),
                  BackupRestore.writeSealed(before, to: undoURL, key: stageKey) else { return finish(outcome) }
            undo = before
            let hadDatabase = fm.fileExists(atPath: database.path)
            marker.kept = hadDatabase ? keptSettings(of: database) : nil
            // База есть, а её настройки защиты не прочитались: взять их из копии значило бы молча снять замок.
            if hadDatabase, marker.kept == nil { return finish(outcome) }
            marker.previous = hadDatabase ? asideTarget(for: database, now: now).lastPathComponent : nil
            marker.phase = .moving
            guard BackupRestore.writeMarker(marker, key: stageKey, in: stageDir) else { return finish(outcome) }
            if interrupt(.journaled) { return nil }
        }

        if marker.phase == .moving {
            if fm.fileExists(atPath: staged.path) {
                // База «к замене» — та же, что проверяли: после обрыва она лежала на диске, сверяем снова.
                guard BackupFile.sha256(file: staged) == marker.databaseSHA256 else { return fail() }
                // 1. Прежние файлы базы отодвигаются (вместе с журналом), не удаляются. После обрыва — доделывается.
                if let previous {
                    movedAside = true
                    guard moveAside(database, to: previous) else { return fail() }
                }
                if interrupt(.movedAside) { return nil }
                // 2. База из копии встаёт на место.
                do { try fm.moveItem(at: staged, to: database) } catch { return fail() }
                installed = true
            }
            // Базы «к замене» в папке нет (обрыв между «встала на место» и записью об этом): на месте должна стоять она,
            // а прежняя — лежать отодвинутой. Иначе доделывать нечего.
            guard installed else { return fail() }
            marker.phase = .installed
            guard BackupRestore.writeMarker(marker, key: stageKey, in: stageDir) else { return fail() }
            if interrupt(.installed) { return nil }
        }
        guard installed else { return fail() }

        // 3. База открывается так же, как её откроет программа (со сменой схемы, если копия старая). Все шаги можно
        //    повторять: после обрыва следующий запуск проходит их заново.
        do {
            let opened = try AppDatabase(db: SQLiteDatabase(path: database.path))
            // Настройки установленной базы читаются до правок: по непрочитанным «убрать чужое» не сделало бы ничего.
            try opened.loadSettings()
            // Профилей, созданных после копии, в базе теперь нет, а их данные сайтов на диске остались: обслуживание
            // не должно счесть их «без владельца» (так же, как после пересоздания повреждённой базы).
            opened.setSetting(AutomationSettingKey.cleanupHold, "1")
            guard opened.setting(AutomationSettingKey.cleanupHold) == "1" else { throw BackupError.stageFailed }
            // Настройки защиты — нынешние, а не из копии: замок и Touch ID возвратом из копии не выключаются.
            if let kept = marker.kept {
                for key in BackupRestore.keptSettings {
                    opened.setSetting(key, kept[key])
                    guard opened.setting(key) == kept[key] else { throw BackupError.stageFailed }
                }
            } else if let chats = opened.setting(WorkChatStore.key) {
                // Прежних путей рабочих чатов не знаем: «напрямую» из старой копии показало бы настоящий адрес без вопроса.
                let closed = WorkChatStore.withUnknownPaths(chats)
                opened.setSetting(WorkChatStore.key, closed)
                guard opened.setting(WorkChatStore.key) == closed else { throw BackupError.stageFailed }
            }
            // Разрешения «мимо прокси» из копии не возвращаются и тогда, когда прежней базы нет или она не прочиталась.
            for prefix in BackupRestore.keptPrefixes {
                let now = (marker.kept ?? [:]).filter { $0.key.hasPrefix(prefix) }
                for key in Set(opened.settingKeys(prefix: prefix)).union(now.keys) {
                    opened.setSetting(key, now[key])
                    guard opened.setting(key) == now[key] else { throw BackupError.stageFailed }
                }
            }
            // Запомненные числа куки и сроки входов в копии — про куки того дня, а сами куки в профилях остаются
            // нынешние: старые записи давали бы ложное «вход потерян» до первого чтения. Убираются — сведения
            // соберутся заново, когда профиль откроют.
            try opened.db.run("DELETE FROM site_settings WHERE host='' AND key IN (?,?)", [BackupRestore.derivedCookieKeys[0], BackupRestore.derivedCookieKeys[1]])
            // Профиль, который в копии удалялся, а сейчас у человека живой: удаление после запуска продолжилось бы
            // само и стёрло бы его нынешние куки, пароли и заметки. Такой профиль возвращается живым — удалять ли его,
            // решает человек. Прежняя база не читается — живым считается каждый.
            let deleting = try opened.db.query("SELECT id FROM profiles WHERE state='pendingDeletion'")
            if !deleting.isEmpty, let previous {
                let before = try? SQLiteDatabase(path: previous.path, busyTimeout: 500, readOnly: true)
                for r in deleting {
                    // Состояние — нынешнее (профиль мог лежать в архиве).
                    var state: String? = "active"
                    if let before, let found = try? before.query("SELECT state FROM profiles WHERE id=? AND state<>'pendingDeletion'", [r["id"]]) {
                        state = found.first?.string("state")
                    }
                    if let state { try opened.db.run("UPDATE profiles SET state=?, deletion_step=0 WHERE id=?", [state, r["id"]]) }
                }
            }
        } catch {
            return fail()
        }
        // 4. Записи Связки ключей — только те, что отличаются от копии (их список уже есть: это список прежних значений;
        //    лишний раз Связку ключей не читаем — на тысячах записей это секунды при запуске). После обрыва список
        //    сверяется заново: уже записанное пропускается, дописывается оставшееся.
        var pending = undo.compactMap { entry in items[entry.key].map { (key: entry.key, value: $0) } }
        if outcome.resumed || !undoKnown {
            pending = items.sorted(by: { $0.key < $1.key }).filter { store.get($0.key) != $0.value }.map { (key: $0.key, value: $0.value) }
        }
        for (n, entry) in pending.enumerated() {
            guard store.set(entry.key, entry.value) else { return fail() }
            if interrupt(.secret(n)) { return nil }
        }
        outcome.status = .applied
        outcome.previousDatabase = previous?.lastPathComponent
        outcome.keptProtection = marker.kept != nil
        prunePrevious(of: database)
        return finish(outcome)
    }

    /// Прежние значения записей Связки ключей, которые замена перезапишет. nil — Связка ключей не отвечает или запись
    /// есть, а её значение не прочиталось: тогда замену не начинаем (иначе при откате такую запись пришлось бы удалить).
    /// Запись, оставшаяся в старой связке и ждущая, что её введут заново (`isLeftUnread`), замене не мешает: значения
    /// у программы нет, прежним считается «записи нет».
    static func undoList(for items: [String: String], in store: SecretStore) -> [BackupRestore.UndoEntry]? {
        guard !items.isEmpty else { return [] }
        guard let existing = store.readableKeys(prefix: "").map(Set.init) else { return nil }
        var list: [BackupRestore.UndoEntry] = []
        for (key, value) in items.sorted(by: { $0.key < $1.key }) {
            let old = store.get(key)
            if old == nil, existing.contains(key), !store.isLeftUnread(key) { return nil }
            if old != value { list.append(BackupRestore.UndoEntry(key: key, old: old)) }
        }
        return list
    }

    /// Нынешние настройки защиты из базы, которую сейчас заменят. nil — база не прочиталась (остаются значения копии).
    /// Читается своим соединением без смены схемы; закрывается до того, как файлы базы отодвинут.
    static func keptSettings(of database: URL) -> [String: String]? {
        guard let db = try? SQLiteDatabase(path: database.path, busyTimeout: 500) else { return nil }
        let marks = BackupRestore.keptSettings.map { _ in "?" }.joined(separator: ",")
        let like = BackupRestore.keptPrefixes.map { _ in " OR key LIKE ?" }.joined()
        guard let rows = try? db.query("SELECT key,value FROM settings WHERE key IN (\(marks))\(like)",
                                       BackupRestore.keptSettings + BackupRestore.keptPrefixes.map { $0 + "%" }) else { return nil }
        var kept: [String: String] = [:]
        for r in rows { kept[r.string("key")] = r.string("value") }
        return kept
    }

    /// Программа открылась с прежними данными, а подготовленная замена так и лежит: новая копия программы не дождалась
    /// выхода прежней. Снять подготовленное и сказать об этом — иначе база молча заменилась бы при каком-то следующем
    /// запуске, вместе с работой, сделанной за это время. Начатую и оборванную замену не трогаем: её доделает запуск.
    static func dropDeferred(in dir: URL = BackupRestore.stageFolder, secrets store: SecretStore, now: Date = Date()) -> Outcome? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(BackupRestore.stagedMarker)) else { return nil }
        // Начатую замену без ответа Связки ключей не выбрасываем; не начатую снять можно всегда — данные не менялись.
        if store.lookup(BackupRestore.stageKeyName) == .unavailable, isUnfinished(in: dir) { return nil }
        let marker = BackupRestore.verifiedMarker(data, key: BackupRestore.stageKey(store))
        if let marker, marker.phase != .prepared { return nil }
        BackupRestore.clearStage(in: dir, secrets: store)
        guard let marker else { return Outcome(status: .rejected, at: now.timeIntervalSince1970) }
        return Outcome(status: .expired, at: now.timeIntervalSince1970, counts: marker.counts, hasSecrets: marker.hasSecrets,
                       backupDate: marker.backupDate, safetyCopy: marker.safetyCopy, safetyLock: marker.safetyLock)
    }

    /// Итог последней замены: прочитать и забыть (показывается один раз).
    static func takeOutcome(in dir: URL = BackupRestore.stageFolder) -> Outcome? {
        let url = dir.appendingPathComponent(BackupRestore.outcomeFile)
        guard let data = try? Data(contentsOf: url) else { return nil }
        try? FileManager.default.removeItem(at: url)
        return try? JSONDecoder().decode(Outcome.self, from: data)
    }

    // MARK: Прежняя база

    static let previousMark = "-before-restore-"

    /// Свободное имя для отодвинутой базы: `kaban-before-restore-<время>.sqlite`.
    static func asideTarget(for url: URL, now: Date) -> URL {
        let fm = FileManager.default
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "sqlite" : url.pathExtension
        let stamp = Int(now.timeIntervalSince1970)
        var target = url.deletingLastPathComponent().appendingPathComponent("\(stem)\(previousMark)\(stamp).\(ext)")
        var n = 1
        while AppDatabase.companionFiles(target).contains(where: { fm.fileExists(atPath: $0.path) }) {
            target = url.deletingLastPathComponent().appendingPathComponent("\(stem)\(previousMark)\(stamp)-\(n).\(ext)")
            n += 1
        }
        return target
    }

    /// Отодвинуть файлы базы (база, журнал, общая память) под именем `target`. Можно звать повторно после обрыва:
    /// переносится только то, что ещё лежит на прежнем месте. false — какой-то файл перенести не вышло.
    static func moveAside(_ url: URL, to target: URL) -> Bool {
        let fm = FileManager.default
        for (from, to) in zip(AppDatabase.companionFiles(url), AppDatabase.companionFiles(target)) where fm.fileExists(atPath: from.path) {
            if fm.fileExists(atPath: to.path) { return false }
            do { try fm.moveItem(at: from, to: to) } catch { return false }
        }
        return fm.fileExists(atPath: target.path)
    }

    /// Прежние базы «до замены» рядом с базой, новые первыми.
    static func previousDatabases(of url: URL) -> [URL] {
        let dir = url.deletingLastPathComponent()
        let prefix = url.deletingPathExtension().lastPathComponent + previousMark
        let ext = "." + (url.pathExtension.isEmpty ? "sqlite" : url.pathExtension)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(ext) }
            .sorted(by: >).map { dir.appendingPathComponent($0) }
    }

    /// Оставить последние `keepPrevious` прежних баз.
    static func prunePrevious(of url: URL) {
        for old in previousDatabases(of: url).dropFirst(keepPrevious) { BackupRestore.removeDatabase(old) }
    }
}
