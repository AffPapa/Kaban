// Профили в базе: чтение, создание, правка, архив, порядок. Удаление — `ProfileDeletion`.
import Foundation

@MainActor
final class ProfileStore {
    private let db: SQLiteDatabase
    private let database: AppDatabase
    var dbHandle: SQLiteDatabase { db }
    private(set) var profiles: [Profile] = [] { didSet { activeCountCache = nil } }
    private var activeCountCache: Int?
    /// Профили, которые прогреваются прямо сейчас (`warmStarted` … `warmEnded`).
    var warmingNow: Set<UUID> = []
    /// Журнал профилей: создан, открыт, сменён прокси, прогрет, сменён этап.
    let journal: ProfileJournal
    /// Этапы этой базы. У базы приложения они же — в `ProfileStages.book` (`publishesStages`).
    var stageBook = ProfileStageBook.builtin { didSet { if publishesStages { ProfileStages.book = stageBook } } }
    var publishesStages = false { didSet { if publishesStages { ProfileStages.book = stageBook } } }
    /// Сколько активных профилей (вместе с «Личным»). Число запоминается до следующего изменения профилей:
    /// пульт спрашивает его на каждую перерисовку, а перебор 5000 записей — это 2–3 мс каждый раз.
    var activeCount: Int {
        if let activeCountCache { return activeCountCache }
        let n = profiles.reduce(0) { $0 + ($1.state == .active ? 1 : 0) }
        activeCountCache = n
        return n
    }
    /// Растёт при любом изменении профилей, групп и тегов — по нему таблица понимает, что пора пересчитать строки.
    private(set) var version = 0
    /// Растёт, когда могли измениться группы, теги или связка «профиль → теги» (а не только строки профилей):
    /// по нему `ProfileListCache` понимает, что списки пора перечитать из базы.
    private(set) var listsVersion = 0
    var onChange: (() -> Void)?
    /// Ключ в `userInfo` рассылки «профили изменились»: `Set<UUID>` изменённых профилей. Ключа нет — могло измениться
    /// что угодно (группы, теги, все профили).
    nonisolated static let changedIDsKey = "ids"

    /// «Изменилось что угодно»: профили, группы, теги.
    func notifyChange() { listsVersion += 1; post(nil) }

    /// Изменились только строки этих профилей (группы и теги те же): списки групп и тегов не перечитываются,
    /// окна других профилей рассылку пропускают.
    func notifyProfiles(_ ids: [UUID]) { post(Set(ids)) }

    private func post(_ ids: Set<UUID>?) {
        version += 1
        onChange?()
        NotificationCenter.default.post(name: .kabanProfilesChanged, object: nil, userInfo: ids.map { [Self.changedIDsKey: $0] })
    }

    init(database: AppDatabase) {
        db = database.db
        self.database = database
        Self.addMissingColumns(db)
        journal = ProfileJournal(db: db)
        reload()
        // Прокси удалили: в базе proxy_id уже обнулён — обновить и профили в памяти, иначе следующее
        // сохранение профиля вернёт в базу «мёртвый» прокси.
        proxyObserver = NotificationCenter.default.addObserver(forName: .kabanProxyDeleted, object: nil, queue: nil) { [weak self] note in
            guard let proxyID = note.object as? UUID else { return }
            MainActor.assumeIsolated { self?.proxyDeleted(proxyID) }
        }
    }

    nonisolated(unsafe) private var proxyObserver: NSObjectProtocol?
    deinit { if let o = proxyObserver { NotificationCenter.default.removeObserver(o) } }

    private func proxyDeleted(_ proxyID: UUID) {
        var touched: [UUID] = []
        for i in profiles.indices where profiles[i].proxyID == proxyID {
            profiles[i].proxyID = nil
            touched.append(profiles[i].id)
        }
        journal.note(touched, .proxy)
        if !touched.isEmpty { notifyProfiles(touched) }
    }

    /// Новые столбцы таблицы profiles. Добавляются здесь, а не номером в Schema: так не спорят с миграциями других частей.
    static func addMissingColumns(_ db: SQLiteDatabase) {
        let have = Set(((try? db.query("PRAGMA table_info(profiles)")) ?? []).map { $0.string("name") })
        if !have.contains("pinned") { _ = try? db.run("ALTER TABLE profiles ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0") }
    }

    func reload() {
        // База не ответила — в памяти остаётся прежний список: пустой список вместо профилей выглядел бы как их пропажа.
        guard let rows = try? db.query("SELECT * FROM profiles ORDER BY sort_order, created_at") else {
            NSLog("Kaban: список профилей не прочитан, оставлен прежний")
            listUnread = true
            return
        }
        listUnread = false
        profiles = rows.compactMap(Self.decode)
        rebuildIndex()
        loadStages()
        adoptStages(profiles.lazy.map(\.status))
        dropStrayAuto()
        version += 1
        listsVersion += 1
    }

    /// Отметка «этап поставил Kaban» имеет смысл только на этапе «Прогрев»: сменила этап старая сборка — отметка лишняя.
    private func dropStrayAuto() {
        let stray = profiles.indices.filter { profiles[$0].stageAuto && stageBook.stage(profiles[$0].status)?.key != .warming }
        guard !stray.isEmpty else { return }
        try? db.transaction { for i in stray { try db.run("UPDATE profiles SET stage_auto=0 WHERE id=?", [profiles[i].id]) } }
        for i in stray { profiles[i].stageAuto = false }
    }

    /// id → номер в `profiles`: поиск профиля без перебора массива.
    private var indexByID: [UUID: Int] = [:]
    private func rebuildIndex() {
        indexByID = Dictionary(profiles.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    var active: [Profile] { profiles.filter { $0.state == .active } }
    /// Первый обычный профиль — без сбора списка: его спрашивают на каждое обновление строки адреса (PP3-4).
    var firstActive: Profile? { profiles.first { $0.state == .active } }
    var archived: [Profile] { profiles.filter { $0.state == .archived } }
    var pendingDeletion: [Profile] { profiles.filter { $0.state == .pendingDeletion } }

    func profile(_ id: UUID?) -> Profile? { id.flatMap { indexByID[$0] }.map { profiles[$0] } }
    /// Профиль есть, он не в архиве и не удаляется.
    func isActive(_ id: UUID?) -> Bool { profile(id)?.state == .active }

    /// Последнее чтение списка из базы не удалось (`reload`).
    private(set) var listUnread = false
    /// Временный профиль на случай непрочитанной базы: не записан, в списке его нет.
    private lazy var unreadStandIn = Profile(name: String(localized: "Личный"))

    /// Профиль «Личный» создаётся при первом запуске; хранилище — тоже по своему UUID,
    /// .default() не используется никогда (правило плана 4.3).
    @discardableResult
    func ensureDefault() -> Profile {
        if let p = firstActive { return p }
        // Список не прочитался (база занята или повреждена): профили человека на месте, просто не видны. Новый
        // «Личный» здесь стал бы вторым и забрал бы отметку личного профиля. Читаем ещё раз; не вышло — отдаём
        // временный профиль, которого в базе нет: окна с ним страниц не открывают.
        if listUnread { reload() }
        if listUnread { return unreadStandIn }
        if let p = firstActive { return p }
        var p = Profile(name: String(localized: "Личный"))
        p.color = .blue
        p.icon = "🐗"
        save(p)
        // «Личный» узнаётся по этой отметке, а не по имени и месту в списке (Р6 п. 4.3).
        if profile(database.personalProfileID) == nil { database.personalProfileID = p.id }
        return p
    }

    @discardableResult
    func create(name: String, color: ProfileColor = .blue, icon: String = "🐗") -> Profile {
        let p = draft(name: name, color: color, icon: icon)
        save(p)
        return p
    }

    /// Новый профиль, ещё не записанный в базу.
    func draft(name: String, color: ProfileColor = .blue, icon: String = "🐗") -> Profile {
        var p = Profile(name: name.isEmpty ? String(localized: "Новый профиль") : name)
        p.color = color
        p.icon = icon
        p.sortOrder = (profiles.map(\.sortOrder).max() ?? 0) + 1
        return p
    }

    /// Записать одну строку (без перечитывания таблицы). true — база приняла запись.
    @discardableResult
    private func write(_ p: Profile) -> Bool {
        let leak = (try? JSONEncoder().encode(p.leak)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return (try? db.run("""
            INSERT INTO profiles(id,store_uuid,name,color,icon,group_id,status,state,deletion_step,proxy_id,
              fingerprint_json,leak_json,start_url,note,shared_bookmarks,sort_order,created_at,last_opened_at,pinned,
              net_mode,auto_off,stage_auto)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET name=excluded.name,color=excluded.color,icon=excluded.icon,group_id=excluded.group_id,
              status=excluded.status,state=excluded.state,deletion_step=excluded.deletion_step,proxy_id=excluded.proxy_id,
              fingerprint_json=excluded.fingerprint_json,
              leak_json=excluded.leak_json,start_url=excluded.start_url,note=excluded.note,shared_bookmarks=excluded.shared_bookmarks,
              sort_order=excluded.sort_order,last_opened_at=excluded.last_opened_at,pinned=excluded.pinned,
              net_mode=excluded.net_mode,auto_off=excluded.auto_off,stage_auto=excluded.stage_auto
            """, [p.id, p.storeUUID, p.name, p.color.rawValue, p.icon, p.groupID?.uuidString, p.status, p.state.rawValue,
                  p.deletionStep, p.proxyID?.uuidString, p.fingerprintJSON, leak,
                  p.startURL, p.note, p.sharedBookmarks, p.sortOrder, p.createdAt, p.lastOpenedAt, p.pinned,
                  (p.proxyID != nil ? ProfileNetMode.proxy : p.netMode).rawValue, p.automation.offMask, p.stageAuto])) != nil
    }

    /// Даты — в том виде, в каком они вернутся из базы (секунды с 1970 в Double), чтобы профиль в памяти
    /// совпадал с перечитанным.
    private static func normalized(_ p: Profile) -> Profile {
        var p = p
        p.createdAt = Date(timeIntervalSince1970: p.createdAt.timeIntervalSince1970)
        p.lastOpenedAt = p.lastOpenedAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970) }
        if p.proxyID != nil { p.netMode = .proxy }   // как запишет база (см. write и триггеры схемы 4)
        p.name = oneLine(p.name)
        p.status = stageName(p.status)   // как в справочнике этапов: без переводов строк и пробелов по краям
        return p
    }

    /// Имя — одна строка без управляющих знаков и знаков, разворачивающих текст: в чужом файле ими можно
    /// подделать вид имени («Банк» вместо настоящего) или сломать строку списка.
    nonisolated static func oneLine(_ name: String) -> String {
        func bad(_ u: Unicode.Scalar) -> Bool {
            switch u.value {
            case 0..<0x20, 0x7F..<0xA0, 0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069: true
            default: false
            }
        }
        guard name.unicodeScalars.contains(where: bad) else { return name }
        var out = String.UnicodeScalarView()
        for u in name.unicodeScalars { out.append(bad(u) ? " " : u) }
        return String(out).split(separator: " ").joined(separator: " ")
    }

    /// Порядок как в `reload`: sort_order, затем created_at.
    private static func ordered(_ a: Profile, _ b: Profile) -> Bool {
        a.sortOrder != b.sortOrder ? a.sortOrder < b.sortOrder : a.createdAt < b.createdAt
    }

    /// Положить профили в массив в памяти (вместо перечитывания всей таблицы).
    private func applyInMemory(_ changed: [Profile]) {
        guard !changed.isEmpty else { return }
        var needsSort = false
        var gotProxy: Set<UUID> = []
        journal.compare(changed) { profile($0) }
        for p in changed {
            if let i = indexByID[p.id] {
                let old = profiles[i]
                profiles[i] = p
                if old.proxyID == nil, p.proxyID != nil { gotProxy.insert(p.id) }
                if old.sortOrder != p.sortOrder || old.createdAt != p.createdAt { needsSort = true }
            } else {
                // Новый профиль обычно идёт в конец (sort_order = max + 1) — тогда без сортировки.
                if let last = profiles.last, Self.ordered(p, last) { needsSort = true }
                indexByID[p.id] = profiles.count
                profiles.append(p)
            }
        }
        if needsSort {
            profiles.sort(by: Self.ordered)
            rebuildIndex()
        }
        mailProxyAssigned(gotProxy)
    }

    /// Профилям назначили прокси (был пуст — стал задан): у их почтовых ящиков снимается согласие «напрямую».
    /// Иначе после снятия прокси ящик молча снова пошёл бы с домашнего адреса. Все записи профилей идут через
    /// `applyInMemory` и `setColumn` — других мест назначения прокси нет.
    private func mailProxyAssigned(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        _ = try? mailBoxes().profilesGotProxy(ids)
    }

    /// Хранилище ящиков почты; в проверках подставляется своё.
    var mailBoxes: @MainActor () -> MailBoxStore = { MailStorage.shared.boxes }

    /// true — база приняла запись. false — профиль в памяти и в базе прежний: вызывающий не должен говорить «сохранено»
    /// и делать необратимое (удаление хранилища, паролей) по записи, которой нет.
    @discardableResult
    func save(_ p: Profile) -> Bool {
        var p = byHand(Self.normalized(p))
        adoptStages([p.status])
        // Автомат «Маскировка сама»: пояс и место «Авто»-профиля — под прокси; запись журнала — только после удачной записи.
        let fit = DeviceAutomat.beforeSave(old: profile(p.id), new: &p, db: db)
        let saved = write(p)
        if saved { applyInMemory([p]); DeviceAutomat.afterSave([fit].compactMap { $0 }, db: db) }
        notifyProfiles([p.id])
        return saved
    }

    /// false — профиля нет или база не приняла запись (см. `save`).
    @discardableResult
    func update(_ id: UUID, _ change: (inout Profile) -> Void) -> Bool {
        guard var p = profile(id) else { return false }
        change(&p)
        return save(p)
    }

    /// Сохранить пачку профилей: одна транзакция, одно уведомление. false — база не приняла запись: в памяти снова
    /// то, что в базе, а человеку об этом сказано (`massWriteFailed`).
    @discardableResult
    func saveMany(_ list: [Profile]) -> Bool {
        guard !list.isEmpty else { return true }
        var fits: [DeviceAutomat.Pending] = []
        let list: [Profile] = list.map {
            var p = byHand(Self.normalized($0))
            if let f = DeviceAutomat.beforeSave(old: profile(p.id), new: &p, db: db) { fits.append(f) }
            return p
        }
        adoptStages(list.lazy.map(\.status))
        var saved = true
        do {
            try db.transaction {
                for p in list where !write(p) { throw SQLError(message: "profiles: запись пачки не удалась") }
            }
            applyInMemory(list)
            DeviceAutomat.afterSave(fits, db: db)
        } catch {
            NSLog("Kaban: пачка профилей не сохранена: %@", String(describing: error))
            saved = false
        }
        if saved { notifyProfiles(list.map(\.id)) } else { massWriteFailed(list.count) }
        return saved
    }

    /// Сколько массовых записей база не приняла (для тестов).
    private(set) var failedWrites = 0
    /// Ключ в `userInfo` рассылки «массовая запись не удалась»: сколько профилей остались как были.
    nonisolated static let failedCountKey = "count"

    /// База не приняла массовую запись: в памяти снова то, что в базе, таблицы перечитывают всё, а человеку
    /// показывается «Не сохранилось: …» (плашку показывает пульт, `ProfilesModel.massWriteFailed`).
    func massWriteFailed(_ count: Int) {
        failedWrites += 1
        reload()
        notifyChange()
        NotificationCenter.default.post(name: .kabanProfilesWriteFailed, object: self, userInfo: [Self.failedCountKey: count])
    }

    /// Изменить много профилей разом: одна транзакция, одно уведомление (архив, статус, группа, прокси…).
    @discardableResult
    func update(ids: [UUID], _ change: (inout Profile) -> Void) -> Bool {
        var seen = Set<UUID>()
        let list: [Profile] = ids.compactMap { id in
            guard seen.insert(id).inserted, var p = profile(id) else { return nil }
            change(&p)
            return p
        }
        return saveMany(list)
    }

    /// Одно поле у многих профилей (архив, статус, группа, закрепление): один `UPDATE` на всех вместо записи всех полей каждой строки; в памяти меняется то же поле. Одна рассылка.
    /// false — база не приняла запись (см. `saveMany`).
    @discardableResult
    func setColumn(_ column: String, _ value: SQLConvertible?, ids: [UUID], _ change: (inout Profile) -> Void) -> Bool {
        var seen = Set<UUID>()
        let ids = ids.filter { indexByID[$0] != nil && seen.insert($0).inserted }
        guard !ids.isEmpty else { return true }
        do {
            try db.run("UPDATE profiles SET \(column)=? WHERE id IN (SELECT value FROM json_each(?))", [value?.sqlValue ?? .null, ids.sqlList])
            var before: [Profile] = [], after: [Profile] = []
            let logged = column == "proxy_id"   // смену этапа журналу сообщает `setStage`: переименование — не смена
            var gotProxy: Set<UUID> = []
            for id in ids {
                guard let i = indexByID[id] else { continue }
                if logged { before.append(profiles[i]) }
                let hadProxy = profiles[i].proxyID != nil
                change(&profiles[i])
                if !hadProxy, profiles[i].proxyID != nil { gotProxy.insert(id) }
                if logged { after.append(profiles[i]) }
            }
            mailProxyAssigned(gotProxy)
            if logged {
                let old = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                journal.compare(after) { old[$0] }
            }
        } catch {
            NSLog("Kaban: поле %@ у пачки профилей не записано: %@", column, String(describing: error))
            massWriteFailed(ids.count)
            return false
        }
        notifyProfiles(ids)
        return true
    }

    /// Группу удалили: в базе её профили уже без группы — то же в памяти.
    func clearGroupInMemory(_ group: UUID) {
        for i in profiles.indices where profiles[i].groupID == group { profiles[i].groupID = nil }
    }

    /// Сколько раз ставилась отметка: `version` она не меняет, а «Главной» нужно знать, что «Недавние» другие.
    private(set) var openedMarks = 0

    /// Отметка «последний запуск»: отдельный UPDATE без рассылки — открытие окна не перерисовывает пульт.
    func markOpened(_ id: UUID, at date: Date = Date()) {
        guard let i = indexByID[id] else { return }
        let d = Date(timeIntervalSince1970: date.timeIntervalSince1970)
        guard (try? db.run("UPDATE profiles SET last_opened_at=? WHERE id=?", [d, id])) != nil else { return }
        journal.opened(id, at: d, last: profiles[i].lastOpenedAt)
        profiles[i].lastOpenedAt = d
        openedMarks += 1
    }

    /// Окончательно убрать строку (после того как хранилище WebKit удалено).
    func purgeRow(_ id: UUID) { purgeRows([id]) }

    /// Окончательно убрать строки пачкой: одна транзакция, одно уведомление. false — база не приняла: строки остались
    /// (в памяти снова то, что в базе), удаление нужно повторить.
    @discardableResult
    func purgeRows(_ ids: [UUID]) -> Bool {
        guard !ids.isEmpty else { return true }
        var failed = false
        do {
            try db.transaction {
                for id in ids {
                    try db.run("DELETE FROM profiles WHERE id=?", [id])
                    try db.run("DELETE FROM tab_group_items WHERE group_id IN (SELECT id FROM tab_groups WHERE profile_id=?)", [id])
                    for table in ["history", "bookmarks", "bookmark_folders", "site_settings", "tab_groups", "logins", "messenger_panels", "robot_runs", "profile_tags", "warm_queue", "auto_actions", "profile_reminders", "profile_events"] {
                        try db.run("DELETE FROM \(table) WHERE profile_id=?", [id])
                    }
                    try db.run("DELETE FROM tabs WHERE window_id IN (SELECT id FROM windows WHERE profile_id=?)", [id])
                    try db.run("DELETE FROM windows WHERE profile_id=?", [id])
                }
            }
        } catch {
            NSLog("Kaban: строки профилей не удалены: %@", String(describing: error))
            failed = true
        }
        for id in ids { fingerprintCache[id] = nil }
        if !failed { for id in ids { _ = try? mailBoxes().profileRemoved(id) } }   // ящики остаются, привязка и согласие «напрямую» снимаются
        fingerprintRecent.removeAll { fingerprintCache[$0] == nil }
        journal.forget(ids)
        SplitMemory.prune()   // половины окон удалённых профилей
        // Строки убираются из памяти, а не перечитывается вся таблица: удаление сотни профилей по одному
        // перечитывало тысячу строк сто раз. Что база не приняла (сбой транзакции) — сверяем перечитыванием.
        if failed {
            reload()
        } else {
            let gone = Set(ids)
            profiles.removeAll { gone.contains($0.id) }
            rebuildIndex()
            ProfileSettingsCleanup.forget(ids)   // закреплённые сайты, правила ссылок, сайты мимо прокси
        }
        notifyChange()
        return !failed
    }

    // MARK: - Скрипт отпечатка (кэш на профиль)

    /// Готовый текст — около 90 КБ на профиль, поэтому в памяти лежат только недавние: то, что отличает профиль
    /// (настройки отпечатка, сотни байт), хранится в самом профиле, а текст собирается заново одним сложением строк.
    private var fingerprintCache: [UUID: (json: String, script: String?)] = [:]
    /// Профили из `fingerprintCache`, от давнего к свежему.
    private var fingerprintRecent: [UUID] = []
    /// Сколько готовых скриптов держать: хватает вкладкам и окнам, с которыми работают прямо сейчас.
    static let fingerprintCacheLimit = 16
    /// Сколько скриптов лежит в памяти (для тестов).
    var fingerprintCacheCount: Int { fingerprintCache.count }

    /// Готовый скрипт отпечатка профиля. Для недавних профилей берётся из памяти, пока отпечаток тот же.
    func fingerprintScript(for p: Profile) -> String? {
        if let c = fingerprintCache[p.id], c.json == p.fingerprintJSON {
            if fingerprintRecent.last != p.id { touchFingerprint(p.id) }
            return c.script
        }
        let script = FingerprintConfig.decode(p.fingerprintJSON).flatMap { FingerprintScript.source($0) }
        fingerprintCache[p.id] = (p.fingerprintJSON, script)
        touchFingerprint(p.id)
        while fingerprintRecent.count > Self.fingerprintCacheLimit { fingerprintCache[fingerprintRecent.removeFirst()] = nil }
        return script
    }

    private func touchFingerprint(_ id: UUID) {
        fingerprintRecent.removeAll { $0 == id }
        fingerprintRecent.append(id)
    }

    /// Настройки утечек почти у всех профилей записаны одним и тем же текстом — разбираем каждый текст один раз.
    private static var leaks: [String: LeakSettings] = [:]
    private static func leak(from json: String) -> LeakSettings {
        if let known = leaks[json] { return known }
        let value = (try? JSONDecoder().decode(LeakSettings.self, from: Data(json.utf8))) ?? LeakSettings()
        if leaks.count >= 200 { leaks = [:] }
        leaks[json] = value
        return value
    }

    static func decode(_ r: SQLRow) -> Profile? {
        guard let id = r.uuid("id"), let store = r.uuid("store_uuid") else { return nil }
        var p = Profile(name: r.string("name"), id: id, storeUUID: store)
        p.color = ProfileColor(rawValue: r.string("color")) ?? .blue
        p.icon = r.string("icon")
        p.groupID = r.uuid("group_id")
        p.status = r.string("status")
        p.stageAuto = r.bool("stage_auto")
        p.state = ProfileState(rawValue: r.string("state")) ?? .active
        p.deletionStep = r.int("deletion_step")
        p.proxyID = r.uuid("proxy_id")
        p.fingerprintJSON = r.string("fingerprint_json")
        p.leak = leak(from: r.string("leak_json"))
        p.startURL = r.string("start_url")
        p.note = r.string("note")
        p.sharedBookmarks = r.bool("shared_bookmarks")
        p.sortOrder = r.int("sort_order")
        p.createdAt = r.date("created_at") ?? Date()
        p.lastOpenedAt = r.date("last_opened_at")
        p.pinned = r.bool("pinned")
        p.automation = ProfileAutomation(offMask: r.int("auto_off"))
        // После proxyID: у профиля с прокси режим всегда «только через прокси», что бы ни стояло в строке.
        // Незнакомое значение — закрыто, а не «напрямую».
        if p.proxyID == nil { p.netMode = ProfileNetMode(rawValue: r.string("net_mode")) ?? .proxy }
        return p
    }
}

extension Notification.Name {
    static let kabanProfilesChanged = Notification.Name("kaban.profiles.changed")
    /// Массовая запись профилей сорвалась; object — хранилище, в `userInfo` — сколько профилей (`ProfileStore.failedCountKey`).
    static let kabanProfilesWriteFailed = Notification.Name("kaban.profiles.writeFailed")
    static let kabanProxiesChanged = Notification.Name("kaban.proxies.changed")
    /// Прокси удалён; object — его UUID.
    static let kabanProxyDeleted = Notification.Name("kaban.proxy.deleted")
    static let kabanWindowsChanged = Notification.Name("kaban.windows.changed")
}
