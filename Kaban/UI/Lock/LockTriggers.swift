import AppKit

/// Когда Kaban запирается сам: блокировка экрана, заставка, сон Mac, смена пользователя и бездействие.
/// Источники событий подставляются (`workspace`, `distributed`, `clock`) — в проверках свои, системные не трогаются.
@MainActor
final class LockTriggers: NSObject {
    /// Системные события блокировки экрана и заставки (приходят всем программам).
    static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    static let screenSaverStarted = Notification.Name("com.apple.screensaver.didstart")

    private let workspace: NotificationCenter?
    private let distributed: NotificationCenter?
    var clock: IdleClock
    private let fire: @MainActor (KabanLock.Reason) -> Void
    private var started = false
    private var timer: Timer?
    /// Kaban заперт: запирать уже нечего, таймер бездействия стоит до отпирания.
    var isLocked = false {
        didSet { if isLocked != oldValue { refresh() } }
    }

    init(workspace: NotificationCenter?, distributed: NotificationCenter?, clock: IdleClock, fire: @escaping @MainActor (KabanLock.Reason) -> Void) {
        self.workspace = workspace
        self.distributed = distributed
        self.clock = clock
        self.fire = fire
    }

    /// Настоящие источники. Под проверками — никаких: сон или блокировка экрана на Mac, где идёт прогон, тесты не трогают.
    static func system(fire: @escaping @MainActor (KabanLock.Reason) -> Void) -> LockTriggers {
        if KabanLock.isUnderChecks { return LockTriggers(workspace: nil, distributed: nil, clock: NeverIdleClock(), fire: fire) }
        return LockTriggers(workspace: NSWorkspace.shared.notificationCenter, distributed: DistributedNotificationCenter.default(),
                            clock: SystemIdleClock(), fire: fire)
    }

    func start() {
        guard !started else { return }
        started = true
        if let workspace {
            workspace.addObserver(self, selector: #selector(sleeping(_:)), name: NSWorkspace.willSleepNotification, object: nil)
            workspace.addObserver(self, selector: #selector(sleeping(_:)), name: NSWorkspace.screensDidSleepNotification, object: nil)
            workspace.addObserver(self, selector: #selector(userSwitched(_:)), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        }
        if let distributed {
            for name in [Self.screenLocked, Self.screenSaverStarted] {
                if let d = distributed as? DistributedNotificationCenter {
                    // Сразу, а не «когда Kaban снова станет активным»: запираемся в момент блокировки экрана.
                    d.addObserver(self, selector: #selector(screenLocked(_:)), name: name, object: nil, suspensionBehavior: .deliverImmediately)
                } else {
                    distributed.addObserver(self, selector: #selector(screenLocked(_:)), name: name, object: nil)
                }
            }
        }
        refresh()
    }

    func stop() {
        workspace?.removeObserver(self)
        distributed?.removeObserver(self)
        timer?.invalidate()
        timer = nil
        started = false
    }

    /// Настройки замка изменились, Kaban заперли или отперли: таймер бездействия идёт, только когда он нужен.
    func refresh() {
        let needed = started && workspace != nil && (LockSettings.isEnabled || LockSettings.settingsUnreadable()) && LockSettings.idleMinutes > 0 && !isLocked
        if needed, timer == nil {
            timer = .common(LockPolicy.idleCheckEvery, slack: 5) { [weak self] in self?.idleTick() }
        } else if !needed, let t = timer {
            t.invalidate()
            timer = nil
        }
    }

    var isWatchingIdle: Bool { timer != nil }

    /// Сверка бездействия (по таймеру; в проверках — напрямую).
    func idleTick() {
        guard LockSettings.isEnabled || LockSettings.settingsUnreadable() else { return }
        if LockPolicy.idleExpired(idleSeconds: clock.idleSeconds(), minutes: LockSettings.idleMinutes) { fire(.idle) }
    }

    @objc nonisolated private func sleeping(_ n: Notification) { deliver(.sleep) }
    @objc nonisolated private func userSwitched(_ n: Notification) { deliver(.userSwitch) }
    @objc nonisolated private func screenLocked(_ n: Notification) { deliver(.screenLock) }

    /// События приходят на главном потоке; если нет — переносим туда.
    nonisolated private func deliver(_ reason: KabanLock.Reason) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { fire(reason) }
        } else {
            Task { @MainActor [weak self] in self?.fire(reason) }
        }
    }
}
