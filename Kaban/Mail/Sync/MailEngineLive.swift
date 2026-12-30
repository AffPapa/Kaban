// Почта: настоящий двигатель — собирает проход, очередь, проверку, таблицу сервисов и разбор списка за договором `MailEngine`.
// Главный поток получает только готовое: уведомление `.kabanMailChanged` и ответы на свои вопросы.
import Combine
import Foundation
import Network

/// Есть ли сеть. До первого ответа системы считается, что есть.
final class MailNetWatch: @unchecked Sendable {
    private let guardian = NSLock()
    private var value = true
    private var monitor: NWPathMonitor?

    var online: Bool { guardian.withLock { value } }

    func start() {
        guardian.lock()
        defer { guardian.unlock() }
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.guardian.withLock { self.value = path.status == .satisfied }
        }
        m.start(queue: .global(qos: .utility))
        monitor = m
    }

    func stop() {
        guardian.lock()
        defer { guardian.unlock() }
        monitor?.cancel()
        monitor = nil
        value = true
    }
}

/// Последнее известное занятие очереди: пишет очередь, читает главный поток.
final class MailActivityBox: @unchecked Sendable {
    private let guardian = NSLock()
    private var value = MailEngineActivity(running: 0, waiting: 0, lastRound: nil)
    var current: MailEngineActivity {
        get { guardian.withLock { value } }
        set { guardian.withLock { value = newValue } }
    }
}

@MainActor
final class MailEngineLive: MailEngine {
    /// Где хранится период обхода, минут.
    static let roundKey = "kaban.mail.roundMinutes"

    private let storage: MailStorage
    private let connect: MailConnect
    private let clock: any MailClock
    private let defaults: UserDefaults
    private let net = MailNetWatch()
    private let activityBox = MailActivityBox()
    private let watchesWeather: Bool
    let scheduler: MailScheduler
    private let syncEnv: MailSyncEnv
    /// Серверы, найденные пробой при проверке: домен → сервер. Только в памяти.
    private var probed: [String: String] = [:]
    private var bodyTasks: [MailMessageKey: Task<Data, any Error>] = [:]
    /// Подписки на «сменился прокси, профиль или список ящиков»: по ним очередь рвёт соединения, открытые по старому пути.
    private var routeWatch: [NSObjectProtocol] = []
    private var boxesWatch: AnyCancellable?
    private var routeCheckQueued = false

    /// - Parameter canRun: «можно ли сейчас в сеть»; `nil` — настоящее правило: Mac не спит и сеть есть.
    /// - Parameter routeMark: отметка пути ящика; меняется — соединения ящика открываются заново (`MailProxy.routeMark`).
    init(storage: MailStorage? = nil, connect: @escaping MailConnect = MailProxy.connect, clock: any MailClock = MailSystemClock(),
         defaults: UserDefaults = .standard, limits: MailLimits = MailLimits(), canRun: (@Sendable () async -> Bool)? = nil,
         routeMark: @escaping @MainActor (MailBox) -> String = MailProxy.routeMark) {
        let storage = storage ?? MailStorage.shared
        self.storage = storage
        self.connect = connect
        self.clock = clock
        self.defaults = defaults
        self.watchesWeather = canRun == nil
        let boxes = storage.boxes, retention = storage.retention, net = net, activityBox = activityBox
        var draft = MailSyncEnv(door: storage.door, connect: connect, now: { clock.now() })
        draft.alive = { id in await MainActor.run { boxes.syncBoxes().contains { $0.id == id } } }
        let syncEnv = draft
        self.syncEnv = syncEnv
        let env = MailSchedulerEnv(
            boxes: { await MainActor.run { boxes.syncBoxes() } },
            pass: { box in
                let (fresh, secret) = try await Self.entry(box.id, boxes)
                return try await MailSync.pass(fresh, password: secret, env: syncEnv)
            },
            watch: { box, wait, keepGoing, onChange in
                let session = try await Self.session(box.id, boxes, syncEnv)
                try await MailSync.watch(session, wait: wait, keepGoing: keepGoing, onChange: onChange)
            },
            setStatus: { statuses in await MainActor.run { try? boxes.syncSetStatus(statuses) } },
            changed: { await MainActor.run { NotificationCenter.default.post(name: .kabanMailChanged, object: nil) } },
            canRun: canRun ?? { await MainActor.run { !MacSleep.shared.holds } && net.online },
            retention: {
                let known = await MainActor.run { boxes.syncKnownBoxes() }
                await retention.run(now: clock.now(), knownBoxes: known)
            },
            activity: { activityBox.current = $0 },
            clock: clock,
            marks: { list in
                await MainActor.run {
                    Dictionary(list.map { ($0.id, routeMark($0) + "|" + String(boxes.syncPasswordMark($0.id))) }, uniquingKeysWith: { a, _ in a })
                }
            })
        scheduler = MailScheduler(env: env, limits: limits, roundMinutes: Self.storedRound(defaults))
    }

    /// Ящик как он записан сейчас и его пароль из Связки — на время одного входа. Ящика нет — работа отменяется.
    private nonisolated static func entry(_ id: UUID, _ boxes: MailBoxStore) async throws -> (MailBox, MailSecret) {
        let pair: (MailBox, MailSecret?)? = await MainActor.run {
            boxes.syncBoxes().first { $0.id == id }.map { ($0, boxes.syncPassword(for: id)) }
        }
        guard let pair else { throw CancellationError() }
        guard let secret = pair.1, !secret.isEmpty else { throw MailError(.wrongPassword, detail: "no saved password for this mailbox") }
        return (pair.0, secret)
    }

    /// Открытый сеанс ящика; пароль не переживает эту функцию.
    private nonisolated static func session(_ id: UUID, _ boxes: MailBoxStore, _ env: MailSyncEnv) async throws -> ImapSession {
        let (box, secret) = try await entry(id, boxes)
        return try await ImapSession.open(box, password: MailCheck.loginSecret(secret, box: box), connect: env.connect, timeouts: env.timeouts)
    }

    private static func storedRound(_ defaults: UserDefaults) -> Int {
        defaults.object(forKey: roundKey) == nil ? MailScheduler.defaultRound : MailScheduler.validRound(defaults.integer(forKey: roundKey))
    }

    // MARK: Договор

    func guess(address: String) -> MailServerGuess? {
        if let known = MailAutoconfig.guess(address: address) { return known }
        return probed[MailAutoconfig.domain(of: address)].map {
            MailServerGuess(service: .other, host: $0, port: MailRules.port, supported: true, needsAppPassword: false)
        }
    }

    func check(_ box: MailBox, password: MailSecret, progress: @escaping @MainActor (MailCheckProgress) -> Void) async -> MailError? {
        let connect = connect, now = clock.now()
        let outcome: MailCheck.Outcome
        do {
            outcome = try await scheduler.urgent(box) {
                await MailCheck.run(box, password: password, connect: connect, now: now) { progress($0) }
            }
        } catch {
            return MailError(.other, detail: "check was cancelled")
        }
        if outcome.error == nil, box.host.trimmingCharacters(in: .whitespaces).isEmpty, let host = outcome.host {
            probed[MailAutoconfig.domain(of: box.address)] = host
        }
        return outcome.error
    }

    func hint(for error: MailError, box: MailBox?) -> String { MailCheck.hint(for: error, box: box) }

    func parseBulk(_ text: String) -> [MailBulkLine] { MailBulkParse.parse(text) }

    func syncNow(_ boxes: [UUID]) {
        let scheduler = scheduler, ids = Set(boxes)
        Task { await scheduler.syncNowDetached(ids) }
    }

    func waitForCode(_ box: UUID) {
        let scheduler = scheduler
        Task { await scheduler.waitForCode(box) }
    }

    func body(_ key: MailMessageKey) async throws -> Data {
        // Обычный вход хранилища: при запертом Kaban он отвечает «заперто», и письмо не показывается.
        if let data = try await storage.bodies.read(key) { return data }
        if let running = bodyTasks[key] { return try await running.value }
        let boxes = storage.boxes, env = syncEnv, scheduler = scheduler
        let task = Task<Data, any Error> {
            let (box, _) = try await Self.entry(key.box, boxes)
            return try await scheduler.urgent(box) {
                let (fresh, secret) = try await Self.entry(key.box, boxes)
                return try await MailSync.fetchBody(key, box: fresh, password: secret, env: env)
            }
        }
        bodyTasks[key] = task
        defer { bodyTasks[key] = nil }
        do {
            let data = try await task.value
            NotificationCenter.default.post(name: .kabanMailChanged, object: nil)
            return data
        } catch is CancellationError {
            throw MailError(.other, detail: "mailbox was removed")
        }
    }

    var roundMinutes: Int {
        get { Self.storedRound(defaults) }
        set {
            let value = MailScheduler.validRound(newValue)
            defaults.set(value, forKey: Self.roundKey)
            let scheduler = scheduler
            Task { await scheduler.setRound(value) }
        }
    }

    var activity: MailEngineActivity { activityBox.current }

    func start() {
        if watchesWeather {
            MacSleep.shared.start()
            net.start()
        }
        let scheduler = scheduler
        Task { await scheduler.start() }
        watchRoutes()
    }

    /// Прокси сменили, удалили или он перестал отвечать; профилю дали другой прокси; ящик поправили или удалили; сменили
    /// пароль — очередь сразу сверяет пути и рвёт соединения, открытые по-старому. Сама сверка дешёвая, повторы склеиваются.
    private func watchRoutes() {
        guard routeWatch.isEmpty else { return }
        let names: [Notification.Name] = [.kabanProxiesChanged, .kabanProxyDeleted, .kabanProfilesChanged, .kabanProxyGateChanged]
        routeWatch = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.routesMayHaveChanged() }
            }
        }
        boxesWatch = storage.boxes.$revision.dropFirst().sink { [weak self] _ in self?.routesMayHaveChanged() }
    }

    /// Сверить пути ящиков сейчас (см. `watchRoutes`).
    func routesMayHaveChanged() {
        guard !routeCheckQueued else { return }
        routeCheckQueued = true
        let scheduler = scheduler
        Task { [weak self] in
            self?.routeCheckQueued = false
            await scheduler.routesChanged()
        }
    }

    func stop() {
        routeWatch.forEach { NotificationCenter.default.removeObserver($0) }
        routeWatch = []
        boxesWatch = nil
        net.stop()
        let scheduler = scheduler
        Task { await scheduler.stop() }
    }
}
