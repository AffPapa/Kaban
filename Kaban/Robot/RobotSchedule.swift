// Прогрев по расписанию: когда, какие профили и сайты, кто запускает в срок.
import AppKit
import Foundation

/// Маршрут расписания — копия набора сайтов на момент сохранения (встроенные наборы получают новый id при каждом запуске
/// программы, поэтому ссылаемся по названию, а копия — на случай, если набор удалят или переименуют).
struct RobotScheduleRoute: Codable, Equatable, Sendable {
    var name: String
    var urls: [String]
    var depth = 1
    var minDwell = 4
    var maxDwell = 15

    init(_ p: RobotPreset) { name = p.name; urls = p.urls; depth = p.depth; minDwell = p.minDwell; maxDwell = p.maxDwell }

    mutating func takeTempo(of r: RobotScheduleRoute) { depth = r.depth; minDwell = r.minDwell; maxDwell = r.maxDwell }

    var preset: RobotPreset { RobotPreset(name: name, urls: urls, depth: depth, minDwell: minDwell, maxDwell: maxDwell) }
}

/// Какие профили греть.
enum RobotScheduleTarget: Codable, Equatable, Hashable, Sendable {
    case all
    case group(UUID)
    case tag(String)
    case profiles([UUID])

    /// Кого греет — словами. `lost` — группы или тега больше нет: греть некого, пока не выберут другую.
    func title(groups: [ProfileGroup], tags: [ProfileTag]) -> (text: String, lost: Bool) {
        switch self {
        case .all: return (String(localized: "все профили"), false)
        case .group(let id):
            guard let g = groups.first(where: { $0.id == id }) else { return (String(localized: "группа удалена — выберите другую"), true) }
            return (String(localized: "группа «\(g.name)»"), false)
        case .tag(let name):
            guard tags.contains(where: { $0.name == name }) else { return (String(localized: "тега «\(name)» больше нет — выберите другой"), true) }
            return (String(localized: "тег «\(name)»"), false)
        case .profiles(let ids): return (String(localized: "выбранные профили: \(ids.count)"), false)
        }
    }
}

/// Когда: каждый день в ЧЧ:ММ, каждые N часов, по дням недели в ЧЧ:ММ (1 — воскресенье … 7 — суббота, как в Calendar).
enum RobotScheduleWhen: Codable, Equatable, Hashable, Sendable {
    case daily(hour: Int, minute: Int)
    case everyHours(Int)
    case weekdays(days: [Int], hour: Int, minute: Int)
}

struct RobotSchedule: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var enabled = true
    var route: RobotScheduleRoute
    var target: RobotScheduleTarget
    var when: RobotScheduleWhen
    /// Запускать и профили без прокси (с IP этого Mac). По умолчанию такие профили пропускаются.
    var allowDirect = false
    /// С какого момента считаются запуски (создание, включение, правка): пропущенное до этого не догоняется.
    var armedAt: Date
    var lastRunAt: Date?
    var lastResult = ""
}

/// Расчёт времени запусков — чистая логика (тестируется с подменой часов).
enum RobotSchedulePlanner {
    /// Ближайшее время запуска строго после `date`. nil — расписание никогда не сработает (не выбраны дни).
    static func next(after date: Date, _ when: RobotScheduleWhen, calendar: Calendar) -> Date? {
        switch when {
        case .daily(let h, let m):
            return calendar.nextDate(after: date, matching: DateComponents(hour: h, minute: m, second: 0), matchingPolicy: .nextTime)
        case .everyHours(let n):
            return date.addingTimeInterval(Double(max(1, n)) * 3600)
        case .weekdays(let days, let h, let m):
            return Set(days).filter { (1...7).contains($0) }.compactMap {
                calendar.nextDate(after: date, matching: DateComponents(hour: h, minute: m, second: 0, weekday: $0), matchingPolicy: .nextTime)
            }.min()
        }
    }

    /// От чего считать следующий запуск: последний запуск, но не раньше включения.
    static func anchor(_ s: RobotSchedule) -> Date { max(s.lastRunAt ?? s.armedAt, s.armedAt) }

    static func nextRun(_ s: RobotSchedule, calendar: Calendar) -> Date? {
        guard s.enabled else { return nil }
        return next(after: anchor(s), s.when, calendar: calendar)
    }

    static func isDue(_ s: RobotSchedule, now: Date, calendar: Calendar) -> Bool {
        guard let n = nextRun(s, calendar: calendar) else { return false }
        return n <= now
    }

    /// Сколько запусков пришлось на время, пока Mac спал или Kaban был закрыт (выполняется из них один).
    static func missedCount(_ s: RobotSchedule, now: Date, calendar: Calendar, limit: Int = 1000) -> Int {
        var count = 0
        var t = anchor(s)
        while count < limit, let n = next(after: t, s.when, calendar: calendar), n <= now { count += 1; t = n }
        return count
    }

    /// Профили цели: только рабочие (не архив и не удаляемые), в порядке списка.
    static func resolve(_ target: RobotScheduleTarget, profiles: [Profile], tagMap: [UUID: [String]]) -> [Profile] {
        let active = profiles.filter { $0.state == .active }
        switch target {
        case .all: return active
        case .group(let g): return active.filter { $0.groupID == g }
        case .tag(let t): return active.filter { (tagMap[$0.id] ?? []).contains(t) }
        case .profiles(let ids):
            let set = Set(ids)
            return active.filter { set.contains($0.id) }
        }
    }

    /// Кого запускать: без прокси — только с явной галочкой; уже занятые роботом — пропускаются.
    static func pick(_ list: [Profile], allowDirect: Bool, busy: (UUID) -> Bool) -> (run: [UUID], direct: Int, busy: Int) {
        var run: [UUID] = [], direct = 0, busyN = 0
        for p in list {
            if p.proxyID == nil && !allowDirect { direct += 1; continue }
            if busy(p.id) { busyN += 1; continue }
            run.append(p.id)
        }
        return (run, direct, busyN)
    }

    /// Итог запуска для строки списка.
    static func startText(run: Int, direct: Int, busy: Int, missed: Int) -> String {
        var parts: [String]
        if run > 0 {
            parts = [String(localized: "Запущено для профилей: \(run)")]
        } else if direct > 0 && busy == 0 {
            parts = [String(localized: "Не запущено: у профилей нет прокси (включите «и без прокси»)")]
        } else if busy > 0 {
            parts = [String(localized: "Не запущено: эти профили ещё прогреваются")]
        } else {
            parts = [String(localized: "Не запущено: подходящих профилей нет")]
        }
        if run > 0 && direct > 0 { parts.append(String(localized: "без прокси пропущено: \(direct)")) }
        if run > 0 && busy > 0 { parts.append(String(localized: "уже в работе: \(busy)")) }
        if missed > 1 { parts.append(String(localized: "пропущенных запусков \(missed) — выполнен один")) }
        return parts.joined(separator: " · ")
    }

    /// «Каждый день в 09:00», «Каждые 6 ч», «Пн, Ср, Пт в 21:30».
    /// Название расписания по умолчанию: «Общий прогрев (мир) · Каждый день в 10:00».
    static func autoName(route: String, when: RobotScheduleWhen, calendar: Calendar = .current) -> String {
        "\(route) · \(whenText(when, calendar: calendar))"
    }

    static func whenText(_ when: RobotScheduleWhen, calendar: Calendar = .current) -> String {
        func time(_ h: Int, _ m: Int) -> String { String(format: "%02d:%02d", h, m) }
        switch when {
        case .daily(let h, let m): return String(localized: "Каждый день в \(time(h, m))")
        case .everyHours(let n): return String(localized: "Каждые \(n) ч")
        case .weekdays(let days, let h, let m):
            let symbols = calendar.shortWeekdaySymbols
            let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
            let names = order.filter { days.contains($0) }.map { symbols[$0 - 1] }
            if names.isEmpty { return String(localized: "Дни недели не выбраны") }
            return String(localized: "\(names.joined(separator: ", ")) в \(time(h, m))")
        }
    }
}

/// Чем кончился проход одного профиля — для итога запуска. Текста ошибки, адресов и строк прокси здесь нет.
struct RobotRunResult: Equatable, Sendable {
    var profile: UUID
    /// nil — прошёл; у идущего или ждущего прохода — `.waiting`.
    var why: RobotScheduleOutcome.Why?
    var cookieGain = 0
    /// Сколько сайтов набора не открылось.
    var sitesMissed = 0
}

extension RobotRun {
    var result: RobotRunResult {
        let why: RobotScheduleOutcome.Why? = switch state {
        case .finished: nil
        case .queued, .running, .paused: .waiting
        case .stopped: stoppedBySystem ? .halted : .byHand
        case .failed:
            switch failKind {
            case .proxyDead: .proxyDead
            case .noProxy: .noProxy
            case .proxyChanged: .proxyChanged
            case .sites: .sites
            case .profileGone: .gone
            case .none: .other
            }
        }
        return RobotRunResult(profile: profileID, why: why, cookieGain: cookieGain, sitesMissed: missed.count)
    }
}

/// Итог последнего запуска расписания: когда, сколько профилей, у кого не вышло и почему. Лежит в настройках
/// отдельно от самих расписаний и переживает перезапуск: по нему работает «Повторить неудачные».
struct RobotScheduleOutcome: Codable, Equatable, Identifiable, Sendable {
    enum Why: String, Codable, Sendable {
        case waiting, proxyDead, noProxy, proxyChanged, sites, gone, halted, byHand, closed, other

        var title: String {
            switch self {
            case .waiting: String(localized: "ещё идут")
            case .proxyDead: String(localized: "прокси не отвечает")
            case .noProxy: String(localized: "нет прокси")
            case .proxyChanged: String(localized: "прокси сменили")
            case .sites: String(localized: "сайты не открываются")
            case .gone: String(localized: "профиль удалён или в архиве")
            case .halted: String(localized: "остановлено программой")
            case .byHand: String(localized: "остановлено вами")
            case .closed: String(localized: "Kaban закрыли")
            case .other: String(localized: "ошибка")
            }
        }
    }

    struct Miss: Codable, Equatable, Sendable {
        var profile: UUID
        var why: Why
    }

    /// Номер расписания.
    var id: UUID
    var startedAt: Date
    /// nil — проходы ещё идут; если при этом Kaban закрыли, при запуске итог станет «прервано».
    var finishedAt: Date?
    var total: Int
    /// Кто не прошёл (или ещё идёт) и почему.
    var missed: [Miss]
    var cookieGain = 0
    /// Сколько сайтов не открылось у профилей, которые прошли.
    var sitesMissed = 0
    /// Запуск оборвало закрытие Kaban.
    var closed = false
    /// Это был «Повторить неудачные», а не запуск по времени.
    var retry = false

    init(id: UUID, startedAt: Date, results: [RobotRunResult], finishedAt: Date?, retry: Bool = false) {
        self.id = id
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.retry = retry
        total = results.count
        missed = results.compactMap { r in r.why.map { Miss(profile: r.profile, why: $0) } }
        cookieGain = results.reduce(0) { $0 + $1.cookieGain }
        sitesMissed = results.reduce(0) { $0 + ($1.why == nil ? $1.sitesMissed : 0) }
    }

    var done: Int { total - missed.count }
    /// Кого запустит «Повторить неудачные»: всех, кто не прошёл, кроме остановленных человеком.
    var retryable: [UUID] { finishedAt == nil && !closed ? [] : missed.filter { $0.why != .byHand }.map(\.profile) }

    /// Kaban закрыли, пока проходы шли: кто не успел — «не прогрет», итог — «прервано».
    mutating func closeInterrupted() {
        guard finishedAt == nil, !closed else { return }
        closed = true
        for i in missed.indices where missed[i].why == .waiting { missed[i].why = .closed }
    }

    /// Строка итога в списке расписаний.
    var text: String {
        var parts: [String]
        if closed {
            parts = [String(localized: "Прервано — Kaban закрыли: готово \(done) из \(total)")]
        } else if retry {
            parts = [String(localized: "Повтор неудачных: готово \(done) из \(total)")]
        } else {
            parts = [String(localized: "Готово: \(done) из \(total)")]
        }
        if !missed.isEmpty {
            var order: [Why] = [], count: [Why: Int] = [:]
            for m in missed { if count[m.why] == nil { order.append(m.why) }; count[m.why, default: 0] += 1 }
            let reasons = order.map { "\($0.title) — \(count[$0] ?? 0)" }.joined(separator: ", ")
            parts.append(String(localized: "не вышло: \(missed.count) (\(reasons))"))
        }
        if sitesMissed > 0 { parts.append(String(localized: "не открылось сайтов: \(sitesMissed)")) }
        parts.append(String(localized: "куки +\(max(0, cookieGain))"))
        return parts.joined(separator: " · ")
    }
}

/// Расписания прогрева: пока Kaban открыт, проверка просыпается к ближайшему запуску (`pause`). Хранятся JSON в настройках приложения.
/// Пропущенный запуск (Mac спал, Kaban был закрыт) выполняется один раз — сколько бы их ни набежало.
@MainActor
final class RobotScheduler: ObservableObject {
    static let shared = RobotScheduler()
    static let settingsKey = "robotSchedules"
    @Published private(set) var schedules: [RobotSchedule] = [] { didSet { refreshLoop() } }

    // Подменяется в тестах: часы, календарь, хранение, профили, запуск робота, «занят ли профиль».
    var now: () -> Date = { Date() }
    var calendar = Calendar.autoupdatingCurrent   // переехали в другой часовой пояс — «10:00» местные
    var persist: (String) -> Void = { BrowserApp.shared.database.setSetting(RobotScheduler.settingsKey, $0) }
    var profilesSource: () -> (profiles: [Profile], tagMap: [UUID: [String]]) = {
        let s = BrowserApp.shared.profiles
        return (s.profiles, s.tagMap())
    }
    var runner: (RobotPreset, [UUID]) -> [RobotRun] = { preset, ids in RobotQueue.shared.enqueue(profiles: ids, preset: preset, bySchedule: true) }
    var busy: (UUID) -> Bool = { RobotQueue.shared.isBusy($0) }
    /// Свежая версия набора по названию (правки набора подхватываются); нет такого — копия из расписания.
    var presetLookup: (String) -> RobotPreset? = { name in RobotQueue.shared.presets().first { $0.name == name } }

    /// Идущие проходы каждого расписания — для итога «готово N из M».
    private var pending: [UUID: [RobotRun]] = [:] { didSet { refreshLoop() } }
    static let outcomesKey = "robotScheduleOutcomes"
    /// Итог последнего запуска каждого расписания (переживает перезапуск).
    @Published private(set) var outcomes: [UUID: RobotScheduleOutcome] = [:]
    var persistOutcomes: ([RobotScheduleOutcome]) -> Void = { BrowserApp.shared.database.setJSON(RobotScheduler.outcomesKey, $0.isEmpty ? nil : $0) }
    private var loop: Task<Void, Never>?
    /// Сон Mac (в тестах — свой).
    var mac = MacSleep.shared

    init() {}

    /// Загрузить из JSON (настройки). Битый JSON — пустой список, а не падение.
    func load(_ json: String?) {
        guard let json, let data = json.data(using: .utf8) else { schedules = []; return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        schedules = (try? dec.decode([RobotSchedule].self, from: data)) ?? []
    }

    func encoded() -> String {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        enc.outputFormatting = [.sortedKeys]
        return (try? enc.encode(schedules)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    private func save() { persist(encoded()) }

    private func saveOutcomes() { persistOutcomes(outcomes.values.sorted { $0.startedAt < $1.startedAt }) }

    /// Итоги прошлого сеанса (после `load`). Запуск, который оборвало закрытие Kaban, получает итог «прервано»,
    /// а не вечное «Запущено для профилей: N»; кто не успел — пойдёт в «Повторить неудачные».
    func loadOutcomes(_ list: [RobotScheduleOutcome]) {
        var all: [UUID: RobotScheduleOutcome] = [:], changed = false
        for var o in list {
            guard let i = schedules.firstIndex(where: { $0.id == o.id }) else { changed = true; continue }
            if o.finishedAt == nil, !o.closed {
                o.closeInterrupted()
                schedules[i].lastResult = o.text
                changed = true
            }
            all[o.id] = o
        }
        outcomes = all
        if changed { save(); saveOutcomes() }
    }

    /// Профили удалены навсегда — их номера уходят и из расписаний «выбранные профили».
    func forget(profiles ids: Set<UUID>) {
        var changed = false
        for i in schedules.indices { if case .profiles(let list) = schedules[i].target, !ids.isDisjoint(with: list) { schedules[i].target = .profiles(list.filter { !ids.contains($0) }); changed = true } }
        if changed { save() }
    }

    /// Тег переименован: расписания идут за новым названием. `only` — трогать только эти (возврат). Возвращает поправленные.
    @discardableResult
    func renameTag(_ old: String, to new: String, only: [UUID]? = nil) -> [UUID] {
        let hit = schedules.indices.filter { schedules[$0].target == .tag(old) && only?.contains(schedules[$0].id) != false }
        guard !hit.isEmpty else { return [] }
        for i in hit { schedules[i].target = .tag(new) }
        save()
        return hit.map { schedules[$0].id }
    }

    /// Запуск при старте Kaban. В тестах не запускается: тесты не должны греть живые профили по расписанию.
    func start() {
        guard !started, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        load(BrowserApp.shared.database.setting(Self.settingsKey))
        loadOutcomes(BrowserApp.shared.database.json(Self.outcomesKey) ?? [])
        startLoop()
    }

    /// Дольше этого не спим: часы Mac могли перевести.
    static let longestPause: TimeInterval = 600
    /// Сколько спать: до ближайшего запуска; пока идут проходы или Mac только проснулся — полминуты.
    /// nil — ждать нечего (расписаний нет или все выключены).
    var pause: TimeInterval? {
        if !pending.isEmpty { return 30 }
        guard let next = schedules.compactMap(nextRun).min() else { return nil }
        return mac.holds ? 30 : min(max(next.timeIntervalSince(now()), 1), Self.longestPause)
    }

    private var started = false
    /// Ждёт ли проверка своего времени.
    var isTicking: Bool { loop != nil }

    /// Поспать `pause` и проверить. Перезаводится при каждой перемене списка и запусков.
    private func refreshLoop() {
        loop?.cancel()
        loop = nil
        guard started, let wait = pause else { return }
        loop = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(min(5, wait / 10)))
            guard !Task.isCancelled, let self else { return }
            self.tick()
            self.refreshLoop()
        }
    }

    /// Без чтения базы — для проверок.
    func startLoop() {
        started = true
        if quitWatch == nil {
            quitWatch = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.flush() }
            }
        }
        refreshLoop()
    }
    nonisolated(unsafe) private var quitWatch: NSObjectProtocol?

    /// Проверка: что пора запустить, и итоги закончившихся проходов.
    func tick() {
        let t = now()
        collectFinished()
        guard !mac.holds else { return }
        for s in schedules where RobotSchedulePlanner.isDue(s, now: t, calendar: calendar) { fire(s.id, at: t, manual: false) }
    }

    /// «Запустить сейчас».
    func runNow(_ id: UUID) { fire(id, at: now(), manual: true) }

    private func fire(_ id: UUID, at t: Date, manual: Bool) {
        guard let i = schedules.firstIndex(where: { $0.id == id }) else { return }
        var s = schedules[i]
        let missed = manual ? 0 : RobotSchedulePlanner.missedCount(s, now: t, calendar: calendar)
        // Время запуска пишем ДО запуска: даже если запуск не удался, следующий — по расписанию, без повторов каждые полминуты.
        s.lastRunAt = t
        let src = profilesSource()
        let list = RobotSchedulePlanner.resolve(s.target, profiles: src.profiles, tagMap: src.tagMap)
        let pick = RobotSchedulePlanner.pick(list, allowDirect: s.allowDirect, busy: busy)
        let runs = launch(s, pick.run)
        s.lastResult = RobotSchedulePlanner.startText(run: pick.run.count, direct: pick.direct, busy: pick.busy, missed: missed)
        schedules[i] = s
        track(id, runs, at: t, retry: false)
        save()
    }

    private func launch(_ s: RobotSchedule, _ ids: [UUID]) -> [RobotRun] {
        guard !ids.isEmpty else { return [] }
        var preset = presetLookup(s.route.name) ?? s.route.preset
        if preset.urls.isEmpty { preset = s.route.preset }
        // Сайты — из набора, каким он стал сейчас; темп — тот, что выбран для расписания.
        preset.depth = s.route.depth; preset.minDwell = s.route.minDwell; preset.maxDwell = s.route.maxDwell
        return runner(preset, ids)
    }

    /// Проходы запуска — под наблюдение. Прежние проходы этого расписания, которые ещё идут, остаются в счёте:
    /// новый запуск их не затирает.
    private func track(_ id: UUID, _ runs: [RobotRun], at t: Date, retry: Bool) {
        guard !runs.isEmpty else { return }
        let still = (pending[id] ?? []).filter { $0.state.isActive }
        if still.isEmpty { outcomes[id] = RobotScheduleOutcome(id: id, startedAt: t, results: [], finishedAt: nil, retry: retry); noRetry.remove(id) }
        pending[id] = still + runs
        writeOutcome(id)
    }

    /// Записать, как идёт запуск: кто уже прошёл, кто нет. Пишется и по ходу — Kaban могут закрыть в любой момент.
    private func writeOutcome(_ id: UUID) {
        guard let runs = pending[id], let old = outcomes[id] else { return }
        let o = RobotScheduleOutcome(id: id, startedAt: old.startedAt, results: runs.map(\.result),
                                     finishedAt: runs.contains { $0.state.isActive } ? nil : now(), retry: old.retry)
        guard o != old else { return }
        outcomes[id] = o
        saveOutcomes()
    }

    /// Записать итоги как есть, ничего не запуская: перед выходом из Kaban. Между проверками (раз в полминуты)
    /// законченный или остановленный человеком проход числился бы «ждёт», а после перезапуска — «прерван», и
    /// «Повторить неудачные» предложило бы и его.
    func flush() { for id in pending.keys { writeOutcome(id) } }

    private func collectFinished() {
        for (id, runs) in pending {
            writeOutcome(id)
            guard runs.allSatisfy({ !$0.state.isActive }) else { continue }
            pending[id] = nil
            guard let i = schedules.firstIndex(where: { $0.id == id }), let o = outcomes[id] else { continue }
            schedules[i].lastResult = o.text
            save()
        }
    }

    /// Сколько профилей запустит «Повторить неудачные» (0 — кнопки нет: всё прошло или запуск ещё идёт).
    func retryCount(_ id: UUID) -> Int { pending[id] == nil && !noRetry.contains(id) ? outcomes[id]?.retryable.count ?? 0 : 0 }

    /// «Повторить неудачные»: те же сайты для профилей, которые в последнем запуске не прошли. Время следующего
    /// запуска по расписанию не сдвигается.
    func retryFailed(_ id: UUID) {
        collectFinished()
        guard pending[id] == nil, !noRetry.contains(id), let i = schedules.firstIndex(where: { $0.id == id }), let o = outcomes[id] else { return }
        let s = schedules[i], want = Set(o.retryable)
        let list = profilesSource().profiles.filter { want.contains($0.id) && $0.state == .active }
        let pick = RobotSchedulePlanner.pick(list, allowDirect: s.allowDirect, busy: busy)
        let runs = launch(s, pick.run)
        if runs.isEmpty {
            schedules[i].lastResult = String(localized: "Повторить некого: профили заняты, удалены или остались без прокси")
        } else {
            schedules[i].lastResult = String(localized: "Повтор неудачных запущен для профилей: \(runs.count)")
            track(id, runs, at: now(), retry: true)
        }
        save()
    }

    /// Идёт ли сейчас прогон этого расписания.
    func isRunning(_ id: UUID) -> Bool { pending[id]?.contains { $0.state.isActive } ?? false }

    // MARK: Правка списка

    /// Новое или изменённое расписание. Правка «взводит» его заново: пропущенное до правки не догоняется.
    func upsert(_ s: RobotSchedule) {
        var s = s
        s.armedAt = now()
        if let i = schedules.firstIndex(where: { $0.id == s.id }) {
            // Сменили, кого, какими сайтами или с каким выходом в сеть прогревать: «Повторить неудачные» прошлого запуска
            // больше не предлагается — иначе старые профили пошли бы по новому списку и с новым разрешением на прямой выход.
            let old = schedules[i]
            if old.target != s.target || old.route != s.route || old.allowDirect != s.allowDirect {
                if pending[s.id] != nil { noRetry.insert(s.id) } else if outcomes.removeValue(forKey: s.id) != nil { saveOutcomes() }
            }
            schedules[i] = s
        } else { schedules.append(s) }
        save()
    }

    /// Расписания, которые поменяли, пока шёл их запуск: его неудачные не повторяются (до следующего запуска).
    private var noRetry: Set<UUID> = []

    func setEnabled(_ id: UUID, _ on: Bool) {
        guard let i = schedules.firstIndex(where: { $0.id == id }), schedules[i].enabled != on else { return }
        schedules[i].enabled = on
        if on { schedules[i].armedAt = now() }
        save()
    }

    func remove(_ id: UUID) {
        schedules.removeAll { $0.id == id }
        pending[id] = nil
        if outcomes.removeValue(forKey: id) != nil { saveOutcomes() }
        save()
    }

    func nextRun(_ s: RobotSchedule) -> Date? { RobotSchedulePlanner.nextRun(s, calendar: calendar) }
}
