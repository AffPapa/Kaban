import AppKit
import SwiftUI

/// Настройки уведомлений сайтов: «показывать» и «показывать текст сообщения» (см. `SiteNotifications`).
struct SiteNotificationSettingsRows: View {
    @ObservedObject private var live = SettingsLive.shared
    @State private var denied = SiteNotificationSettings.systemDenied

    var body: some View {
        let on = SiteNotificationSettings.enabled
        SettingToggle("Показывать уведомления сайтов", "С именем профиля, пока вкладка сайта открыта. Сайт сначала спрашивает разрешение во вкладке.", isOn: live.binding({ SiteNotificationSettings.enabled }, { SiteNotificationSettings.enabled = $0 }))
        // Состояние — у системы: при показе настроек и когда человек вернулся из Системных настроек.
        .task { denied = await SystemNotificationPresenter.refreshDenied() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { denied = await SystemNotificationPresenter.refreshDenied() }
        }
        SettingToggle("Показывать текст сообщения в уведомлении", "Текст будет виден в Центре уведомлений и на экране блокировки.", isOn: live.binding({ SiteNotificationSettings.showText }, { SiteNotificationSettings.showText = $0 }))
        .disabled(!on)
        SettingToggle("Показывать имя профиля в уведомлении", "Имя профиля и сайт видны в Центре уведомлений и на экране блокировки. Выключите — вместо имени профиля будет «Kaban».", isOn: live.binding({ SiteNotificationSettings.showProfile }, { SiteNotificationSettings.showProfile = $0 }))
        .disabled(!on)
        if denied && on {
            SettingRow("macOS не показывает уведомления Kaban", "Разрешите их в Системных настройках: Уведомления → Kaban.") {
                Button("Открыть настройки…") { Self.openSystemSettings() }
            }
        }
    }

    /// Системные настройки, раздел «Уведомления».
    static func openSystemSettings() {
        guard !SiteNotifications.isUnderChecks, let u = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(u)
    }
}
