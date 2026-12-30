import AppKit
import Network
import WebKit

/// Автомат «Прогрев сам»: новый профиль сам встаёт в очередь и проходит по сайтам страны своего прокси.
///
/// Границы:
/// — что хранится — в `WarmQueue` (таблица `warm_queue`) и `AutoActionLog`; здесь только решения «кого и когда»;
/// — сам проход — обычный `RobotRun` с пометкой `auto`: он идёт ТОЛЬКО через проверенный прокси профиля
///   (`RobotRun.checkProxy`, `proxyStillBound`); автомат без прокси проход даже не ставит;
/// — ручной запуск и расписание идут через `RobotQueue` и имеют приоритет: автомат занимает место,
///   только когда оно свободно.
/// Шаг `step()` вызывается раз в несколько секунд, пока программа открыта. В тестах цикл не запускается — шаги зовут явно.
@MainActor
final class AutoWarm: ObservableObject {
    static let shared = AutoWarm()

    // Числа автомата.
    /// Через сколько после создания профиля можно начинать: успевают проверка прокси и подстройка устройства.
    static let startDelay: TimeInterval = 20
    /// После запуска программы очередь стартует не сразу.
    static let launchDelay: TimeInterval = 60
    /// Пауза перед повтором после неудачи: растёт; неудач больше, чем пауз, — состояние «не удалось».
    static let retryDelays: [TimeInterval] = [30 * 60, 2 * 3600]
    /// Сколько сайтов из списка берёт один проход.
    static let sitesPerRun = 8
    /// Как часто цикл зовёт `step()`, пока есть кого греть, и самый долгий сон, когда некого (ждут прокси, очередь пуста).
    static let tick: TimeInterval = 5, longestIdle: TimeInterval = 600
    /// Вид общей записи журнала «Не прогревать остальные» (для «Вернуть»).
    static let kindCancelRest = "warm.cancelRest"

    // Подменяется в тестах: часы, случайная пауза, признаки Mac, запуск прохода.
    var now: () -> Date = { Date() }
    var randomPause: () -> TimeInterval = { .random(in: 5...40) }
    var lowPower: () -> Bool = {
        let p = ProcessInfo.processInfo
        return p.isLowPowerModeEnabled || p.thermalState == .serious || p.thermalState == .critical
    }
    var openWindows: () -> Int = { BrowserApp.shared.windows.controllers.count }
    var isOpen: (UUID) -> Bool = { id in BrowserApp.shared.windows.controllers.contains { $0.ref.profileID == id } }
    var online: () -> Bool = { true }
    /// Маршрут прохода по прокси профиля (в тестах — страницы стенда).
    var route: (ProxyRecord) -> RobotPreset = { AutoWarm.route(country: $0.lastCountryCode) }
    var launcher: (UUID, RobotPreset) -> RobotRun? = { id, preset in
        RobotQueue.shared.enqueue(profiles: [id], preset: preset, auto: true).first
    }
    /// Под XCTest новые профили в очередь не встают, пока тест сам не включит автомат: остальные тесты не меняются.
    var armed = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil

    /// Идущие самостоятельные проходы: профиль → проход.
    private(set) var runs: [UUID: RobotRun] = [:]
    private var nextStartAt: Date?
    private var notBefore: Date?
    /// Сон Mac (в тестах — свой).
    var mac = MacSleep.shared
    private var loop: Task<Void, Never>?
    /// Греть сейчас некого: цикл спит долго, пока не изменятся профили, прокси, запас хранилищ или сама очередь (`wakeLoop`).
    private(set) var isIdle = false
    private var observers: [NSObjectProtocol] = []
    private var pathMonitor: NWPathMonitor?
    private var pathOnline = true

    private var app: BrowserApp { BrowserApp.shared }
    var queue: WarmQueue { WarmQueue(db: app.database.db) }
    var log: AutoActionLog { AutoActionLog(db: app.database.db) }

    init() {}

    // MARK: Выключатели

    /// «Прогревать новые профили» (настройки). По умолчанию включено.
    var enabled: Bool {
        get { (app.database.setting(AutomationSettingKey.autoWarm) ?? "1") != "0" }
        set { app.database.setSetting(AutomationSettingKey.autoWarm, newValue ? "1" : "0"); changed() }
    }

    /// Очередь приостановлена кнопкой «Приостановить». Переживает перезапуск.
    var paused: Bool { app.database.setting(AutomationSettingKey.autoWarmPaused) == "1" }

    private func changed() {
        wakeLoop()
        objectWillChange.send()
        NotificationCenter.default.post(name: .kabanAutoWarmChanged, object: nil)
    }

    // MARK: Новые профили

    /// Вызывается из мест создания профиля. Новый пустой профиль встаёт в очередь, если автомат включён.
    /// «Личный» и профили с запретом `automation.warm` не ставятся. Профиль без прокси ждёт, пока прокси появится.
    func profilesCreated(_ ids: [UUID]) {
        guard armed, enabled, !ids.isEmpty else { return }
        let personal = app.database.personalProfileID
        let fresh = ids.filter { id in
            guard let p = app.profiles.profile(id), p.state == .active, p.automation.warm else { return false }
            return id != personal
        }
        guard !fresh.isEmpty else { return }
        queue.enqueue(fresh, at: now())
        changed()
    }

    // MARK: Запуск и цикл

    /// Старт программы: оборванные проходы возвращаются в очередь, цикл запускается. В тестах цикла нет.
    func start() {
        guard loop == nil, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil, !SmokeTest.isActive else { return }
        recoverAfterLaunch()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in self?.pathOnline = ok; self?.wakeLoop() }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
        online = { [weak self] in self?.pathOnline ?? true }
        for name in [Notification.Name.kabanProfilesChanged, .kabanProxiesChanged, .kabanStoreBudgetChanged] {
            observers.append(NotificationCenter.watch(name) { [weak self] in self?.wakeLoop() })
        }
        runLoop()
    }

    private func runLoop() {
        loop?.cancel()
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let wait = self.map({ $0.isIdle ? $0.idlePause() : Self.tick }) else { return }
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(min(15, wait / 5)))
                guard !Task.isCancelled, let self else { return }
                self.beat()
            }
        }
    }

    /// Греть некого: сколько спать. До ближайшего повтора после неудачи — его время само никого не разбудит;
    /// обо всём остальном (прокси, профили, сеть, запас, кнопки) сообщает `wakeLoop`.
    func idlePause() -> TimeInterval {
        let left = queue.entries(.wait).compactMap { $0.nextAttemptAt?.timeIntervalSince(now()) }.filter { $0 > 0 }.min()
        return min(max(left ?? Self.longestIdle, Self.tick), Self.longestIdle)
    }

    /// Шаг цикла: заодно решает, скоро ли заглядывать снова.
    func beat() { isIdle = !step() }

    /// Что-то изменилось — снова заглядываем часто. Пока цикл и так частый, ничего не делает.
    func wakeLoop() {
        guard isIdle else { return }
        isIdle = false
        if loop != nil { runLoop() }
    }

    /// Проходы, оборванные вместе с программой (`run`), снова ждут; первые старты — через `launchDelay`.
    func recoverAfterLaunch() {
        queue.moveAll(from: .run, to: .wait, at: now())
        runs = [:]
        nextStartAt = nil
        notBefore = now().addingTimeInterval(Self.launchDelay)
    }

    /// Сколько самостоятельных проходов можно вести сразу: 2; никто не работает в браузере — 3; Mac бережёт заряд или
    /// греется — 1.
    func limit() -> Int {
        if lowPower() { return 1 }
        return openWindows() == 0 ? 3 : 2
    }

    /// Один шаг очереди: не больше одного нового прохода за шаг, между стартами — случайная пауза.
    /// false — греть некого, и само по себе это скоро не изменится (выключено, нет сети, очередь пуста, у ждущих нет прокси,
    /// запас хранилищ исчерпан): до перемен можно заглядывать редко.
    @discardableResult
    func step() -> Bool {
        let t = now()
        stopRunsOfUnavailableProfiles()
        guard !mac.holds, (notBefore ?? .distantPast) <= t else { return true }
        guard enabled, !paused else { return !runs.isEmpty }
        guard online() else { return false }   // сеть вернётся — разбудит `pathMonitor`
        if let n = nextStartAt, n > t { return true }
        let rq = RobotQueue.shared
        // Вместе с ручными и расписанием — не больше `maxParallel` проходов.
        let manual = rq.runs.filter { !$0.auto && $0.state.isActive }.count
        guard activeCount < limit(), manual + activeCount < rq.maxParallel else { return true }
        // Ручные запуски и расписание — вне очереди: пока их проходы ждут места, автомат новых не ставит.
        guard !rq.runs.contains(where: { !$0.auto && $0.state == .queued }) else { return true }

        let personal = app.database.personalProfileID
        // Один прокси — один проход за раз (свои проходы и ручные).
        let busyProxies = rq.busyProxies.union(runs.keys.compactMap { app.profiles.profile($0)?.proxyID })
        // Очередь читается порцией; если в порции не нашлось, кого греть (первые тысячи ждут прокси), — читается дальше:
        // иначе профиль, вставший в очередь позже, не дождался бы никогда.
        var limit = Self.dueBatch
        var gone: [UUID] = []
        defer { if !gone.isEmpty { queue.remove(gone); changed() } }
        var soon = !runs.isEmpty   // кто-то идёт или ждёт только времени и свободного прокси
        var checked = Set<UUID>()
        while true {
            var due = queue.due(at: t, limit: limit)
            let full = due.count >= limit
            due.removeAll { checked.contains($0.profileID) }
            // Профиль, который человек открыл, нужен ему сейчас — он идёт первым.
            due = due.filter { isOpen($0.profileID) } + due.filter { !isOpen($0.profileID) }
            for e in due {
                checked.insert(e.profileID)
                guard let p = app.profiles.profile(e.profileID) else { gone.append(e.profileID); continue }
                if p.id == personal { gone.append(p.id); continue }
                guard p.state == .active, p.automation.warm else { continue }
                // Только через прокси: нет прокси — ждём, пока появится. Напрямую автомат не ходит никогда.
                guard let pid = p.proxyID, let proxy = app.proxies.proxy(pid) else { continue }
                guard t.timeIntervalSince(e.queuedAt) >= Self.startDelay else { soon = true; continue }
                guard !rq.isBusy(p.id), !ScenarioRunner.shared.worksIn(p.id), !busyProxies.contains(pid) else { soon = true; continue }
                // Запас WebKit на число разных профилей (`StoreBudget`): за порог автомат не идёт — ждёт перезапуска программы
                // или пока счёт обнулится сам. Профиль, уже открывавшийся в этом запуске, запаса не тратит.
                guard app.registry.canOpen(p.storeUUID) else { continue }
                launch(p, proxy: proxy, at: t)
                nextStartAt = t.addingTimeInterval(randomPause())
                return true
            }
            guard full, limit < Self.dueMost else { break }
            limit = min(limit * 8, Self.dueMost)
        }
        return soon
    }

    /// Сколько строк очереди читает один шаг сразу и самое большее (проверки ставят порцию меньше).
    nonisolated(unsafe) static var dueBatch = 5000
    static let dueMost = 320_000

    private var activeCount: Int { runs.values.filter { $0.state.isActive }.count }

    /// Профиль ушёл в архив или удаляется — его проход останавливается и возвращается в очередь ждать.
    private func stopRunsOfUnavailableProfiles() {
        for (id, run) in runs where app.profiles.profile(id)?.state != .active {
            run.stop(reason: String(localized: "Остановлен: профиль в архиве или удалён"), bySystem: true)
        }
    }

    /// Маршрут самостоятельного прохода: список по стране прокси, из него `sitesPerRun` случайных сайтов, темп «Обычно».
    static func route(country: String, pick: Int = sitesPerRun) -> RobotPreset {
        var preset = RobotRegion.preset(forCountries: country.isEmpty ? [] : [country], fallback: nil)
        preset.id = UUID()
        preset.urls = Array(preset.urls.shuffled().prefix(max(1, pick)))
        return preset
    }

    private func launch(_ p: Profile, proxy: ProxyRecord, at t: Date) {
        guard queue.setState(.run, id: p.id, at: t) else { return }
        guard let run = launcher(p.id, route(proxy)) else {
            queue.setState(.wait, id: p.id, at: t)
            return
        }
        runs[p.id] = run
        if !run.state.isActive {   // подменённый запуск в тестах мог закончиться сразу
            finished(run)
        } else {
            run.onAutoFinish = { [weak self] r in self?.finished(r) }
        }
        changed()
    }

    /// Итог прохода. Если состояние профиля уже сменили кнопкой (пауза, «Остановить») — ничего не трогаем.
    func finished(_ run: RobotRun) {
        let id = run.profileID
        if runs[id] === run { runs[id] = nil }
        defer { changed() }
        guard let e = queue.entry(id), e.state == .run else { return }
        let t = now()
        if run.state != .finished { noteBroken(run, at: t) }
        switch run.state {
        case .finished:
            queue.setState(.done, id: id, at: t)
            // Вместе с тем, что успели принести оборванные попытки: «Стереть прогрев» уберёт и их.
            log.add(profileID: id, kind: AutoActionKind.warmAuto, params: AutoWarmDone(sites: run.opened, cookies: max(0, run.cookieGain)),
                    undo: run.brought.merged(with: brokenBrought(id)), at: t)
            log.remove(profileID: id, kind: AutoActionKind.warmBroken)
        case .failed:
            switch run.failKind {
            case .noProxy, .proxyChanged, .profileGone, .none:
                // Прокси сняли или сменили: попытка не тратится, профиль ждёт (нового) прокси.
                queue.setState(.wait, id: id, at: t)
            case .proxyDead, .sites:
                guard online() else { queue.setState(.wait, id: id, at: t); return }   // нет интернета — попытка не тратится
                let delay = e.attempts < Self.retryDelays.count ? Self.retryDelays[e.attempts] : nil
                queue.recordFailure(id, error: run.failKind.rawValue, retryAt: delay.map { t.addingTimeInterval($0) }, at: t)
            }
        case .stopped:
            // Остановила программа (сменили прокси, архив) — снова ждать; остановил человек — «не прогревать».
            queue.setState(run.stoppedBySystem ? .wait : .off, id: id, at: t)
        case .queued, .running, .paused:
            break
        }
    }

    /// Оборванный или неудавшийся проход, который успел что-то принести, — строка в журнале «сделано само»:
    /// сколько сайтов пройдено и что осталось в профиле (вместе с прошлыми оборванными попытками).
    private func noteBroken(_ run: RobotRun, at t: Date) {
        let all = run.brought.merged(with: brokenBrought(run.profileID))
        guard run.visited > 0 || !(all.cookies ?? []).isEmpty else { return }
        let before: AutoWarmDone? = log.latest(profileID: run.profileID, kind: AutoActionKind.warmBroken)?.params()
        log.add(profileID: run.profileID, kind: AutoActionKind.warmBroken,
                params: AutoWarmDone(sites: run.opened + (before?.sites ?? 0), cookies: all.cookies?.count ?? 0), undo: all, at: t)
    }

    private func brokenBrought(_ id: UUID) -> WarmBrought? { log.latest(profileID: id, kind: AutoActionKind.warmBroken)?.undo() }

    /// Что принёс законченный прогрев профиля; nil — списка нет (запись старой версии или её срок вышел): отличить
    /// принесённое прогревом от положенного человеком нельзя.
    func brought(_ id: UUID) -> WarmBrought? {
        let b: WarmBrought? = log.latest(profileID: id, kind: AutoActionKind.warmAuto)?.undo()
        return b?.cookies == nil ? nil : b
    }

    // MARK: Кнопки

    /// «Приостановить»: идущие проходы останавливаются и возвращаются в очередь, новые не стартуют.
    func pause() {
        app.database.setSetting(AutomationSettingKey.autoWarmPaused, "1")
        let t = now()
        for (id, run) in runs {
            queue.setState(.wait, id: id, at: t)
            run.stop(reason: String(localized: "Остановлен: прогрев новых профилей приостановлен"), bySystem: true)
            noteBroken(run, at: t)
        }
        runs = [:]
        changed()
    }

    /// «Продолжить».
    func resume() {
        app.database.setSetting(AutomationSettingKey.autoWarmPaused, "0")
        nextStartAt = nil
        changed()
    }

    /// «Остановить» (идёт) и «Не прогревать» (в очереди): профиль сам больше не прогревается.
    func dontWarm(_ id: UUID) {
        let t = now()
        if queue.entry(id) == nil { queue.enqueue(id, at: t) }
        queue.setState(.off, id: id, at: t)
        if let run = runs[id] {
            runs[id] = nil
            run.stop(reason: String(localized: "Остановлен: прогрев этого профиля отменён"))
            noteBroken(run, at: t)
        }
        changed()
    }

    /// «Прогреть» и «Попробовать ещё раз»: профиль снова в очереди, попытки с нуля.
    func warm(_ id: UUID) {
        guard app.profiles.profile(id) != nil else { return }
        log.remove(profileID: id, kind: AutoActionKind.warmErased)
        queue.enqueue(id, at: now())
        changed()
    }

    /// «Не прогревать остальные»: все ждущие — «не прогревать»; идущие доходят до конца. Возвращает, сколько отменено.
    @discardableResult
    func cancelRest() -> Int {
        let t = now()
        let ids = queue.moveAll(from: .wait, to: .off, at: t)
        guard !ids.isEmpty else { return 0 }
        // Прошлое «Не прогревать остальные» ещё не возвращено — его профили остаются в том же «Вернуть».
        let q = queue
        let earlier = (log.latest(profileID: nil, kind: Self.kindCancelRest)?.undo() as AutoWarmCancelledUndo?)?.ids ?? []
        let all = earlier.filter { id in UUID(uuidString: id).map { q.state($0) == .off && !ids.contains($0) } ?? false } + ids.map(\.uuidString)
        log.add(profileID: nil, kind: Self.kindCancelRest, params: AutoWarmCancelled(count: all.count),
                undo: AutoWarmCancelledUndo(ids: all), at: t)
        changed()
        return ids.count
    }

    /// «Вернуть» после «Не прогревать остальные»: в очередь возвращаются те, кто с тех пор так и стоит «не прогревать».
    @discardableResult
    func undoCancelRest() -> Int {
        guard let a = log.latest(profileID: nil, kind: Self.kindCancelRest), let u: AutoWarmCancelledUndo = a.undo() else { return 0 }
        let q = queue
        let ids = u.ids.compactMap(UUID.init(uuidString:)).filter { q.state($0) == .off }
        let n = q.setState(.wait, ids: ids, at: now())
        log.markUndone(a.id, at: now())
        changed()
        return n
    }

    /// Сколько профилей отменено последним «Не прогревать остальные» (пока не возвращено).
    var cancelledRest: Int? {
        guard let a = log.latest(profileID: nil, kind: Self.kindCancelRest), let p: AutoWarmCancelled = a.params() else { return nil }
        return p.count
    }

    /// «Стереть прогрев» можно, только пока профиль прогрет сам, его ни разу не открывали (ни окном, ни мессенджерами)
    /// и известно, что именно прогрев принёс.
    func canErase(_ id: UUID) -> Bool {
        guard queue.state(id) == .done, let p = app.profiles.profile(id), p.state == .active, brought(id) != nil else { return false }
        return p.lastOpenedAt == nil && !isOpen(id) && !MessengersWindow.isOpen(profileID: id) && !RobotQueue.shared.isBusy(id)
    }

    /// «Стереть прогрев»: стирается только то, что принёс сам прогрев, — куки из его списка, если они с тех пор не
    /// менялись, и остальные данные сайтов прохода. Куки, которые человек положил сам (импорт, перенос, вход в мессенджер),
    /// и данные сайтов, где такие куки есть, остаются. Профиль — «не прогревать». false — стирать нельзя.
    @discardableResult
    func eraseWarm(_ id: UUID) async -> Bool {
        guard canErase(id), let mine = brought(id), let ctx = app.availableContext(.persistent(id)) else { return false }
        let store = ctx.store
        let marks = Set(mine.cookies ?? [])
        let all = await store.httpCookieStore.allCookies()
        let warm = all.filter { marks.contains(WarmBrought.mark($0)) }
        // Домены, где лежит не только принесённое прогревом: их данные сайта не трогаем.
        let foreign = all.filter { !marks.contains(WarmBrought.mark($0)) }.map { $0.domain.hasPrefix(".") ? String($0.domain.dropFirst()) : $0.domain }
        for c in warm { await store.httpCookieStore.deleteCookie(c) }
        var types = WKWebsiteDataStore.allWebsiteDataTypes()
        types.remove(WKWebsiteDataTypeCookies)
        let hosts = mine.hosts ?? []
        let records = await store.dataRecords(ofTypes: types).filter { r in
            let site = r.displayName
            return hosts.contains { WarmBrought.sameSite($0, site) } && !foreign.contains { WarmBrought.sameSite($0, site) }
        }
        if !records.isEmpty { await store.removeData(ofTypes: types, for: records) }
        // Пока стирали, профиль могли открыть — данные прогрева всё равно уже стёрты, состояние говорит как есть.
        let t = now()
        queue.setState(.off, id: id, at: t)
        log.remove(profileID: id, kind: AutoActionKind.warmAuto)
        log.remove(profileID: id, kind: AutoActionKind.warmBroken)
        log.add(profileID: id, kind: AutoActionKind.warmErased, params: AutoWarmErased(cookies: warm.count, kept: all.count - warm.count),
                undo: AutoWarmNoUndo(), at: t)
        changed()
        return true
    }

    // MARK: Строки для человека

    /// Строка прогрева в карточке профиля; nil — автомат этот профиль не трогает.
    func line(for id: UUID) -> AutoWarmLine? {
        guard let e = queue.entry(id), let p = app.profiles.profile(id) else { return nil }
        switch e.state {
        case .wait:
            if p.proxyID == nil {
                return AutoWarmLine(text: String(localized: "Прогреется, когда появится прокси"), button: .dontWarm)
            }
            if !enabled {
                return AutoWarmLine(text: String(localized: "Прогрев новых профилей выключен в настройках"), button: .dontWarm)
            }
            if paused {
                return AutoWarmLine(text: String(localized: "Прогрев новых профилей приостановлен"), button: .dontWarm)
            }
            if !app.registry.canOpen(p.storeUUID) {
                return AutoWarmLine(text: StoreBudget.warmWaits, button: .dontWarm)
            }
            if let next = e.nextAttemptAt, next > now() {
                let time = next.formatted(date: .omitted, time: .shortened)
                return AutoWarmLine(text: String(localized: "Прогрев не удался: \(Self.errorText(e.lastError)). Повтор в \(time)"), button: .dontWarm, isProblem: true)
            }
            // Перед ним — те, кто стоит раньше и кому есть через что идти (ждущие прокси место не занимают).
            let ahead = queue.entries(.wait).prefix { $0.profileID != id }.filter { app.profiles.profile($0.profileID)?.proxyID != nil }.count
            return AutoWarmLine(text: String(localized: "Прогреется сам — в очереди, перед ним: \(ahead)"), button: .dontWarm)
        case .run:
            let run = runs[id]
            return AutoWarmLine(text: String(localized: "Прогревается: \(run?.visited ?? 0) из \(CountWords.ofSites(run?.total ?? Self.sitesPerRun))"), button: .stop)
        case .done:
            let d: AutoWarmDone? = log.latest(profileID: id, kind: AutoActionKind.warmAuto)?.params()
            let text = d.map { String(localized: "Прогрет сам: \(CountWords.sites($0.sites)), куки +\($0.cookies)") } ?? String(localized: "Прогрет сам")
            return AutoWarmLine(text: text, button: canErase(id) ? .erase : nil)
        case .fail:
            return AutoWarmLine(text: String(localized: "Прогрев не удался: \(Self.errorText(e.lastError))") + leftover(id), button: .retry, isProblem: true)
        case .off:
            if let d: AutoWarmErased = log.latest(profileID: id, kind: AutoActionKind.warmErased)?.params() {
                // «Вернуть» у стирания нет — строка говорит, что сделано и что осталось.
                let text = d.kept > 0 ? String(localized: "Прогрев стёрт: куки −\(d.cookies). Остальное в профиле положено не прогревом и не тронуто (куки: \(d.kept))")
                                      : String(localized: "Прогрев стёрт: куки −\(d.cookies)")
                return AutoWarmLine(text: text, button: .warm)
            }
            return AutoWarmLine(text: String(localized: "Прогрев отменён для этого профиля") + leftover(id), button: .warm)
        }
    }

    /// Хвост строки про оборванный прогрев: что он успел оставить в профиле. Пусто — ничего не оставил.
    private func leftover(_ id: UUID) -> String {
        guard let d: AutoWarmDone = log.latest(profileID: id, kind: AutoActionKind.warmBroken)?.params(), d.sites > 0 else { return "" }
        return ". " + String(localized: "Пройдено сайтов: \(d.sites) — их куки остались в профиле")
    }

    /// Причина неудачи словами. В очереди хранится только короткий код (`RobotFailKind`).
    static func errorText(_ code: String) -> String {
        switch RobotFailKind(rawValue: code) {
        case .proxyDead: String(localized: "прокси не отвечает")
        case .sites: String(localized: "сайты не открываются")
        case .noProxy, .proxyChanged: String(localized: "у профиля нет прокси")
        default: String(localized: "прогрев прервался")
        }
    }

    /// Общая строка (раздел «Прогрев»): ход очереди и кнопки. nil — показывать нечего.
    func summary() -> AutoWarmSummary? {
        let c = queue.counts()
        let waiting = (c[.wait] ?? 0) + (c[.run] ?? 0)
        let finished = (c[.done] ?? 0) + (c[.fail] ?? 0)
        if waiting == 0 {
            if let n = cancelledRest { return AutoWarmSummary(text: String(localized: "Отменён прогрев профилей: \(n)"), state: .cancelled) }
            return nil
        }
        if !enabled {
            return AutoWarmSummary(text: String(localized: "Прогрев новых профилей выключен в настройках: ждут \(waiting)"), state: .disabled)
        }
        if paused {
            return AutoWarmSummary(text: String(localized: "Прогрев новых профилей приостановлен: осталось \(waiting)"), state: .paused)
        }
        if app.registry.isOverBudget, activeCount == 0 {
            return AutoWarmSummary(text: StoreBudget.warmWaits, state: .held)
        }
        return AutoWarmSummary(text: String(localized: "Прогрев новых профилей: \(finished) из \(finished + waiting)"), state: .running)
    }

    /// Нажатие кнопки строки карточки.
    func perform(_ button: AutoWarmLine.Button, profile id: UUID) {
        switch button {
        case .dontWarm, .stop: dontWarm(id)
        case .warm, .retry: warm(id)
        case .erase: Task { await eraseWarm(id) }
        }
    }
}

/// Строка «прогрев» в карточке профиля: текст и не больше одной кнопки.
struct AutoWarmLine: Equatable {
    enum Button: Equatable {
        case dontWarm, stop, warm, retry, erase

        var title: String {
            switch self {
            case .dontWarm: String(localized: "Не прогревать")
            case .stop: String(localized: "Остановить")
            case .warm: String(localized: "Прогреть")
            case .retry: String(localized: "Попробовать ещё раз")
            case .erase: String(localized: "Стереть прогрев")
            }
        }
    }

    var text: String
    var button: Button?
    var isProblem = false
}

/// Общая строка очереди самостоятельного прогрева.
struct AutoWarmSummary: Equatable {
    enum State: Equatable { case running, paused, disabled, cancelled, held }
    var text: String
    var state: State
}

/// Что показать в строке «Прогрет сам» (журнал «сделано само», вид `warm.auto`).
struct AutoWarmDone: Codable, Equatable { var sites: Int; var cookies: Int }
/// Запись журнала без данных для отмены: «Вернуть» у такого действия нет.
struct AutoWarmNoUndo: Codable, Equatable {}
/// Итог «Стереть прогрев»: сколько куки убрано и сколько осталось (положено не прогревом).
struct AutoWarmErased: Codable, Equatable { var cookies: Int; var kept: Int }

/// Что прогрев принёс в профиль — данные для «Стереть прогрев» (журнал «сделано само», поле отмены записи `warm.auto`).
/// Значений куки здесь нет: только имя, домен, путь и короткий отпечаток значения, чтобы заметить, что куку с тех пор меняли.
struct WarmBrought: Codable, Equatable, Sendable {
    /// Метки куки, которых до прохода в профиле не было. nil — список не вёлся (запись прежней версии).
    var cookies: [String]?
    /// Сайты, которые проход открыл.
    var hosts: [String]?

    static func key(_ c: HTTPCookie) -> String { c.name + "\t" + c.domain + "\t" + c.path }

    static func mark(_ c: HTTPCookie) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325   // FNV-1a: не для защиты, только «значение то же или другое»
        for b in c.value.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return key(c) + "\t" + String(h, radix: 36)
    }

    /// Адрес `host` относится к сайту `site` (как его называет WebKit в данных сайтов: основной домен).
    static func sameSite(_ host: String, _ site: String) -> Bool { host == site || host.hasSuffix("." + site) }

    func merged(with other: WarmBrought?) -> WarmBrought {
        guard let other else { return self }
        return WarmBrought(cookies: Array(Set((cookies ?? []) + (other.cookies ?? []))).sorted(),
                           hosts: Array(Set((hosts ?? []) + (other.hosts ?? []))).sorted())
    }
}
struct AutoWarmCancelled: Codable, Equatable { var count: Int }
struct AutoWarmCancelledUndo: Codable, Equatable { var ids: [String] }

extension Notification.Name {
    /// Очередь самостоятельного прогрева изменилась — строки в карточке и в разделе перечитываются.
    static let kabanAutoWarmChanged = Notification.Name("kaban.autowarm.changed")
}
