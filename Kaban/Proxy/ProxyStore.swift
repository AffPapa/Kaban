// Прокси в базе: список, правка, итог проверки; пароли — в Связке ключей.
import Foundation

struct ProxyRecord: Identifiable, Equatable, Sendable {
    var id = UUID()
    var label = ""
    var project = ""
    var proto: ProxyProtocol = .http
    var host = ""
    var port = 8080
    var username = ""
    var hasPassword = false
    var changeIPURL = ""
    var lastIP = ""
    var lastCountry = ""
    var lastCountryCode = ""
    var lastCity = ""
    var lastTimezone = ""
    var lastLat: Double?
    var lastLon: Double?
    var lastLatencyMs: Int?
    var lastStatus = "unchecked"   // unchecked | ok | fail

    /// Подключение сменили: всё, что узнала последняя проверка, — о прежнем сервере.
    mutating func forgetCheck() {
        lastStatus = "unchecked"; lastError = ""
        lastIP = ""; lastCountry = ""; lastCountryCode = ""; lastCity = ""; lastTimezone = ""
        lastLat = nil; lastLon = nil; lastLatencyMs = nil; lastCheckedAt = nil
    }
    var lastError = ""
    var lastCheckedAt: Date?
    var sortOrder = 0
    var createdAt = Date()

    var display: String { label.isEmpty ? "\(openHost):\(port)" : label }
    /// Адрес для всего, что видно и уходит наружу без пароля: названия в списках, «Скопировать строку», отчёт
    /// поставщику, список в файл. В поле адреса могла попасть целая строка подключения с логином и паролем
    /// (вставили не туда) — наружу идёт только сам адрес; не разобрать — слово вместо содержимого поля.
    var openHost: String {
        let h = host.trimmingCharacters(in: .whitespaces)
        if ProxyParser.isBareHost(h) { return h }
        return ProxyParser.pastedLine(host: h, port: port, proto: proto)?.host ?? String(localized: "адрес скрыт")
    }
    var flag: String {
        guard lastCountryCode.count == 2 else { return "🌐" }
        return lastCountryCode.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }.map(String.init).joined()
    }
}

@MainActor
final class ProxyStore {
    private let db: SQLiteDatabase
    let secrets: SecretStore
    private(set) var proxies: [ProxyRecord] = [] { didSet { version &+= 1 } }
    /// Растёт при любом изменении списка прокси (добавили, убрали, записали итог проверки): по нему готовые расчёты
    /// (светофор профилей, счётчики списков) понимают, что пора пересчитать.
    private(set) var version = 0
    /// Прокси последних пачек, которые записались без пароля: Связка ключей его не приняла (`takeRefusedPasswords`).
    private(set) var refusedPasswords = 0
    /// «Номер прокси → место в списке»: поиск не перебирает весь список. Пересобирается, когда список сменил порядок
    /// или потерял записи; правка записи на месте и новая запись в конце справочник не портят (`keepingIndex`).
    private var indexByID: [UUID: Int] = [:]
    private var indexedVersion = -1
    /// Сколько раз справочник пересобирался (для тестов).
    private(set) var indexRebuilds = 0
    var onChange: (() -> Void)?
    func notifyChange() { onChange?(); NotificationCenter.default.post(name: .kabanProxiesChanged, object: nil) }

    /// Номер итога проверки, рассылка о котором идёт прямо сейчас; nil — рассылка о другом (прокси добавили, убрали,
    /// поправили). Наблюдатели главной очереди получают рассылку внутри `post`, поэтому значение живёт только на её
    /// время. По нему пульт узнаёт итоги проверки и принимает их пачкой (`CheckResultBatch`).
    private(set) static var postingResult: Int?
    private static var resultSerial = 0

    /// Последние итоги проверки: на каком номере `version` у какого прокси сменилось состояние. По журналу готовые
    /// расчёты (светофор профилей) пересчитывают только профили этих прокси, а не всех (`checkedOnly`).
    private var resultLog: [(version: Int, id: UUID)] = []
    static let resultLogLimit = 256

    /// Прокси, у которых с номера `since` менялось только состояние (итоги проверки). nil — было и другое (прокси
    /// добавили, убрали, поправили) или журнал так далеко не помнит: тогда считать всё заново.
    func checkedOnly(since: Int) -> Set<UUID>? {
        if since == version { return [] }
        let n = version &- since
        guard n > 0, n <= resultLog.count else { return nil }
        let tail = resultLog.suffix(n)
        // Номера в журнале растут; первый и последний на своих местах — значит, между ними нет чужих правок.
        guard tail.first?.version == since &+ 1, tail.last?.version == version else { return nil }
        return Set(tail.map(\.id))
    }

    init(database: AppDatabase, secrets: SecretStore) {
        db = database.db
        self.secrets = secrets
        reload()
    }

    func reload() {
        // База не ответила — прежний список остаётся: записи прокси не «пропадают» у профилей до перезапуска.
        guard let rows = try? db.query("SELECT * FROM proxies ORDER BY sort_order, created_at") else {
            NSLog("Kaban: список прокси не прочитан, оставлен прежний")
            return
        }
        proxies = rows.compactMap(Self.decode)
    }

    func proxy(_ id: UUID?) -> ProxyRecord? { id.flatMap(index).map { proxies[$0] } }

    private func index(of id: UUID) -> Int? {
        if let i = indexByID[id], i < proxies.count, proxies[i].id == id { return i }
        guard indexedVersion != version else { return nil }   // справочник свежий — такого прокси нет
        indexByID = Dictionary(proxies.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        indexedVersion = version
        indexRebuilds += 1
        return indexByID[id]
    }

    /// Правка списка, после которой свежий справочник остаётся верным.
    private func keepingIndex(_ change: () -> Void) {
        let fresh = indexedVersion == version
        change()
        if fresh { indexedVersion = version }
    }

    /// Идущие проверки: вторая проверка того же прокси ждёт первую, а не пишет результат поверх.
    var checking: [UUID: Task<ProxyRecord?, Never>] = [:]
    /// Прокси, последнюю проверку которых сняли («Остановить»), а не довели до ответа. Новая проверка отметку снимает.
    private(set) var stoppedChecks: Set<UUID> = []
    func noteCheck(_ id: UUID, stopped: Bool) { if stopped { stoppedChecks.insert(id) } else { stoppedChecks.remove(id) } }
    /// Чем проверять (в тестах подменяется медленной или поддельной проверкой).
    /// Прокси сюда приходит всегда (`runCheck` без записи прокси проверку не зовёт); `nil` — ошибка, а не «проверить напрямую».
    var checker: @Sendable (ProxyEndpoint?) async throws -> ProxyCheckResult = { proxy in
        guard let proxy else { throw ProxyCheckError.noProxy }
        return try await ProxyChecker.check(proxy)
    }

    /// Состояние пароля прокси: «не задан» и «задан, но Связка ключей не отдала» — разные беды с разными советами.
    enum PasswordState: Equatable { case none, ok(String), missing }

    func passwordState(_ r: ProxyRecord) -> PasswordState {
        guard r.hasPassword else { return .none }
        // Повторные чтения не ходят в Связку: пароли прокси KeychainSecretStore держит в памяти.
        guard let pw = secrets.get(Self.secretKey(r.id)), !pw.isEmpty else { return .missing }
        return .ok(pw)
    }

    func endpoint(_ id: UUID?) -> ProxyEndpoint? {
        guard let r = proxy(id) else { return nil }
        var ep = ProxyEndpoint(proto: r.proto, host: r.host, port: r.port, username: r.username)
        ep.proxyID = r.id
        switch passwordState(r) {
        case .none: break
        case .ok(let pw): ep.password = pw
        case .missing: ep.passwordMissing = true
        }
        return ep
    }

    /// Уже сохранённый прокси из этой строки (правило — `ProxyMatcher`). Для списка строк — сразу `ProxyMatcher(store)`.
    func existing(_ parsed: ProxyParser.Parsed) -> ProxyRecord? {
        ProxyMatcher(self, port: parsed.port).find(parsed)
    }

    @discardableResult
    func add(_ parsed: ProxyParser.Parsed, label: String = "", project: String = "") -> ProxyRecord {
        var r = ProxyRecord()
        r.label = label
        r.project = project
        r.proto = parsed.proto
        r.host = parsed.host
        r.port = parsed.port
        r.username = parsed.username
        r.changeIPURL = parsed.changeIPURL
        r.sortOrder = (proxies.map(\.sortOrder).max() ?? 0) + 1
        save(r, password: parsed.password)
        if parsed.autoType, proxy(r.id) != nil { ProxyAutoType.mark([r.id]) }
        // База запись не приняла — прокси нет: проверять нечего. Кто назначает прокси профилю, спрашивает `added`.
        guard let saved = proxy(r.id) else { return r }
        ProxyGate.shared.proxiesAdded([r.id], in: self)   // новый прокси проверяется сам
        return saved
    }

    /// То же, но честно: nil — прокси не сохранился (база запись не приняла), назначать и показывать нечего.
    func added(_ parsed: ProxyParser.Parsed, label: String = "", project: String = "") -> ProxyRecord? {
        proxy(add(parsed, label: label, project: project).id)
    }

    /// Сохранить прокси. Пароль (если передан) пишется в Связку ключей; не записался — признак «пароль есть»
    /// не меняется (старый пароль остаётся на месте), а правка, которая вместе с паролем меняла адрес, порт, тип
    /// или логин, не записывается вовсе. false — что-то не сохранилось.
    @discardableResult
    func save(_ r: ProxyRecord, password: String? = nil) -> Bool { save([(r, password)]) }

    /// Пачка — одной транзакцией и одним уведомлением.
    @discardableResult
    func save(_ items: [(record: ProxyRecord, password: String?)]) -> Bool {
        var ok = true
        // Пароли, какими они были: общая запись может сорваться уже после того, как новые ушли в Связку ключей.
        // Прежний не прочитался — не трогаем: «нет» и «не ответила» разные.
        var before: [(key: String, old: String?)] = []
        for i in items where i.password != nil {
            let key = Self.secretKey(i.record.id)
            switch proxy(i.record.id) == nil ? SecretLookup.missing : secrets.lookup(key) {
            case .value(let old): before.append((key, old))
            case .missing: before.append((key, nil))
            case .unavailable where secrets.isLeftUnread(key): before.append((key, nil))
            case .unavailable: return false
            }
        }
        var touched = Set<String>()
        do {
            try db.transaction {
                for i in items {
                    if !write(i.record, password: i.password, didWrite: { touched.insert($0) }) { ok = false }
                }
            }
        } catch {
            ok = false
            for entry in before where touched.contains(entry.key) { secrets.set(entry.key, entry.old) }   // строки в базу не попали — и пароли прежние
            reload()   // в памяти должно быть то же, что в базе
        }
        notifyChange()
        return ok
    }

    private func write(_ r: ProxyRecord, password: String?, didWrite: (String) -> Void = { _ in }) -> Bool {
        var r = r
        var ok = true
        let secret = Self.secretKey(r.id)
        let known = proxy(r.id)
        // В пачке один прокси может встретиться повторно. Для отказа отдельной строки
        // нужен пароль перед этой строкой, для отказа всей пачки — перед транзакцией.
        let before: String?
        switch password == nil || known == nil ? SecretLookup.missing : secrets.lookup(secret) {
        case .value(let old): before = old
        case .missing: before = nil
        case .unavailable where secrets.isLeftUnread(secret): before = nil
        case .unavailable: return false
        }
        var changed = false
        if let password {
            if secrets.set(secret, password.isEmpty ? nil : password) {
                didWrite(secret)
                r.hasPassword = !password.isEmpty
                changed = true
            } else {
                ok = false
                r.hasPassword = known?.hasPassword ?? false
                // Новый пароль не записался, а подключение меняется: в Связке остался прежний пароль, и с новым адресом
                // или логином он ушёл бы чужому серверу. Такая правка не записывается целиком — прокси остаётся прежним.
                if let known, known.host != r.host || known.port != r.port || known.proto != r.proto || known.username != r.username { return false }
            }
        }
        let wrote = (try? db.run("""
            INSERT INTO proxies(id,label,project,protocol,host,port,username,has_password,change_ip_url,last_ip,last_country,last_country_code,
              last_city,last_timezone,last_lat,last_lon,last_latency_ms,last_status,last_error,last_checked_at,sort_order,created_at)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET label=excluded.label,project=excluded.project,protocol=excluded.protocol,host=excluded.host,
              port=excluded.port,username=excluded.username,has_password=excluded.has_password,change_ip_url=excluded.change_ip_url,
              last_ip=excluded.last_ip,last_country=excluded.last_country,last_country_code=excluded.last_country_code,last_city=excluded.last_city,
              last_timezone=excluded.last_timezone,last_lat=excluded.last_lat,last_lon=excluded.last_lon,last_latency_ms=excluded.last_latency_ms,
              last_status=excluded.last_status,last_error=excluded.last_error,last_checked_at=excluded.last_checked_at,sort_order=excluded.sort_order
            """, [r.id, r.label, r.project, r.proto.rawValue, r.host, r.port, r.username, r.hasPassword, r.changeIPURL, r.lastIP,
                  r.lastCountry, r.lastCountryCode, r.lastCity, r.lastTimezone, r.lastLat, r.lastLon, r.lastLatencyMs.map(Int64.init),
                  r.lastStatus, r.lastError, r.lastCheckedAt, r.sortOrder, r.createdAt])) != nil
        if wrote { upsertInMemory(Self.normalized(r)) } else if changed {
            secrets.set(secret, before)
        }
        return ok && wrote
    }

    /// Даты — как они вернутся из базы, чтобы запись в памяти совпадала с перечитанной.
    private static func normalized(_ r: ProxyRecord) -> ProxyRecord {
        var r = r
        r.createdAt = Date(timeIntervalSince1970: r.createdAt.timeIntervalSince1970)
        r.lastCheckedAt = r.lastCheckedAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970) }
        return r
    }

    /// Заменить или добавить запись в памяти вместо перечитывания таблицы.
    private func upsertInMemory(_ r: ProxyRecord) {
        let ordered: (ProxyRecord, ProxyRecord) -> Bool = { a, b in a.sortOrder != b.sortOrder ? a.sortOrder < b.sortOrder : a.createdAt < b.createdAt }
        if let i = index(of: r.id) {
            let old = proxies[i]
            keepingIndex { proxies[i] = r }
            if old.sortOrder != r.sortOrder || old.createdAt != r.createdAt { proxies.sort(by: ordered) }
        } else {
            let needsSort = proxies.last.map { ordered(r, $0) } ?? false
            keepingIndex {
                indexByID[r.id] = proxies.count
                proxies.append(r)
            }
            if needsSort { proxies.sort(by: ordered) }
        }
    }

    /// Результат проверки: `change` меняет только поля состояния (last_*) — остальное в базу не пишется.
    /// Прокси уже удалён — ничего не пишем (не «воскрешаем»). Возвращает обновлённую запись.
    @discardableResult
    func applyCheckResult(_ id: UUID, _ change: (inout ProxyRecord) -> Void) -> ProxyRecord? {
        guard let i = index(of: id) else { return nil }
        var r = proxies[i]
        change(&r)
        r = Self.normalized(r)
        let wrote = (try? db.run("""
            UPDATE proxies SET last_ip=?,last_country=?,last_country_code=?,last_city=?,last_timezone=?,last_lat=?,last_lon=?,
              last_latency_ms=?,last_status=?,last_error=?,last_checked_at=? WHERE id=?
            """, [r.lastIP, r.lastCountry, r.lastCountryCode, r.lastCity, r.lastTimezone, r.lastLat, r.lastLon,
                  r.lastLatencyMs.map(Int64.init), r.lastStatus, r.lastError, r.lastCheckedAt, id])) != nil
        guard wrote else { return nil }
        let before = version
        keepingIndex { proxies[i] = r }
        if version == before &+ 1 {
            resultLog.append((version, id))
            if resultLog.count > Self.resultLogLimit { resultLog.removeFirst(resultLog.count - Self.resultLogLimit) }
        }
        // Итог уже в базе и в памяти; рассылка помечена «итог проверки» — от этого зависит только перерисовка пульта.
        let outer = Self.postingResult
        Self.resultSerial &+= 1
        Self.postingResult = Self.resultSerial
        defer { Self.postingResult = outer }
        notifyChange()
        return r
    }

    private static func autoKey(_ p: ProxyParser.Parsed) -> String { "\(p.host)|\(p.port)|\(p.username)" }
    private static func autoKey(_ r: ProxyRecord) -> String { "\(r.host)|\(r.port)|\(r.username)" }

    /// Проверка сама нашла тип прокси (`ProxyAutoType`): меняется только он. Итог проверки следом пишет `recordCheck`.
    func setDetectedType(_ id: UUID, _ proto: ProxyProtocol) -> Bool {
        guard let i = index(of: id), (try? db.run("UPDATE proxies SET protocol=? WHERE id=?", [proto.rawValue, id])) != nil else { return false }
        keepingIndex { proxies[i].proto = proto }
        return true
    }

    /// Удалить прокси. Профили, у которых он стоял, НЕ становятся «прямыми»: прокси у них снимается, а режим
    /// «только через прокси» остаётся (`Profile.netMode`). Такой профиль не открывает страницы, не прогревается и не
    /// грузит значки, пока человек не назначит другой прокси или сам не выберет «Без прокси».
    func delete(_ id: UUID) { delete([id]) }

    /// Пачка — одной транзакцией. База не приняла — всё остаётся как было, пароли тоже. false — не удалено.
    @discardableResult
    func delete(_ ids: [UUID]) -> Bool {
        let gone = Set(ids)
        guard !gone.isEmpty else { return true }
        do {
            try db.transaction {
                try db.run("DELETE FROM proxies WHERE id IN (SELECT value FROM json_each(?))", [ids.sqlList])
                try db.run("UPDATE profiles SET proxy_id=NULL WHERE proxy_id IN (SELECT value FROM json_each(?))", [ids.sqlList])   // net_mode остаётся 'proxy'
            }
        } catch {
            NSLog("Kaban: прокси не удалены: %@", String(describing: error))
            return false
        }
        let app = BrowserApp.shared
        let isMain = self === app.proxies
        // Снимаем прокси через хранилище профилей: так событие «прокси сняли» видит автомат устройства
        // (пояс и место чужой страны не остаются у профиля без прокси).
        var affected: [UUID: [UUID]] = [:]
        if isMain { for p in app.profiles.profiles { if let px = p.proxyID, gone.contains(px) { affected[px, default: []].append(p.id) } } }
        if !affected.isEmpty { app.profiles.update(ids: affected.values.flatMap { $0 }) { $0.proxyID = nil } }
        proxies.removeAll { gone.contains($0.id) }
        cancelChecks(gone)   // идущая проверка удалённого прокси обрывается: её итог писать некуда
        ProxyAutoType.forget(gone)
        sweepSecretLeftovers()
        for id in gone {
            // Связка ключей отказала — пароль удалённого прокси в ней остался: запомнить имя записи и удалить позже.
            if !secrets.set(Self.secretKey(id), nil) { secretLeftovers.append(Self.secretKey(id)) }
            if isMain { ProxyNotes.forget([id]) }
            NotificationCenter.default.post(name: .kabanProxyDeleted, object: id)
        }
        notifyChange()
        if isMain { for id in gone { ProxyGate.shared.proxyDeleted(id, profiles: affected[id] ?? []) } }
        return true
    }

    private static func secretKey(_ id: UUID) -> String { "proxy.\(id.uuidString)" }

    /// Где лежит список «пароль удалённого прокси остался в Связке ключей» (имена записей, не пароли).
    /// Проверки ставят своё имя, чтобы не трогать список настоящего хранилища.
    var leftoversKey = ProxyStore.mainLeftoversKey
    static let mainLeftoversKey = "kaban.proxy.secretLeftovers"
    private(set) var secretLeftovers: [String] {
        get { UserDefaults.standard.stringArray(forKey: leftoversKey) ?? [] }
        set { if newValue.isEmpty { UserDefaults.standard.removeObject(forKey: leftoversKey) } else { UserDefaults.standard.set(Array(newValue.suffix(500)), forKey: leftoversKey) } }
    }

    /// Ещё раз удалить из Связки ключей пароли прокси, которых уже нет (запуск и каждое удаление). Прокси с таким
    /// номером снова в списке (вернули «Вернуть») — запись не трогаем.
    func sweepSecretLeftovers() {
        // Чужое хранилище (в проверках) с общим списком не работает: его «Связка» — не та, где остался пароль.
        guard self === BrowserApp.shared.proxies || leftoversKey != Self.mainLeftoversKey else { return }
        let waiting = secretLeftovers
        guard !waiting.isEmpty else { return }
        let alive = Set(proxies.map { Self.secretKey($0.id) })
        let still = waiting.filter { !alive.contains($0) && !secrets.set($0, nil) }
        if still.count != waiting.count { secretLeftovers = still }
    }

    func usage(_ id: UUID) -> Int {
        Int((try? db.scalar("SELECT COUNT(*) FROM profiles WHERE proxy_id=? AND state<>'pendingDeletion'", [id.uuidString]).int) ?? 0)
    }

    /// Прокси никому не нужен: ни профилям, ни рабочим чатам, ни частному окну, оставшемуся на нём после смены
    /// прокси у своего профиля (`ProxyUsage.privateHolds`).
    func isFree(_ id: UUID) -> Bool {
        usage(id) == 0 && WorkChatStore.shared.usage(proxy: id) == 0 && (self !== BrowserApp.shared.proxies || ProxyUsage.privateHolds()[id] == nil)
    }

    static func decode(_ r: SQLRow) -> ProxyRecord? {
        guard let id = r.uuid("id") else { return nil }
        var p = ProxyRecord(id: id)
        p.label = r.string("label"); p.project = r.string("project")
        p.proto = ProxyProtocol(rawValue: r.string("protocol")) ?? .http
        p.host = r.string("host"); p.port = r.int("port"); p.username = r.string("username")
        p.hasPassword = r.bool("has_password"); p.changeIPURL = r.string("change_ip_url")
        p.lastIP = r.string("last_ip"); p.lastCountry = r.string("last_country"); p.lastCountryCode = r.string("last_country_code")
        p.lastCity = r.string("last_city"); p.lastTimezone = r.string("last_timezone")
        p.lastLat = r["last_lat"].double; p.lastLon = r["last_lon"].double
        p.lastLatencyMs = r["last_latency_ms"].int.map(Int.init)
        p.lastStatus = r.string("last_status"); p.lastError = r.string("last_error")
        p.lastCheckedAt = r.date("last_checked_at"); p.sortOrder = r.int("sort_order")
        p.createdAt = r.date("created_at") ?? Date()
        return p
    }
}

extension ProxyRecord {
    /// Страна на языке интерфейса (по коду страны), иначе — как прислала проверка.
    var countryName: String {
        guard !lastCountryCode.isEmpty, let n = Locale.current.localizedString(forRegionCode: lastCountryCode) else { return lastCountry }
        return Self.shortCountry[Locale.current.language.languageCode?.identifier ?? ""]?[lastCountryCode.uppercased()] ?? n
    }

    /// Короткие общепринятые названия вместо длинных официальных («Соединенные Штаты Америки» → «США»).
    static let shortCountry: [String: [String: String]] = [
        "ru": ["US": "США", "AE": "ОАЭ", "GB": "Великобритания", "KR": "Южная Корея", "CZ": "Чехия", "MD": "Молдова"],
        "en": ["US": "USA", "AE": "UAE", "GB": "UK"],
    ]
}

extension ProxyRecord {
    // Задержка (latencyText) — в ProxyTexts.swift.

    /// Ключи сортировки таблицы.
    var latencySortKey: Int { lastLatencyMs ?? Int.max }
    var statusRank: Int { lastStatus == "ok" ? 0 : lastStatus == "fail" ? 2 : 1 }

    /// «Проверен 5 мин назад» или «Ещё не проверен».
    var checkedText: String {
        guard let d = lastCheckedAt else { return String(localized: "Ещё не проверен") }
        let rel = RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date())
        return String(localized: "Проверен \(rel)")
    }

    /// Ключ повтора: адрес, порт, логин и пароль. Пароль важен: поставщики (IPRoyal и др.) прячут в нём сессию, и
    /// строки, которые отличаются только паролем, дают разные адреса — склеивать их нельзя. Типа в ключе нет: его
    /// сверяет `ProxyMatcher`.
    static func dedupeKey(host: String, port: Int, username: String, password: String) -> String {
        "\(host.lowercased()):\(port):\(username):\(password)"
    }
    static func dedupeKey(_ p: ProxyParser.Parsed) -> String {
        dedupeKey(host: p.host, port: p.port, username: p.username, password: p.password)
    }
}

/// Какой сохранённый прокси подходит строке — одно правило для вставки, таблиц, списков аккаунтов и пачки профилей:
/// те же адрес, порт, логин и пароль. Тип сверяется, только когда он в строке написан: `socks5://…` не получит
/// сохранённый HTTP, а строка без типа не заведёт двойника.
struct ProxyMatcher {
    private var byKey: [String: [ProxyRecord]] = [:]

    init() {}
    @MainActor init(_ store: ProxyStore, port: Int? = nil) {
        for r in store.proxies where port == nil || r.port == port { add(r, key: store.dedupeKey(r)) }
    }

    private mutating func add(_ r: ProxyRecord, key: String) { byKey[key, default: []].append(r) }

    func find(_ p: ProxyParser.Parsed) -> ProxyRecord? {
        guard let same = byKey[ProxyRecord.dedupeKey(p)] else { return nil }
        return same.first { $0.proto == p.proto } ?? (p.typeGuessed ? same.first : nil)
    }

    /// Строки, которых ещё нет: ни среди сохранённых, ни выше в самом списке. Порядок прежний.
    func fresh(_ parsed: [ProxyParser.Parsed]) -> [ProxyParser.Parsed] {
        var seen = self
        var new = IndexSet()
        // Сначала строки с типом: «адрес» и «socks5://адрес» в одном списке — это один прокси, а не два.
        for guessed in [false, true] {
            for (i, p) in parsed.enumerated() where p.typeGuessed == guessed && seen.find(p) == nil {
                var r = ProxyRecord()
                r.proto = p.proto
                seen.add(r, key: ProxyRecord.dedupeKey(p))
                new.insert(i)
            }
        }
        return new.map { parsed[$0] }
    }
}

extension ProxyStore {
    /// Ключ повтора сохранённого прокси (пароль — из Связки ключей, через кэш).
    func dedupeKey(_ r: ProxyRecord) -> String {
        // Пароль — сразу по записи, без поиска её в списке: на тысячах прокси поиск на каждую запись давал заметную паузу.
        var password = ""
        if case .ok(let pw) = passwordState(r) { password = pw }
        return ProxyRecord.dedupeKey(host: r.host, port: r.port, username: r.username, password: password)
    }

    /// Вставка пачкой: что новое, а что уже есть (в списке или повтор внутри самой вставки).
    func dedupe(_ parsed: [ProxyParser.Parsed]) -> (fresh: [ProxyParser.Parsed], dupes: Int) {
        let fresh = ProxyMatcher(self).fresh(parsed)
        return (fresh, parsed.count - fresh.count)
    }

    static let labelNumberLimit = 1_000_000_000
    /// Названия для пачки с приставкой: «DE 1», «DE 2»… — продолжая уже занятые номера.
    func labels(prefix raw: String, count: Int) -> [String] {
        let prefix = raw.trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty, count > 0 else { return Array(repeating: "", count: count) }
        let used = proxies.compactMap { r -> Int? in
            guard r.label.hasPrefix(prefix + " ") else { return nil }
            // Номер у самого края чисел («DE 9223372036854775807») продолжать нельзя: сложение уронило бы программу.
            return Int(r.label.dropFirst(prefix.count + 1)).flatMap { (0...Self.labelNumberLimit).contains($0) ? $0 : nil }
        }.max() ?? 0
        return (1...count).map { "\(prefix) \(used + $0)" }
    }

    /// Добавить пачку: без повторов, с приставкой названия. Возвращает новые записи и число пропущенных повторов.
    @discardableResult
    func addBatch(_ parsed: [ProxyParser.Parsed], prefix: String = "", project: String = "") -> (added: [ProxyRecord], dupes: Int) {
        let (fresh, dupes) = dedupe(parsed)
        let names = labels(prefix: prefix, count: fresh.count)
        guard !fresh.isEmpty else { return ([], dupes) }
        // Пачка — одной транзакцией и одним уведомлением (вставка тысячи строк не перерисовывает список тысячу раз).
        let added = insert(Array(zip(fresh, names)), project: project)
        notifyChange()
        ProxyGate.shared.proxiesAdded(added.map(\.id), in: self)   // новые прокси проверяются сами, не больше 5 сразу
        return (added, dupes)
    }

    /// Сколько прокси осталось без пароля с прошлого вопроса. Спросивший показывает это человеку, счёт начинается заново.
    func takeRefusedPasswords() -> Int {
        defer { refusedPasswords = 0 }
        return refusedPasswords
    }

    /// Что сказать человеку после добавления пачки: сколько добавлено, повторов, не записалось и осталось без пароля.
    static func batchSummary(added: Int, dupes: Int, asked: Int, noPassword: Int) -> String {
        var parts = [dupes > 0 ? String(localized: "Добавлено: \(added), повторов пропущено: \(dupes)") : String(localized: "Добавлено: \(added)")]
        let failed = asked - dupes - added
        if failed > 0 { parts.append(String(localized: "Не записалось: \(failed)")) }
        if noPassword > 0 { parts.append(noPasswordText(noPassword)) }
        return parts.joined(separator: ". ")
    }

    /// Только неудачи добавления (не записалось, осталось без пароля). Пусто — всё записалось.
    static func batchWarning(failed: Int, noPassword: Int) -> String {
        var parts: [String] = []
        if failed > 0 { parts.append(String(localized: "Не записалось: \(failed)")) }
        if noPassword > 0 { parts.append(noPasswordText(noPassword)) }
        return parts.joined(separator: ". ")
    }

    nonisolated static func noPasswordText(_ n: Int) -> String {
        String(localized: "Пароль не сохранён у прокси: \(n). Введите его в карточке прокси")
    }

    /// Записать готовые прокси с названиями одной транзакцией — без поиска повторов, без уведомления и без проверки:
    /// это делает вызывающий (`addBatch` — сразу на всю пачку, `ProxyBulkAdd` — порциями, не занимая программу надолго).
    func insert(_ items: [(parsed: ProxyParser.Parsed, label: String)], project: String) -> [ProxyRecord] {
        var added: [ProxyRecord] = []
        added.reserveCapacity(items.count)
        var order = (proxies.map(\.sortOrder).max() ?? 0)
        let done: Void? = try? db.transaction {
            for (p, label) in items {
                order += 1
                var r = ProxyRecord()
                r.label = label; r.project = project; r.proto = p.proto; r.host = p.host; r.port = p.port
                r.username = p.username; r.changeIPURL = p.changeIPURL; r.sortOrder = order
                if !write(r, password: p.password), !p.password.isEmpty, proxy(r.id)?.hasPassword == false { refusedPasswords += 1 }
                // Новая запись встаёт в конец списка; иначе (не записалась или список пересортирован) — ищем по номеру.
                if let last = proxies.last, last.id == r.id { added.append(last) } else if let saved = proxy(r.id) { added.append(saved) }
            }
        }
        let auto = Set(items.filter(\.parsed.autoType).map { ProxyStore.autoKey($0.parsed) })
        if done != nil, !auto.isEmpty { ProxyAutoType.mark(added.filter { auto.contains(ProxyStore.autoKey($0)) }.map(\.id)) }
        // Общая запись не прошла — в базе их нет: не должны остаться и в памяти.
        if done == nil {
            added.forEach { secrets.set(Self.secretKey($0.id), nil) }
            reload()
            return []
        }
        return added
    }
}
