import AppKit
import WebKit

/// Автомат «Обслуживание само».
///
/// Правило безопасности: сам автомат не удаляет ничего, что нельзя вернуть. Данные сайтов без профиля и записи Связки
/// ключей без владельца он только замечает; через неделю в настройках появляется строка с кнопкой «Удалить…» — удаляет
/// человек. Единственное исключение — «Убирать старую историю» (`historyTrimKey`): по умолчанию выключено, включает человек. Если база была пересоздана после повреждения (`cleanupHold`), «без владельца» оказалось бы всё прежнее —
/// тогда автомат не замечает и не предлагает ничего. Куки, пароли, закладки и кэш живых профилей не трогаются никогда; история — только если человек включил уборку по сроку и числу.
///
/// Части:
/// — раз в сутки: наблюдение за данными без владельца; сам удаляет только старые журналы прогрева и старые строки
///   «сделано само» (последние 20 журналов на профиль остаются), `PRAGMA optimize`; об удалённом — строка в журнале;
/// — сон вкладок: срок один (30 минут), при нехватке памяти — раньше.
/// В тестах цикл не запускается — шаги зовут явно, часы подменяются.
@MainActor
final class AutoUpkeep: ObservableObject {
    static let shared = AutoUpkeep()

    /// Сколько кандидат на удаление ждёт между первым наблюдением и удалением.
    static let candidateWait: TimeInterval = 7 * 86400
    /// Чистка — не чаще раза в сутки.
    static let period: TimeInterval = 86400
    /// Первая проверка — через 5 минут после запуска программы.
    static let launchDelay: TimeInterval = 5 * 60
    /// Журналы прогрева и строки «сделано само» старше этого срока удаляются.
    static let logAge: TimeInterval = 30 * 86400
    /// …но последние столько журналов прогрева на профиль остаются.
    static let keepRunsPerProfile = 20
    /// «Убирать старую историю»: "1" — раз в сутки из истории каждого профиля уходят записи старше `historyKeepDays` и
    /// сверх `historyKeepRows` самых свежих. Без ключа и при "0" — история не трогается (она — данные человека).
    static let historyTrimKey = "historyTrim"
    static let historyKeepDays = 180
    static let historyKeepRows = 10_000
    /// Срок сна фоновых вкладок, минут. Выбора больше нет.
    static let sleepMinutes = 30
    static let sleepKey = "hibernateMin"

    // Подменяется в тестах.
    var now: () -> Date = { Date() }
    var storeIDs: () async -> [UUID] = { await DataStoreRegistry.allStoreIdentifiers() }
    var removeStore: (UUID) async throws -> Void = { try await DataStoreRegistry.removeStore($0) }
    /// Идёт удаление профиля или прогрев — чистку откладываем.
    var busy: () -> Bool = {
        !BrowserApp.shared.profiles.pendingDeletion.isEmpty || RobotQueue.shared.busyCount > 0
    }

    private var loop: Task<Void, Never>?
    private var memorySource: DispatchSourceMemoryPressure?
    private var app: BrowserApp { BrowserApp.shared }

    init() {
        // Под XCTest база живёт в памяти, а хранилища WebKit — в общем контейнере с настоящим браузером: для тестовой базы
        // все настоящие профили владельца «без владельца». Поэтому в тестах настоящие список и удаление отключены —
        // тест подставляет свои.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil {
            storeIDs = { [] }
            removeStore = { _ in }
        }
    }

    /// Старт программы. В тестах ни цикл, ни слежение за памятью не запускаются.
    func start() {
        guard loop == nil, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil, !SmokeTest.isActive else { return }
        normalizeSleepSetting()
        loop = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.launchDelay * 1e9))
            while !Task.isCancelled {
                await self?.runIfDue()
                try? await Task.sleep(nanoseconds: 3600 * 1_000_000_000)
            }
        }
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            let critical = src.data.contains(.critical)
            MainActor.assumeIsolated { _ = self?.memoryPressure(critical: critical) }
        }
        src.resume()
        memorySource = src
    }

    // MARK: - Чистка

    struct CleanupResult: Codable, Equatable {
        var stores = 0
        var keys = 0
        var runs = 0
        var actions = 0
        /// Убрано записей истории (nil — уборка истории выключена или в записи прежней версии).
        var history: Int? = nil
        /// Секунды с 1970 — когда.
        var at: Double = 0
    }

    /// Пора ли: прошли сутки с прошлой чистки и сейчас не идёт ни удаление профиля, ни прогрев.
    func isDue() -> Bool {
        guard !busy() else { return false }
        let last = app.database.setting(AutomationSettingKey.cleanupAt).flatMap(Double.init) ?? 0
        return now().timeIntervalSince1970 - last >= Self.period
    }

    @discardableResult
    func runIfDue() async -> CleanupResult? {
        guard isDue() else { return nil }
        return await cleanup()
    }

    /// Одна чистка. Любой сбой чтения базы или Связки — эта часть пропускается до следующего дня; ошибок не показываем.
    /// Данные сайтов и записи Связки здесь НЕ удаляются — только замечаются (см. `removeOrphans`).
    @discardableResult
    func cleanup() async -> CleanupResult {
        let t = now()
        var result = CleanupResult(at: t.timeIntervalSince1970)
        await observeOrphans(at: t)

        // Журналы прогрева старше месяца (последние 20 на профиль остаются) и старые строки «сделано само».
        result.runs = purgeRobotRuns(olderThan: t.addingTimeInterval(-Self.logAge))
        let log = AutoActionLog(db: app.database.db)
        result.actions = log.purge(olderThan: t.addingTimeInterval(-Self.logAge))
        if historyTrimOn { result.history = trimHistory(at: t) }
        _ = try? app.database.db.run("PRAGMA optimize")
        if result.runs + result.actions + (result.history ?? 0) > 0 {
            log.add(profileID: nil, kind: AutoActionKind.upkeepCleanup, params: result, undo: AutoWarmNoUndo(), at: t)
        }
        app.database.setSetting(AutomationSettingKey.cleanupAt, String(t.timeIntervalSince1970))
        objectWillChange.send()
        return result
    }

    /// База пересоздана после повреждения: все прежние данные сайтов и пароли выглядят «без владельца», хотя владелец —
    /// профили отодвинутой копии базы. Пока отметка стоит, обслуживание их не замечает и удалить не предлагает.
    var isHeld: Bool { app.database.setting(AutomationSettingKey.cleanupHold) == "1" }

    /// Замечает данные сайтов без профиля и записи Связки без владельца: время первого наблюдения — в кандидаты.
    /// Владельцы данных сайтов: ВСЕ строки профилей (архив и «удаляется» тоже) и всё, что открыто сейчас.
    private func observeOrphans(at t: Date) async {
        guard !isHeld else { saveCandidates([:]); return }
        var candidates = loadCandidates()
        var seen = Set<String>()
        if let owned = ownedStores() {
            let all = await storeIDs()
            // Пока ждали список, профиль могли создать — владельцев перечитываем.
            let ownedNow = ownedStores() ?? owned
            candidates = loadCandidates()
            for id in all where !ownedNow.contains(id) && !app.registry.hasLiveStore(id) { seen.insert("store:" + id.uuidString) }
        } else {
            seen.formUnion(candidates.keys.filter { $0.hasPrefix("store:") })   // базу не прочли — кандидатов не теряем
        }
        if let orphans = orphanSecretKeys() {
            seen.formUnion(orphans.map { "key:" + $0 })
        } else {
            seen.formUnion(candidates.keys.filter { $0.hasPrefix("key:") })
        }
        // Кандидаты, у которых владелец нашёлся (или которых уже нет), из списка уходят.
        candidates = candidates.filter { seen.contains($0.key) }
        for key in seen where candidates[key] == nil { candidates[key] = t.timeIntervalSince1970 }
        saveCandidates(candidates)
    }

    /// Кандидаты, за которыми наблюдали не меньше недели, — их можно предложить удалить.
    func readyCandidates() -> [String] {
        guard !isHeld else { return [] }
        let t = now().timeIntervalSince1970
        return loadCandidates().filter { t - $0.value >= Self.candidateWait }.keys.sorted()
    }

    /// Строка настроек «найдено лишнее» (рядом — кнопка «Удалить…»); nil — предлагать нечего.
    var orphansText: String? {
        let ready = readyCandidates()
        let stores = ready.filter { $0.hasPrefix("store:") }.count, keys = ready.count - stores
        guard !ready.isEmpty else { return nil }
        return String(localized: "Остались данные без владельца: данные сайтов удалённых профилей — \(stores), записи Связки ключей — \(keys)")
    }

    /// «Удалить…» в настройках — явное действие человека: удаляются кандидаты, прождавшие неделю и до сих пор без владельца.
    /// Отмены нет, поэтому сам автомат этого не делает никогда.
    /// Сколько записей удаляется подряд без передышки главному потоку.
    static let removeBatch = 50
    /// Сколько раз чистка читала из базы и Связки список «записи без владельца» — для проверок.
    private(set) var orphanReads = 0

    @discardableResult
    func removeOrphans() async -> CleanupResult {
        let t = now()
        var result = CleanupResult(at: t.timeIntervalSince1970)
        guard !isHeld, !busy() else { return result }
        // Тысячи записей после массового удаления профилей: список кандидатов пишется раз на порцию, а не после
        // каждой записи, и между порциями главный поток отдаётся окнам. Список «кто без владельца» читается из базы и
        // Связки один раз на отрезок без ожиданий: за это время владелец появиться не может; после любого ожидания
        // (удаление хранилища, передышка) он читается заново — проверка «прямо перед удалением» остаётся.
        var forgotten: [String] = []
        func flush() {
            guard !forgotten.isEmpty else { return }
            var c = loadCandidates()
            for k in forgotten { c[k] = nil }
            saveCandidates(c)
            forgotten = []
        }
        var orphanKeys: Set<String>??   // nil — надо прочесть; .some(nil) — прочесть не удалось
        var sinceBreath = 0
        for key in readyCandidates() {
            if key.hasPrefix("store:"), let id = UUID(uuidString: String(key.dropFirst(6))) {
                // Владелец мог появиться — проверяем прямо перед удалением.
                guard ownedStores()?.contains(id) == false, !app.registry.hasLiveStore(id) else { continue }
                if (try? await removeStore(id)) != nil { result.stores += 1; forgotten.append(key) }
                orphanKeys = nil
            } else if key.hasPrefix("key:") {
                let name = String(key.dropFirst(4))
                if orphanKeys == nil { orphanKeys = .some(orphanSecretKeys().map(Set.init)) }
                guard let known = orphanKeys, known?.contains(name) == true else { continue }
                if app.secrets.set(name, nil) { result.keys += 1; forgotten.append(key) }
            }
            sinceBreath += 1
            if sinceBreath >= Self.removeBatch {
                sinceBreath = 0
                flush()
                await Task.yield()
                orphanKeys = nil
                guard !isHeld, !busy() else { break }
            }
        }
        flush()
        if result.stores + result.keys > 0 {
            app.database.setJSON(AutomationSettingKey.cleanupLast, result)
            AutoActionLog(db: app.database.db).add(profileID: nil, kind: AutoActionKind.upkeepRemoved, params: result, undo: AutoWarmNoUndo(), at: t)
        }
        objectWillChange.send()
        return result
    }

    /// Хранилища, у которых есть владелец. nil — базу прочесть не удалось: чистить нельзя.
    private func ownedStores() -> Set<UUID>? {
        guard let rows = try? app.database.db.query("SELECT store_uuid FROM profiles") else { return nil }
        let ids = rows.compactMap { $0.uuid("store_uuid") }
        guard ids.count == rows.count else { return nil }   // непонятная строка — не рискуем
        guard let chats = WorkChatStore.ownedStores(app.database) else { return nil }   // список рабочих чатов не прочли
        return Set(ids).union(chats)
    }

    /// Записи Связки без владельца. nil — Связка или база недоступны: ничего не трогаем.
    private func orphanSecretKeys() -> [String]? {
        orphanReads += 1
        guard let profileRows = try? app.database.db.query("SELECT id FROM profiles"),
              let proxyRows = try? app.database.db.query("SELECT id FROM proxies"),
              let profileKeys = app.secrets.readableKeys(prefix: "profile."),
              let proxyKeys = app.secrets.readableKeys(prefix: "proxy.") else { return nil }
        let profiles = Set(profileRows.compactMap { $0.uuid("id") }), proxies = Set(proxyRows.compactMap { $0.uuid("id") })
        guard profiles.count == profileRows.count, proxies.count == proxyRows.count else { return nil }
        var out: [String] = []
        for k in profileKeys {
            guard let id = Self.ownerID(of: k, prefix: "profile.") else { continue }   // чужой вид ключа — не наш
            if !profiles.contains(id) { out.append(k) }
        }
        for k in proxyKeys {
            guard let id = Self.ownerID(of: k, prefix: "proxy.") else { continue }
            if !proxies.contains(id) { out.append(k) }
        }
        return out
    }

    /// id владельца из имени ключа `<prefix><UUID>` или `<prefix><UUID>.<дальше>`; nil — имя устроено иначе.
    nonisolated static func ownerID(of key: String, prefix: String) -> UUID? {
        guard key.hasPrefix(prefix) else { return nil }
        let rest = key.dropFirst(prefix.count)
        guard rest.count >= 36 else { return nil }
        let tail = rest.dropFirst(36)
        guard tail.isEmpty || tail.hasPrefix(".") else { return nil }
        return UUID(uuidString: String(rest.prefix(36)))
    }

    /// Журналы прогрева: старше срока — удалить, но последние `keepRunsPerProfile` на профиль оставить.
    /// Профили с запретом `automation.upkeep` не трогаются.
    private func purgeRobotRuns(olderThan date: Date) -> Int {
        let db = app.database.db
        let skip = app.profiles.profiles.filter { !$0.automation.upkeep }.map(\.id)
        let marks = skip.isEmpty ? "" : " AND profile_id NOT IN (\(skip.map { _ in "?" }.joined(separator: ",")))"
        let args: [SQLConvertible] = [date, Self.keepRunsPerProfile] + skip.map { $0 as SQLConvertible }
        guard (try? db.run("""
            DELETE FROM robot_runs WHERE COALESCE(finished_at, started_at) < ? AND id NOT IN (
              SELECT id FROM (SELECT id, ROW_NUMBER() OVER (PARTITION BY profile_id ORDER BY COALESCE(finished_at, started_at) DESC, id) AS n FROM robot_runs)
              WHERE n <= ?)\(marks)
            """, args)) != nil else { return 0 }
        return Int((try? db.scalar("SELECT changes()").int) ?? 0)
    }

    /// «Убирать старую историю» включено человеком (по умолчанию — нет).
    var historyTrimOn: Bool {
        get { app.database.setting(Self.historyTrimKey) == "1" }
        set { app.database.setSetting(Self.historyTrimKey, newValue ? "1" : nil); objectWillChange.send() }
    }

    /// Из истории каждого профиля уходят записи старше `historyKeepDays` и сверх `historyKeepRows` свежих. Профили с запретом
    /// `automation.upkeep` не трогаются. Возвращает, сколько записей убрано; сбой базы — 0.
    @discardableResult
    func trimHistory(at t: Date, days: Int = AutoUpkeep.historyKeepDays, rows: Int = AutoUpkeep.historyKeepRows) -> Int {
        let db = app.database.db
        let skip = Set(app.profiles.profiles.filter { !$0.automation.upkeep }.map(\.id))
        var removed = 0
        func gone() -> Int { Int((try? db.scalar("SELECT changes()").int) ?? 0) }
        let marks = skip.isEmpty ? "" : " AND profile_id NOT IN (\(skip.map { _ in "?" }.joined(separator: ",")))"
        let skipArgs = skip.map { $0 as SQLConvertible }
        if (try? db.run("DELETE FROM history WHERE last_visit < ?\(marks)", [t.addingTimeInterval(-Double(days) * 86400)] + skipArgs)) != nil { removed += gone() }
        let big = ((try? db.query("SELECT profile_id FROM history GROUP BY profile_id HAVING COUNT(*) > ?", [rows])) ?? []).compactMap { $0.uuid("profile_id") }
        for pid in big where !skip.contains(pid) {
            let n = try? db.run("""
                DELETE FROM history WHERE profile_id=? AND id NOT IN
                  (SELECT id FROM history WHERE profile_id=? ORDER BY last_visit DESC, id DESC LIMIT ?)
                """, [pid, pid, rows])
            if n != nil { removed += gone() }
        }
        return removed
    }

    func loadCandidates() -> [String: Double] { app.database.json(AutomationSettingKey.cleanupCandidates) ?? [:] }

    private func saveCandidates(_ c: [String: Double]) { app.database.setJSON(AutomationSettingKey.cleanupCandidates, c) }

    /// Строка «Убрано лишнего…» для настроек; nil — ничего не убирали.
    var lastCleanupText: String? {
        guard let r: CleanupResult = app.database.json(AutomationSettingKey.cleanupLast), r.stores + r.keys > 0 else { return nil }
        let day = Date(timeIntervalSince1970: r.at).formatted(.dateTime.day().month(.abbreviated))
        return String(localized: "Убрано лишнего: данных удалённых профилей — \(r.stores), старых паролей — \(r.keys) · \(day)")
    }

    // MARK: - Сон вкладок

    /// Срок сна больше не выбирают: «15 минут» и «1 час» прошлых версий становятся 30 минутами.
    /// «Никогда» («0») остаётся выключенным — человек отключил сон сам.
    func normalizeSleepSetting() {
        guard let v = app.database.setting(Self.sleepKey), v != "0", v != String(Self.sleepMinutes) else { return }
        app.database.setSetting(Self.sleepKey, String(Self.sleepMinutes))
    }

    /// Сон фоновых вкладок выключен (в прошлых версиях выбрано «Никогда»).
    var sleepIsOff: Bool { app.database.setting(Self.sleepKey) == "0" }

    /// «Включить» в настройках.
    func turnSleepOn() {
        app.database.setSetting(Self.sleepKey, String(Self.sleepMinutes))
        objectWillChange.send()
    }

    /// Сколько вкладка должна простоять без дела, чтобы уснуть при нехватке памяти: 5 минут; «критически мало» — 1 минута.
    nonisolated static func pressureIdle(critical: Bool) -> TimeInterval { critical ? 60 : 5 * 60 }

    /// Мессенджер засыпает, только когда памяти критически мало и его не открывали столько времени: дальше его раз в
    /// четверть часа будит `SleepWatch`, число непрочитанного не теряется.
    nonisolated static let messengerIdle: TimeInterval = 3 * 3600

    /// То, что решает, можно ли усыпить вкладку при нехватке памяти (без самой вкладки — для проверки правила).
    struct TabFacts: Equatable {
        var selected = false
        var pinned = false
        var hibernated = false
        var lastActive: Date
        /// Окно вкладки участвует в работающем синхронизаторе.
        var inSync = false
        /// Профилю вкладки обслуживание запрещено (`automation.upkeep == false`).
        var upkeepOff = false
        /// Во вкладке веб-мессенджер (`MessengerPanel.isMessenger`) или сайт с уведомлениями: уснёт — сообщения придут
        /// с задержкой до четверти часа (`SleepWatch`), поэтому только в крайнем случае (`messengerIdle`).
        var messenger = false
    }

    /// Правило: фоновая, не закреплённая, не в синхронизаторе, давно без дела. Звук, звонок и недописанную форму
    /// отсекает сама вкладка (`hibernateIfIdle`). Пока идёт загрузка файла или сон выключен — никого не усыпляем.
    nonisolated static func shouldSleep(_ f: TabFacts, now: Date, critical: Bool, sleepOff: Bool, downloading: Bool) -> Bool {
        guard !sleepOff, !downloading else { return false }
        guard !f.selected, !f.pinned, !f.hibernated, !f.inSync, !f.upkeepOff, !f.messenger || critical else { return false }
        return now.timeIntervalSince(f.lastActive) >= (f.messenger ? messengerIdle : pressureIdle(critical: critical))
    }

    /// Что записано в журнал про сон по нехватке памяти: сколько вкладок выбрано.
    struct SleepShown: Codable, Equatable { var tabs: Int; var critical: Bool }

    /// Системе не хватает памяти: усыпить фоновые вкладки, которых давно не касались. Возвращает, сколько вкладок выбрано.
    @discardableResult
    func memoryPressure(critical: Bool) -> Int {
        let t = now()
        let off = sleepIsOff
        let downloading = app.downloads.items.contains { $0.state == .running }
        var count = 0
        for wc in app.windows.controllers {
            let inSync = wc.syncRole != .none
            let upkeepOff = wc.ref.profileID.flatMap { app.profiles.profile($0) }.map { !$0.automation.upkeep } ?? false
            let own = wc.ref.profileID.map(MessengerStore.ownHosts) ?? []
            for tab in wc.tabs {
                let facts = TabFacts(selected: wc.isShowing(tab), pinned: tab.pinned, hibernated: tab.isHibernated,
                                     lastActive: tab.lastActive, inSync: inSync, upkeepOff: upkeepOff,
                                     messenger: MessengerPanel.isMessenger(tab.url, ownHosts: own) || SiteNotifications.keepsAwake(tab))
                guard Self.shouldSleep(facts, now: t, critical: critical, sleepOff: off, downloading: downloading) else { continue }
                count += 1
                Task { await tab.hibernateIfIdle() }
            }
        }
        // Строка в журнале «сделано само»: «Вернуть» тут не бывает — вкладка просыпается по щелчку.
        if count > 0 {
            AutoActionLog(db: app.database.db).add(profileID: nil, kind: AutoActionKind.upkeepSleep, params: SleepShown(tabs: count, critical: critical),
                                                   undo: AutoWarmNoUndo(), at: t)
        }
        return count
    }
}
