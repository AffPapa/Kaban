// Почта: очередь для сотен ящиков. Пределы соединений, паузы между входами, обход раз в N минут, повторы при обрыве связи,
// постоянное ожидание писем у немногих ящиков, суточная уборка. Сама сеть и диск — снаружи, через `MailSchedulerEnv`:
// очередь только решает, кому и когда идти. Время — через «часы», чтобы проверки не ждали по-настоящему.
import Foundation

/// «Часы» очереди.
protocol MailClock: Sendable {
    func now() -> Date
    func sleep(_ seconds: TimeInterval) async throws
}

struct MailSystemClock: MailClock {
    func now() -> Date { Date() }
    func sleep(_ seconds: TimeInterval) async throws { try await Task.sleep(for: .seconds(max(seconds, 0))) }
}

/// Пределы очереди (проект, «Очередь для сотен ящиков»).
struct MailLimits: Sendable {
    /// Одновременных соединений всего и на один сервис.
    var total = 6
    var perService = 2
    /// Пауза между входами в один сервис, секунд.
    var loginPause: ClosedRange<TimeInterval> = 1...2
    /// Сколько ящиков держат постоянное ожидание писем.
    var idleBoxes = 10
    /// Через сколько секунд ожидание открывается заново.
    var idleReopen: ClosedRange<TimeInterval> = 600...900
    /// «Жду код»: сколько держать ящик и как часто перечитывать его целиком (код мог упасть в спам).
    var waitCode: TimeInterval = 600
    var waitCodePoll: TimeInterval = 60
    /// Повтор после обрыва связи: первая пауза и потолок, секунд. Каждая неудача удваивает паузу.
    var backoffFirst: TimeInterval = 60
    var backoffMax: TimeInterval = 3600
    /// Пауза перед новой попыткой открыть ожидание после сбоя.
    var idleRetry: TimeInterval = 120
    /// «Проверить сейчас» у ящика с ошибкой входа: не чаще, чем раз в столько секунд (повторы входа блокируют ящик у сервиса).
    var askedLoginPause: TimeInterval = MailRules.loginRecheckPause
    /// Как часто очередь смотрит, не пора ли что-то делать.
    var tick: TimeInterval = 15
    /// Уборка раз в сутки.
    var retention: TimeInterval = 86400
    /// Состояния ящиков пишутся пачкой такого размера (каждая запись — запись файла списка).
    var statusBatch = 25
}

/// Всё, чем очередь касается мира.
struct MailSchedulerEnv: Sendable {
    typealias Wait = @Sendable () -> TimeInterval
    typealias Ask = @Sendable () async -> Bool
    typealias Tell = @Sendable () async -> Void

    /// Ящики прямо сейчас (и при запертом Kaban).
    var boxes: @Sendable () async -> [MailBox]
    /// Один проход по ящику. Пароль берёт сама, на время прохода.
    var pass: @Sendable (MailBox) async throws -> MailSyncReport
    /// Постоянное ожидание писем у ящика; возвращается, когда `keepGoing` ответит «нет».
    var watch: @Sendable (MailBox, @escaping Wait, @escaping Ask, @escaping Tell) async throws -> Void
    /// Записать состояния ящиков одной записью.
    var setStatus: @Sendable ([UUID: MailBoxStatus]) async -> Void
    /// Экрану пора перечитать (уведомление на главном потоке).
    var changed: Tell
    /// Можно ли сейчас ходить в сеть: Mac не спит, сеть есть.
    var canRun: Ask
    /// Суточная уборка хранилища.
    var retention: Tell
    /// Чем занята очередь — для строки состояния.
    var activity: @Sendable (MailEngineActivity) -> Void
    var clock: any MailClock
    var random: @Sendable (ClosedRange<TimeInterval>) -> TimeInterval = { .random(in: $0) }
    /// Отметки пути ящиков прямо сейчас: через что ящик пошёл бы (прокси профиля, напрямую, отказ) и какой у него пароль.
    /// Отметка сменилась — все соединения ящика рвутся и открываются заново по правилу `MailProxy.route`.
    /// Только в памяти: в журнал и на диск отметка не попадает.
    var marks: @Sendable ([MailBox]) async -> [UUID: String] = { _ in [:] }
}

actor MailScheduler {
    static let roundChoices = [0, 5, 10, 15, 30]
    static let defaultRound = 10
    /// Годное значение периода обхода; иное — по умолчанию.
    static func validRound(_ minutes: Int) -> Int { roundChoices.contains(minutes) ? minutes : defaultRound }

    /// По кому идут пределы «на сервис»: Gmail, Яндекс, а у «другого» — сервер.
    static func serviceKey(_ box: MailBox) -> String {
        if box.service != .other { return box.service.rawValue }
        let host = box.host.lowercased()
        return host.isEmpty ? MailAutoconfig.domain(of: box.address) : host
    }

    private enum Kind { case round, manual, asked(Set<UUID>), retries(Set<UUID>), news(Set<UUID>) }
    /// Чем кончился проход: записан итог; ошибка ждёт человека (повторять вход нельзя); итог отброшен (ящик удалён,
    /// сменился путь или пароль, очередь остановлена).
    private enum Outcome { case done, waitsForHuman, dropped }
    private struct Urgent {
        var box: MailBox
        var mark: String
        var cancel: @Sendable () -> Void
    }
    private struct Waiter {
        var id: UInt64
        var service: String
        var cont: CheckedContinuation<Bool, Never>
    }
    private struct Retry {
        var failures: Int
        var at: Date
    }

    private let env: MailSchedulerEnv
    private let limits: MailLimits
    private var roundMinutes: Int

    private var running = 0
    private var perService: [String: Int] = [:]
    private var nextLogin: [String: Date] = [:]
    private var waiters: [Waiter] = []
    private var counter: UInt64 = 0
    private var inFlight: Set<UUID> = []
    /// Идущие проходы и отметка пути, по которой каждый начат: сменилась — проход обрывается, итог не пишется.
    private var passTasks: [UUID: Task<MailSyncReport, any Error>] = [:]
    private var passMarks: [UUID: String] = [:]
    /// Ящики, в которые надо сходить ещё раз сразу после идущего прохода: пришло известие о письме, человек попросил
    /// проверить или проход оборван сменой пути.
    private var again: Set<UUID> = []
    /// Срочные работы (тело письма, проверка) — чтобы оборвать их при смене пути.
    private var urgentTasks: [UInt64: Urgent] = [:]
    private var retry: [UUID: Retry] = [:]
    private var pending: [UUID: MailBoxStatus] = [:]
    private var pendingNews = false

    private var stopped = true
    private var loop: Task<Void, Never>?
    private var roundTask: Task<Void, Never>?
    private var side: [UInt64: Task<Void, Never>] = [:]
    private var lastRoundStart: Date?
    private var lastRound: Date?
    private var lastRetention: Date?

    private var idle: [UUID: Task<Void, Never>] = [:]
    /// По каким данным ящика открыто его ожидание (`idlePath`).
    private var idlePaths: [UUID: String] = [:]
    private var idleWanted: Set<UUID> = []
    private var idleRetryAt: [UUID: Date] = [:]
    /// Сколько раз подряд ожидание ящика сорвалось из-за связи: пауза перед новой попыткой растёт.
    private var idleFailures: [UUID: Int] = [:]
    /// Ожидание ящика сорвалось на входе, сертификате или «слишком много попыток»: заново не открывается, пока человек
    /// сам не попросит проверить ящик или вход не удастся.
    private var idleHeld: Set<UUID> = []
    /// Когда человек в последний раз просил проверить ящик с ошибкой входа.
    private var askedLoginAt: [UUID: Date] = [:]
    private var noIdle: Set<UUID> = []
    private var waitCode: [UUID: Date] = [:]
    private var lastPoll: [UUID: Date] = [:]

    init(env: MailSchedulerEnv, limits: MailLimits = MailLimits(), roundMinutes: Int = MailScheduler.defaultRound) {
        self.env = env
        self.limits = limits
        self.roundMinutes = Self.validRound(roundMinutes)
    }

    // MARK: Снаружи

    /// - Parameter loop: false — без своего хода часов: `tick` зовёт тот, кто запустил (проверки).
    func start(loop runsLoop: Bool = true) {
        guard stopped else { return }
        stopped = false
        guard runsLoop else { return }
        let clock = env.clock, pause = limits.tick
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                do { try await clock.sleep(pause) } catch { return }
            }
        }
    }

    func stop() {
        stopped = true
        loop?.cancel()
        loop = nil
        roundTask?.cancel()
        roundTask = nil
        for t in side.values { t.cancel() }
        side = [:]
        for t in idle.values { t.cancel() }
        idle = [:]
        idleWanted = []
        let waiting = waiters
        waiters = []
        for w in waiting { w.cont.resume(returning: false) }
        publish()
    }

    func setRound(_ minutes: Int) { roundMinutes = Self.validRound(minutes) }

    /// «Проверить сейчас»: без ожидания обхода, но с теми же пределами. Пустой набор — все ящики, кроме ждущих исправления;
    /// названный ящик проверяется в любом состоянии — человек просил именно его.
    func syncNow(_ ids: Set<UUID>) async {
        await runRound(ids.isEmpty ? .manual : .asked(ids))
    }

    /// То же, не дожидаясь конца.
    func syncNowDetached(_ ids: Set<UUID>) {
        spawn { await $0.syncNow(ids) }
    }

    /// «Жду код»: ящик сразу перечитывается и 10 минут держит постоянное ожидание.
    func waitForCode(_ box: UUID) async {
        let now = env.clock.now()
        waitCode[box] = now.addingTimeInterval(limits.waitCode)
        lastPoll[box] = now
        idleRetryAt[box] = nil
        idleFailures[box] = nil
        await runRound(.asked([box]))
        await refreshIdle()
    }

    /// Занять место в очереди под срочную работу с ящиком (тело письма, проверка) — с теми же пределами и паузами.
    func urgent<T: Sendable>(_ box: MailBox, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let service = Self.serviceKey(box)
        guard await acquire(service, urgent: true) else { throw CancellationError() }
        defer { release(service) }
        let mark = await mark(box)
        counter += 1
        let id = counter
        let task = Task { try await work() }
        urgentTasks[id] = Urgent(box: box, mark: mark, cancel: { task.cancel() })
        defer { urgentTasks[id] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// Сменился прокси профиля, сам профиль, согласие «напрямую», сервер или пароль ящика, либо ящик удалили.
    /// Все соединения, открытые по прежнему пути (ожидание писем, идущий проход, тело письма), рвутся сразу; ожидание и
    /// проход открываются заново — уже по правилу `MailProxy.route` для новых данных (нет прокси и нет согласия
    /// «напрямую» — соединения не будет вовсе).
    func routesChanged() async {
        guard !stopped else { return }
        let all = await env.boxes()
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let busy = passMarks.keys.compactMap { byID[$0] } + urgentTasks.values.map { byID[$0.box.id] ?? $0.box }
        let marks = busy.isEmpty ? [:] : await env.marks(busy)
        for (id, task) in passTasks {
            guard let box = byID[id] else { task.cancel(); continue }
            if Self.fullMark(box, marks) != passMarks[id] { task.cancel() }
        }
        for u in urgentTasks.values where Self.fullMark(byID[u.box.id] ?? u.box, marks) != u.mark { u.cancel() }
        await refreshIdle()
    }

    var snapshot: MailEngineActivity { MailEngineActivity(running: running, waiting: waiters.count, lastRound: lastRound) }
    /// Сколько ящиков держат постоянное ожидание.
    var idleCount: Int { idle.count }

    // MARK: Ход часов

    /// Один взгляд очереди: уборка, постоянное ожидание, обход или повторы. Mac спит или сети нет — ничего.
    func tick() async {
        guard !stopped, await env.canRun() else { return }
        let now = env.clock.now()
        if lastRetention.map({ now.timeIntervalSince($0) >= limits.retention }) ?? true {
            lastRetention = now
            await env.retention()
        }
        await refreshIdle()
        guard roundTask == nil, roundMinutes > 0 else { return }
        if lastRoundStart.map({ now.timeIntervalSince($0) >= Double(roundMinutes) * 60 }) ?? true {
            lastRoundStart = now
            roundTask = Task { [weak self] in
                await self?.runRound(.round)
                await self?.roundFinished()
            }
        } else {
            let due = Set(retry.filter { $0.value.at <= now }.keys)
            guard !due.isEmpty else { return }
            roundTask = Task { [weak self] in
                await self?.runRound(.retries(due))
                await self?.roundFinished()
            }
        }
    }

    private func roundFinished() { roundTask = nil }

    /// Дождаться конца идущего обхода (для проверок).
    func settle() async {
        await roundTask?.value
        for t in side.values { await t.value }
    }

    // MARK: Обход

    private func runRound(_ kind: Kind) async {
        guard await env.canRun() else { return }
        let all = await env.boxes()
        let now = env.clock.now()
        let known = Set(all.map(\.id))
        retry = retry.filter { known.contains($0.key) }
        let list: [MailBox]
        var urgent = false
        switch kind {
        case .round: list = all.filter { eligible($0, now: now, manual: false) }
        case .manual: (list, urgent) = (all.filter { eligible($0, now: now, manual: true) }, true)
        case .asked(let ids):
            (list, urgent) = (all.filter { ids.contains($0.id) && allowsAsked($0, now: now) }, true)
            idleHeld.subtract(list.map(\.id))   // человек попросил сам: ожидание можно открыть снова
        case .retries(let ids), .news(let ids): list = all.filter { ids.contains($0.id) && eligible($0, now: now, manual: false) }
        }
        let isUrgent = urgent
        // Известие о новом письме не теряется, даже если в ящике уже идёт проход: он повторится сразу после.
        let rerun = if case .news = kind { true } else { false }
        await withTaskGroup(of: Void.self) { group in
            for box in list { group.addTask { await self.syncOne(box, urgent: isUrgent, rerun: rerun) } }
        }
        await flush()
        if case .round = kind { lastRound = env.clock.now() }
        if case .manual = kind { lastRound = env.clock.now() }
        publish()
    }

    /// Идти ли в ящик самой очереди. Ошибка входа, сертификат и «слишком много попыток» ждут человека: повторы входа
    /// блокируют ящик у сервиса. Обрыв связи и прокси повторяются с растущей паузой. Отказ без сети («нет согласия
    /// напрямую», иной порт) и прочие отказы сервера на команду пробуются снова с той же паузой: вход при этом не страдает.
    private func eligible(_ box: MailBox, now: Date, manual: Bool) -> Bool {
        let due = manual || (retry[box.id]?.at ?? .distantPast) <= now
        switch box.status.state {
        case .unchecked, .working: return true
        case .offline, .proxyDown: return due
        case .stopped:
            guard let reason = box.status.reason?.reason, reason == .other || reason == .directNotAllowed else { return false }
            return due
        case .loginFailed: return false
        }
    }

    /// Ждёт ли ошибка человека: повтор входа сам по себе блокирует ящик у сервиса.
    static func waitsForHuman(_ reason: MailError.Reason) -> Bool {
        MailBoxState.after(reason) == .loginFailed || reason == .tooManyAttempts || reason == .certificate
    }

    /// «Проверить сейчас» по названному ящику. Ящик с ошибкой входа проверяется не чаще раза в `askedLoginPause`:
    /// частые нажатия — это частые неудачные входы.
    private func allowsAsked(_ box: MailBox, now: Date) -> Bool {
        guard let reason = box.status.reason?.reason, box.status.state.isBroken, Self.waitsForHuman(reason) else { return true }
        if let last = askedLoginAt[box.id], now.timeIntervalSince(last) < limits.askedLoginPause, now >= last { return false }
        askedLoginAt[box.id] = now
        return true
    }

    private func syncOne(_ box: MailBox, urgent: Bool, rerun: Bool = false) async {
        guard !inFlight.contains(box.id) else {
            // В ящике уже идёт проход. Просьба человека и известие о письме не пропадают: проход повторится.
            if urgent || rerun { again.insert(box.id) }
            return
        }
        inFlight.insert(box.id)
        let service = Self.serviceKey(box)
        guard await acquire(service, urgent: urgent) else {
            inFlight.remove(box.id)
            return
        }
        let outcome: Outcome = Task.isCancelled ? .dropped : await runPass(box)
        release(service)
        inFlight.remove(box.id)
        if pending.count >= limits.statusBatch { await flush() }
        // Повтор: только если прошлый проход не упёрся в ошибку, которая ждёт человека (повтор входа блокирует ящик).
        guard again.remove(box.id) != nil, outcome != .waitsForHuman, !Task.isCancelled,
              let fresh = await env.boxes().first(where: { $0.id == box.id }) else { return }
        await syncOne(fresh, urgent: urgent)
    }

    /// Один проход с местом в очереди. Итог пишется, только если ящик на месте, а его путь и пароль те же, что в начале:
    /// старый проход не перетирает состояние ящика, который за это время исправили, и ничего не пишет об удалённом.
    private func runPass(_ box: MailBox) async -> Outcome {
        let mark = await mark(box)
        guard !Task.isCancelled else { return .dropped }
        let pass = env.pass
        let task = Task { try await pass(box) }
        passTasks[box.id] = task
        passMarks[box.id] = mark
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        passTasks[box.id] = nil
        passMarks[box.id] = nil
        guard !Task.isCancelled else { return .dropped }
        guard let fresh = await env.boxes().first(where: { $0.id == box.id }) else { return .dropped }
        let freshMark = await self.mark(fresh)
        if task.isCancelled || freshMark != mark {
            again.insert(box.id)   // путь или пароль сменились: сразу новый проход, уже по новым данным
            return .dropped
        }
        switch result {
        case .success(let report):
            retry[box.id] = nil
            idleHeld.remove(box.id)
            askedLoginAt[box.id] = nil
            pending[box.id] = MailBoxStatus(.working, checkedAt: env.clock.now())
            if report.hasChanges || box.status.state != .working { pendingNews = true }
            return .done
        case .failure(let error):
            // Не о ящике: сбой хранилища, отмена. Состояние не трогаем.
            guard let e = error as? MailError else { return .done }
            let now = env.clock.now()
            // Ответ сервера не разобрался: ящик не встаёт молча — причина видна в списке, повтор с растущей паузой.
            let unread = e.reason == .parseFailed ? MailBoxStatus(.offline, reason: e, checkedAt: now) : nil
            guard let status = MailBoxStatus.failed(e, at: now) ?? unread else { return .done }
            if status.state != .loginFailed {
                let failures = (retry[box.id]?.failures ?? 0) + 1
                let pause = min(limits.backoffFirst * pow(2, Double(min(failures - 1, 20))), limits.backoffMax)
                retry[box.id] = Retry(failures: failures, at: now.addingTimeInterval(pause))
            } else {
                retry[box.id] = nil
            }
            pending[box.id] = status
            if status.state != box.status.state || status.reason?.reason != box.status.reason?.reason { pendingNews = true }
            return Self.waitsForHuman(e.reason) ? .waitsForHuman : .done
        }
    }

    /// Отметка пути ящика: данные самого ящика и то, что знает о его профиле, прокси и пароле мир (`env.marks`).
    private func mark(_ box: MailBox) async -> String { Self.fullMark(box, await env.marks([box])) }

    static func fullMark(_ box: MailBox, _ marks: [UUID: String]) -> String { idlePath(box) + "|" + (marks[box.id] ?? "") }

    /// Через сколько секунд очередь снова пойдёт в ящик после неудач; `nil` — повтора не ждёт.
    func retryDelay(_ box: UUID) -> TimeInterval? {
        retry[box].map { $0.at.timeIntervalSince(env.clock.now()) }
    }

    private func flush() async {
        guard !pending.isEmpty || pendingNews else { return }
        let batch = pending
        let news = pendingNews
        pending = [:]
        pendingNews = false
        if !batch.isEmpty { await env.setStatus(batch) }
        if news { await env.changed() }
    }

    // MARK: Места

    private func free(_ service: String) -> Bool { running < limits.total && (perService[service] ?? 0) < limits.perService }

    private func take(_ service: String) {
        running += 1
        perService[service, default: 0] += 1
    }

    private func acquire(_ service: String, urgent: Bool) async -> Bool {
        if free(service) {
            take(service)
        } else {
            counter += 1
            let id = counter
            let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                let w = Waiter(id: id, service: service, cont: c)
                if urgent { waiters.insert(w, at: 0) } else { waiters.append(w) }
                publish()
            }
            guard ok else { return false }
        }
        publish()
        await loginPause(service)
        return true
    }

    /// Пауза между входами в один сервис: каждый вход занимает своё время вперёд.
    private func loginPause(_ service: String) async {
        let now = env.clock.now()
        let at = max(now, nextLogin[service] ?? now)
        nextLogin[service] = at.addingTimeInterval(env.random(limits.loginPause))
        if at > now { try? await env.clock.sleep(at.timeIntervalSince(now)) }
    }

    private func release(_ service: String) {
        running -= 1
        perService[service, default: 1] -= 1
        var i = 0
        while i < waiters.count, running < limits.total {
            if free(waiters[i].service) {
                let w = waiters.remove(at: i)
                take(w.service)
                w.cont.resume(returning: true)
            } else {
                i += 1
            }
        }
        publish()
    }

    private func publish() { env.activity(snapshot) }

    private func spawn(_ work: @escaping @Sendable (MailScheduler) async -> Void) {
        counter += 1
        let id = counter
        side[id] = Task { [weak self] in
            guard let self else { return }
            await work(self)
            await self.sideDone(id)
        }
    }

    private func sideDone(_ id: UInt64) { side[id] = nil }

    // MARK: Постоянное ожидание

    /// Кто держит ожидание: сначала «Жду код», потом закреплённые, всего не больше предела. Сломанные ящики не ждут.
    private func refreshIdle() async {
        let now = env.clock.now()
        waitCode = waitCode.filter { $0.value > now }
        lastPoll = lastPoll.filter { waitCode[$0.key] != nil }
        let all = await env.boxes()
        let live = all.filter { !$0.status.state.isBroken }
        let wanted = Array((live.filter { waitCode[$0.id] != nil } + live.filter { $0.isPinned && waitCode[$0.id] == nil }).prefix(limits.idleBoxes))
        idleWanted = Set(wanted.map(\.id))
        // Ожидание держит соединение, открытое по прежним данным ящика. Сменили профиль, согласие «напрямую» или сервер —
        // старое соединение закрывается, новое открывается уже по правилу `MailProxy.route` для новых данных.
        // То же — когда у профиля сменили или удалили сам прокси, а данные ящика прежние (`env.marks`).
        let marks = wanted.isEmpty ? [:] : await env.marks(wanted)
        let paths = Dictionary(wanted.map { ($0.id, Self.fullMark($0, marks)) }, uniquingKeysWith: { a, _ in a })
        // Ящик удалён посреди прохода — проход обрывается: письма удалённого ящика на диск не пишутся.
        let known = Set(all.map(\.id))
        for (id, task) in passTasks where !known.contains(id) { task.cancel() }
        for (id, task) in idle where !idleWanted.contains(id) || idlePaths[id] != paths[id] {
            task.cancel()
            idle[id] = nil
            idlePaths[id] = nil
        }
        guard !stopped else { return }
        idleHeld.formIntersection(known)
        for box in wanted where idle[box.id] == nil && !noIdle.contains(box.id) && !idleHeld.contains(box.id)
            && (idleRetryAt[box.id] ?? .distantPast) <= now {
            idlePaths[box.id] = paths[box.id]
            idle[box.id] = Task { [weak self] in await self?.idleLoop(box) }
        }
        // «Жду код»: раз в минуту ящик перечитывается целиком — ожидание следит только за «Входящими», а код мог упасть в спам.
        let due = Set(waitCode.keys.filter { now.timeIntervalSince(lastPoll[$0] ?? .distantPast) >= limits.waitCodePoll })
        if !due.isEmpty {
            for id in due { lastPoll[id] = now }
            spawn { await $0.runRound(.retries(due)) }
        }
    }

    /// Чем задан путь соединения ящика: поменялось — ожидание открывается заново.
    static func idlePath(_ box: MailBox) -> String {
        "\(box.profileID?.uuidString ?? "-")|\(box.allowsDirect)|\(box.host)|\(box.port)|\(box.address)|\(box.login ?? "")"
    }

    private func idleLoop(_ box: MailBox) async {
        await loginPause(Self.serviceKey(box))
        let range = limits.idleReopen, random = env.random
        let began = env.clock.now()
        do {
            try await env.watch(box, { random(range) }, { [weak self] in await self?.keepsIdle(box.id) ?? false }, { [weak self] in
                await self?.runRound(.news([box.id]))
            })
            idleFailures[box.id] = nil
        } catch is MailNoIdleError {
            noIdle.insert(box.id)
        } catch let e as MailError {
            await idleFailed(box, e, began: began)
        } catch {
            idleRetryLater(box.id, began: began)
        }
        if !Task.isCancelled { idle[box.id] = nil }
    }

    /// Ожидание сорвалось. Ошибка — это состояние ящика, как после обычного прохода: отказ входа, сертификат,
    /// «слишком много попыток» и отказ без сети записываются ящику, и ожидание само заново не открывается
    /// (иначе при обходе «только вручную» это сотни неудачных входов в сутки — сервис заблокирует ящик).
    /// Обрыв связи и прокси — повтор с растущей паузой; состояние ящику ставит обычный проход.
    private func idleFailed(_ box: MailBox, _ error: MailError, began: Date) async {
        guard !Task.isCancelled else { return }
        let now = env.clock.now()
        guard let status = MailBoxStatus.failed(error, at: now), !status.state.retriesItself else {
            idleRetryLater(box.id, began: began)
            return
        }
        if Self.waitsForHuman(error.reason) { idleHeld.insert(box.id) }
        retry[box.id] = nil
        pending[box.id] = status
        pendingNews = true
        await flush()
        publish()
    }

    /// Новая попытка открыть ожидание — позже; каждый срыв подряд удваивает паузу (до потолка повторов).
    /// Ожидание, которое прожило дольше паузы, считается удачным: счёт срывов начинается заново.
    private func idleRetryLater(_ id: UUID, began: Date) {
        let now = env.clock.now()
        let failures = now.timeIntervalSince(began) > limits.idleRetry ? 1 : (idleFailures[id] ?? 0) + 1
        idleFailures[id] = failures
        let pause = min(limits.idleRetry * pow(2, Double(min(failures - 1, 20))), limits.backoffMax)
        idleRetryAt[id] = now.addingTimeInterval(pause)
    }

    private func keepsIdle(_ id: UUID) async -> Bool {
        guard !stopped, idleWanted.contains(id) else { return false }
        return await env.canRun()
    }
}
