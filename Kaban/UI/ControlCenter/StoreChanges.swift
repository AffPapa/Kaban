import Foundation

/// Подписка «данные поменялись» (профили, прокси, окна) — одна на все модели пульта вместо одинаковых циклов
/// `addObserver … tick += 1`. Для моделей, которые живут всё время работы программы: подписка не снимается.
@MainActor
final class StoreChanges {
    /// Уведомления, по которым перерисовываются списки пульта.
    static let data: [Notification.Name] = [.kabanProfilesChanged, .kabanProxiesChanged, .kabanWindowsChanged]
    private var tokens: [Any] = []

    init(_ names: [Notification.Name] = StoreChanges.data, _ changed: @escaping @MainActor (Notification.Name) -> Void) {
        tokens = names.map { n in
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { changed(n) }
            }
        }
    }
}
