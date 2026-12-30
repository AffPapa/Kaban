import AppKit

/// Сон Mac для всех автоматов: пока Mac спит и ещё полминуты после пробуждения (сеть возвращается не сразу) никто
/// ничего не начинает, а неудача, случившаяся во сне, не считается виной сайта или прокси.
@MainActor
final class MacSleep {
    static let shared = MacSleep()
    /// После пробуждения ждём, пока вернётся сеть.
    static let wakeDelay: TimeInterval = 30

    var now: () -> Date = { Date() }
    /// Сколько раз Mac засыпал: изменилось за время работы — её сорвал сон, и её стоит повторить.
    private(set) var count = 0
    private var asleep = false
    private var wokeAt: Date?
    private var observers: [NSObjectProtocol] = []

    /// Автоматам пока нельзя начинать новое.
    var holds: Bool { asleep || wokeAt.map { now().timeIntervalSince($0) < Self.wakeDelay } ?? false }

    func start() {
        guard observers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        observers = [
            ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.willSleep() }
            },
            ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.didWake() }
            },
        ]
    }

    func willSleep() { asleep = true; count += 1 }
    func didWake() { asleep = false; wokeAt = now() }

    func resetForTests() { now = { Date() }; asleep = false; wokeAt = nil }
}
