// Очередь прогрева: несколько профилей, не больше 3 одновременно; что не закончено — помнит до следующего запуска Kaban.
import AppKit

/// Ручной прогрев, который не закончился: какие сайты и для каких профилей.
struct RobotLeftover: Codable, Equatable, Sendable {
    var route: RobotScheduleRoute
    var profiles: [UUID]
}

/// Где очередь хранит незаконченное: настройки программы (таблица `settings`); в тестах — подменяется.
struct RobotQueueMemory {
    var read: @MainActor () -> [RobotLeftover]
    var write: @MainActor ([RobotLeftover]) -> Void

    static let key = "robotQueueLeftover"
    static let settings = RobotQueueMemory(read: { BrowserApp.shared.database.json(key) ?? [] },
                                           write: { BrowserApp.shared.database.setJSON(key, $0.isEmpty ? nil : $0) })
}

/// Очередь: несколько профилей, не больше 3 одновременно.
@MainActor
final class RobotQueue: ObservableObject {
    static let shared = RobotQueue()
    @Published private(set) var runs: [RobotRun] = []
    var maxParallel = 3
    /// Тесты прогревают много и ничего не должны оставлять «на потом» в общей базе: там памяти нет, пока тест не даст свою.
    var memory: RobotQueueMemory? = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil ? .settings : nil
    nonisolated(unsafe) private var proxyObserver: NSObjectProtocol?

    init() {
        // Прокси удалили: проходы, которые через него идут, останавливаются сразу — до того, как хранилище профиля
        // могло бы остаться без прокси. Автомат вернёт такой профиль в очередь ждать нового прокси.
        proxyObserver = NotificationCenter.default.addObserver(forName: .kabanProxyDeleted, object: nil, queue: nil) { [weak self] note in
            guard let proxyID = note.object as? UUID else { return }
            MainActor.assumeIsolated { self?.proxyDeleted(proxyID) }
        }
    }

    deinit { if let o = proxyObserver { NotificationCenter.default.removeObserver(o) } }

    private func proxyDeleted(_ proxyID: UUID) {
        stop(reason: String(localized: "Остановлен: прокси профиля удалён"), bySystem: true) { $0.boundProxyID == proxyID }
    }

    static let keepFinished = 300

    @discardableResult
    func enqueue(profiles: [UUID], preset: RobotPreset, auto: Bool = false, bySchedule: Bool = false) -> [RobotRun] {
        let new = profiles.map { RobotRun(profileID: $0, preset: preset, auto: auto, bySchedule: bySchedule) }
        for r in new {
            r.onFinish = { [weak self] _ in
                guard let self else { return }
                self.rememberSoon()
                if self.massStop { return }   // остановка многих разом: места раздаст и список обновит она сама — один раз
                self.pump()
                self.objectWillChange.send()
            }
        }
        // Законченные проходы в памяти — не больше `keepFinished` последних (их журналы уже в базе).
        let done = runs.filter { !$0.state.isActive }
        if done.count > Self.keepFinished {
            let drop = Set(done.prefix(done.count - Self.keepFinished).map(\.id))
            runs.removeAll { drop.contains($0.id) }
        }
        runs.append(contentsOf: new)
        rememberSoon()
        pump()
        return new
    }

    // MARK: Незаконченное

    private var leftoverRead = false
    private var leftoverKept: [RobotLeftover] = []
    private var remembered: [RobotLeftover]?
    private var rememberPlanned = false

    /// Ручной прогрев, который не закончился до закрытия Kaban. Сам не стартует: ждёт «Продолжить» или «Не продолжать».
    var leftover: [RobotLeftover] {
        if !leftoverRead { leftoverRead = true; leftoverKept = memory?.read() ?? [] }
        return leftoverKept
    }

    /// Сколько профилей ждёт «Продолжить»: удалённые, архивные и уже прогреваемые не в счёт.
    var leftoverProfiles: [UUID] {
        var seen = Set<UUID>()
        return leftover.flatMap(\.profiles).filter { seen.insert($0).inserted && BrowserApp.shared.workingProfile($0) != nil && !isBusy($0) }
    }

    /// Ручные проходы, которые идут или ждут: это пропадёт при выходе (автомат и расписание помнят своё сами).
    var unfinishedByHand: [RobotRun] { runs.filter { $0.state.isActive && !$0.auto && !$0.bySchedule } }

    /// Сколько проходов оборвёт выход из Kaban (о них вопрос при ⌘Q): ручные и расписания; автомат продолжит сам.
    var quitLoses: Int { runs.filter { $0.state.isActive && !$0.auto }.count }

    /// Записать незаконченное — не на каждый проход, а раз за оборот главного цикла: «Остановить все» на тысяче
    /// профилей — это тысяча окончаний подряд.
    private func rememberSoon() {
        guard memory != nil, !rememberPlanned else { return }
        rememberPlanned = true
        DispatchQueue.main.async { [weak self] in self?.rememberNow() }
    }

    /// То, что осталось с прошлого запуска, и то, что идёт и ждёт сейчас.
    func rememberNow() {
        rememberPlanned = false
        guard let memory else { return }
        var all = leftover
        for r in unfinishedByHand {
            let route = RobotScheduleRoute(r.preset)
            if let i = all.indices.last(where: { $0 >= leftover.count && all[$0].route == route }) { all[i].profiles.append(r.profileID) }
            else { all.append(RobotLeftover(route: route, profiles: [r.profileID])) }
        }
        guard all != remembered else { return }
        remembered = all
        memory.write(all)
    }

    /// «Продолжить»: незаконченное встаёт в очередь теми же сайтами. Возвращает, сколько профилей встало.
    @discardableResult
    func resumeLeftover() -> Int {
        let groups = leftover
        leftoverKept = []
        var count = 0
        // Кто занят, решаем до возврата: у профиля могло остаться два прохода подряд (разные сайты), и первый,
        // вернувшись в очередь, не должен выкинуть второй как «уже прогревается».
        let busyBefore = Set(runs.filter(\.state.isActive).map(\.profileID))
        for g in groups {
            let ids = g.profiles.filter { BrowserApp.shared.workingProfile($0) != nil && !busyBefore.contains($0) }
            if !ids.isEmpty { count += enqueue(profiles: ids, preset: g.route.preset).count }
        }
        rememberNow()
        objectWillChange.send()
        return count
    }

    /// «Не продолжать»: незаконченное забыто.
    func dropLeftover() {
        _ = leftover
        leftoverKept = []
        rememberNow()
        objectWillChange.send()
    }

    /// Занять свободные места ждущими проходами. Зовут все, кто место, профиль или прокси освободил.
    func pump() {
        guard !massStop else { return }
        pumps += 1
        var working = runs.filter(\.state.holdsPlace)
        var claimed = Set(working.compactMap { storeID(of: $0.profileID) }.filter { !BrowserApp.shared.registry.isCounted($0) })
        for r in runs where r.state == .queued {
            guard working.count < maxParallel else { break }
            // один профиль — один автомат за раз: другой проход или сценарий доработает, и очередь позовут снова
            if working.contains(where: { $0.profileID == r.profileID }) || ScenarioRunner.shared.worksIn(r.profileID) { continue }
            // самостоятельный проход не идёт одновременно с другим проходом на том же прокси: два браузера с одного
            // адреса в одну секунду на тех же сайтах связали бы профили. Правило одно в обе стороны: ручной проход тоже
            // ждёт, пока на его прокси работает самостоятельный. Два ручных на одном прокси — выбор человека.
            if let px = proxyID(of: r.profileID), working.contains(where: { ($0.auto || r.auto) && proxyID(of: $0.profileID) == px }) { continue }
            // запас WebKit на число разных профилей за запуск (`StoreBudget`): за порог не идём, проход ждёт в очереди.
            // Хранилище прохода появляется не сразу (сначала проверка прокси), поэтому место за начатыми проходами
            // считается занятым уже сейчас: иначе три старта подряд увидели бы одно и то же последнее место.
            let registry = BrowserApp.shared.registry
            if let su = storeID(of: r.profileID), !registry.isCounted(su), !claimed.contains(su) {
                guard registry.budgetLeft > claimed.count else { continue }
                claimed.insert(su)
            }
            r.start()
            working.append(r)
        }
        objectWillChange.send()
    }

    func stopAll() { stop { _ in true } }

    /// Человек нажал «Стоп» у этих профилей.
    func stopByHand(_ profiles: Set<UUID>) { stop { profiles.contains($0.profileID) } }

    /// Остановить и убрать из очереди все проходы профиля (удаление профиля, смена прокси).
    func stop(profile id: UUID, reason: String? = nil) { stop(reason: reason, bySystem: true) { $0.profileID == id } }

    /// Сначала ждущие: место остановленного прохода иначе тут же занимал бы следующий и начинал проверку прокси.
    private func stop(reason: String? = nil, bySystem: Bool = false, where match: (RobotRun) -> Bool) {
        let hit = runs.filter { $0.state.isActive && match($0) }
        guard !hit.isEmpty else { return }
        // Каждый остановленный проход зовёт `pump()`, а тот обходит всю очередь: «Остановить все» на 5000 профилей —
        // 25 миллионов проверок и тысячи перерисовок на главном потоке. Пока идёт остановка, новых стартов нет;
        // места раздаются и список обновляется один раз, после всех.
        massStop = true
        (hit.filter { $0.state == .queued } + hit).forEach { $0.stop(reason: reason, bySystem: bySystem) }
        massStop = false
        pump()
    }

    /// Идёт остановка многих проходов разом (`stop(where:)`).
    private var massStop = false
    /// Сколько раз очередь раздавала места — для проверок.
    private(set) var pumps = 0

    private func proxyID(of profile: UUID) -> UUID? { BrowserApp.shared.profiles.profile(profile)?.proxyID }
    private func storeID(of profile: UUID) -> UUID? { BrowserApp.shared.profiles.profile(profile)?.storeUUID }

    /// Прокси, через которые сейчас идут проходы.
    var busyProxies: Set<UUID> { Set(runs.filter(\.state.holdsPlace).compactMap { proxyID(of: $0.profileID) }) }

    /// Профиль занят прогревом: проход идёт, на паузе или ждёт в очереди запусков.
    func isBusy(_ profile: UUID) -> Bool {
        runs.contains { $0.profileID == profile && $0.state.isActive }
    }

    /// Сколько проходов занято или ждёт в очереди запусков.
    var busyCount: Int { runs.filter { $0.state.isActive }.count }

    func clearFinished() { runs.removeAll { !$0.state.isActive } }

    /// Что повторит «Повторить неудачные»: ручные проходы с ошибкой или остановленные программой — если это последний
    /// проход профиля и профиль ещё рабочий. Проходы расписания повторяет само расписание, автомата — автомат.
    var retryable: [RobotRun] {
        var last: [UUID: RobotRun] = [:]
        for r in runs { last[r.profileID] = r }
        return runs.filter { r in
            last[r.profileID] === r && !r.auto && !r.bySchedule
                && (r.state == .failed || (r.state == .stopped && r.stoppedBySystem))
                && BrowserApp.shared.workingProfile(r.profileID) != nil
        }
    }

    /// Повторить неудачные теми же сайтами. Старые строки уходят из списка (их журналы уже в базе): остаётся новая попытка.
    @discardableResult
    func retryFailed() -> [RobotRun] {
        let again = retryable
        guard !again.isEmpty else { return [] }
        let old = Set(again.map(\.id))
        runs.removeAll { old.contains($0.id) }
        var groups: [(preset: RobotPreset, profiles: [UUID])] = []
        for r in again {
            if let i = groups.firstIndex(where: { $0.preset == r.preset }) { groups[i].profiles.append(r.profileID) } else { groups.append((r.preset, [r.profileID])) }
        }
        return groups.flatMap { enqueue(profiles: $0.profiles, preset: $0.preset) }
    }

    // Пресеты: встроенные + свои из базы.
    func presets() -> [RobotPreset] {
        let own: [RobotPreset] = ((try? BrowserApp.shared.database.db.query("SELECT * FROM robot_presets WHERE builtin=0 ORDER BY name")) ?? []).compactMap { r in
            guard let id = r.uuid("id") else { return nil }
            return RobotPreset(id: id, name: r.string("name"), urls: r.string("urls").split(whereSeparator: \.isNewline).map(String.init),
                               depth: r.int("depth"), minDwell: r.int("min_dwell"), maxDwell: r.int("max_dwell"))
        }
        return RobotPreset.builtins + own
    }

    func savePreset(_ p: RobotPreset) {
        _ = try? BrowserApp.shared.database.db.run(
            "INSERT OR REPLACE INTO robot_presets(id,name,urls,depth,min_dwell,max_dwell,builtin) VALUES(?,?,?,?,?,?,0)",
            [p.id, p.name, p.urls.joined(separator: "\n"), p.depth, p.minDwell, p.maxDwell])
        objectWillChange.send()
    }

    func deletePreset(_ id: UUID) {
        _ = try? BrowserApp.shared.database.db.run("DELETE FROM robot_presets WHERE id=? AND builtin=0", [id])
        objectWillChange.send()
    }
}
