import SwiftUI

/// «Настройки теперь по ⌘,» внизу бокового меню — один раз тем, кто обновился с 1.0: там настройки были разделом пульта.
/// Новым людям не показывается: первый запуск сразу ставит отметку.
@MainActor
enum SettingsMoved {
    static let key = "hint.settingsMoved"
    /// Под автотестами — только по просьбе самого теста.
    static var enabled = NSClassFromString("XCTestCase") == nil
    /// Показана в этом запуске и ещё не закрыта.
    private static var showing = false

    /// Зовётся при отрисовке: первый показ сразу запоминается, поэтому в следующий запуск строки не будет.
    static var isShown: Bool {
        if showing { return true }
        let app = BrowserApp.shared
        guard enabled, app.settings.firstRunDone, app.database.setting(key) == nil else { return false }
        markSeen()
        showing = true
        return true
    }

    static func markSeen() { BrowserApp.shared.database.setSetting(key, "1") }

    /// Крестик или открытые настройки.
    static func dismiss() {
        guard showing else { return }
        showing = false
        ControlCenter.model.tick += 1
    }
}

struct SettingsMovedLine: View {
    var body: some View {
        HStack(spacing: 6) {
            Button { ControlCenter.show(.settings) } label: { Label("Настройки теперь по ⌘,", systemImage: "gearshape").lineLimit(2) }
                .buttonStyle(.hitBorderless(glow: false))
                .help("Открыть настройки")
            Spacer(minLength: 0)
            IconButton("Больше не показывать", "xmark") { SettingsMoved.dismiss() }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}
