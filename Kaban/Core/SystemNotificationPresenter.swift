import AppKit
import UserNotifications

/// Настоящие уведомления macOS (Центр уведомлений). Создаётся только в обычной работе программы: под автотестами
/// и в проверочном запуске вместо него `RecordingNotificationPresenter` (см. `SiteNotifications.presenter`).
/// Местные уведомления отдельного права песочницы не требуют; сервер рассылки Apple не используется.
@MainActor
final class SystemNotificationPresenter: NSObject, SiteNotificationPresenter, UNUserNotificationCenterDelegate {
    private static let category = "kaban.site"
    private let center = UNUserNotificationCenter.current()

    override init() {
        super.init()
        center.delegate = self
        // «Закрыли в Центре уведомлений» приходит только уведомлениям с такой отметкой — она нужна, чтобы сайт узнал о закрытии.
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [], intentIdentifiers: [],
                                                                 options: [.customDismissAction])])
    }

    func authorize(_ done: @escaping @MainActor (Bool) -> Void) {
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            Task { @MainActor in done(ok) }
        }
    }

    func show(_ c: SiteNotificationContent) {
        let content = UNMutableNotificationContent()
        content.title = c.title
        content.body = c.body
        content.threadIdentifier = c.thread
        content.categoryIdentifier = Self.category
        content.userInfo = ["profile": c.profile, "host": c.host]
        if !c.silent { content.sound = .default }
        center.add(UNNotificationRequest(identifier: c.id, content: content, trigger: nil)) { error in
            guard error != nil else { return }
            // Чаще всего — человек запретил уведомления Kaban в Системных настройках: подсказка в настройках Kaban.
            Task { @MainActor in await Self.refreshDenied() }
        }
    }

    /// Запрещены ли уведомления Kaban в Системных настройках — спросить у самой системы, а не судить по ошибке показа.
    @discardableResult
    static func refreshDenied() async -> Bool {
        guard !SiteNotifications.isUnderChecks else { return SiteNotificationSettings.systemDenied }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        let denied = isDenied(status)
        if SiteNotificationSettings.systemDenied != denied { SiteNotificationSettings.systemDenied = denied }
        return denied
    }

    /// «Ещё не спрашивали» — не запрет.
    nonisolated static func isDenied(_ status: UNAuthorizationStatus) -> Bool { status == .denied }

    func remove(_ ids: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func removeAll(profile: String) {
        center.getDeliveredNotifications { list in
            let ids = list.filter { $0.request.content.userInfo["profile"] as? String == profile }.map(\.request.identifier)
            if !ids.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids) }
        }
        center.getPendingNotificationRequests { list in
            let ids = list.filter { $0.content.userInfo["profile"] as? String == profile }.map(\.identifier)
            if !ids.isEmpty { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids) }
        }
    }

    // Kaban впереди — уведомление всё равно показываем (как Safari): сообщение пришло в другой профиль или вкладку.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier
        let info = response.notification.request.content.userInfo
        let profile = info["profile"] as? String ?? "", host = info["host"] as? String ?? ""
        let dismissed = response.actionIdentifier == UNNotificationDismissActionIdentifier
        Task { @MainActor in
            if id.hasPrefix(ProfileReminders.notificationPrefix) { if !dismissed { ProfileReminders.clicked() } }
            else if id.hasPrefix(ScenarioNotice.prefix) { if !dismissed { ScenarioNotice.clicked(id) } }
            else if dismissed { SiteNotifications.shared.dismissed(id: id) } else { SiteNotifications.shared.clicked(id: id, profile: profile, host: host) }
        }
        completionHandler()
    }
}

extension SiteNotificationPresenter {
    /// Спросить разрешение системы и показать. Ответ системы приходит не сразу, поэтому текст собирается уже внутри
    /// ответа (`make`): там заново сверяются замок Kaban и «Не беспокоить». nil — показывать нечего.
    func show(afterAuthorizing make: @escaping @MainActor () -> SiteNotificationContent?) {
        authorize { [weak self] ok in
            guard ok, let content = make() else { return }
            self?.show(content)
        }
    }
}
