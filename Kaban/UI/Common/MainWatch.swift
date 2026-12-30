// Подписка на рассылки и таймер, которые сразу попадают на главный поток.
import Foundation

@MainActor
extension NotificationCenter {
    /// Слушать рассылку. Подписка живёт, пока её не сняли через `removeObserver`.
    @discardableResult
    static func watch(_ name: Notification.Name, of object: AnyObject? = nil, _ body: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        `default`.addObserver(forName: name, object: object, queue: .main) { _ in MainActor.assumeIsolated { body() } }
    }

    static func watch(_ names: [Notification.Name], _ body: @escaping @MainActor () -> Void) -> [NSObjectProtocol] {
        names.map { watch($0, body) }
    }
}

/// Подписка, которая снимается сама вместе с владельцем: положить в свойство — и всё.
final class NotificationWatch {
    private let token: NSObjectProtocol
    @MainActor init(_ name: Notification.Name, _ fire: @escaping @MainActor () -> Void) { token = NotificationCenter.watch(name, fire) }
    deinit { NotificationCenter.default.removeObserver(token) }
}

@MainActor
extension Timer {
    /// Таймер, который идёт и при открытом меню. `slack` — насколько он может сдвинуться: меньше пробуждений процессора.
    static func common(_ seconds: TimeInterval, repeats: Bool = true, slack: TimeInterval = 0, _ body: @escaping @MainActor () -> Void) -> Timer {
        let t = Timer(timeInterval: seconds, repeats: repeats) { _ in MainActor.assumeIsolated { body() } }
        t.tolerance = slack
        RunLoop.main.add(t, forMode: .common)
        return t
    }
}
