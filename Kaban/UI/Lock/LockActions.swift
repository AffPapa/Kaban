import AppKit
import SwiftUI

/// Пункты меню замка: «Скрыть все окна» (⌃⌘H), «Запереть Kaban» (⌃⌘L) и «Отпереть Kaban…» у запертого.
@MainActor
final class LockActions: NSObject {
    static let shared = LockActions()

    @objc func hideAllWindows(_ sender: Any?) { KabanLock.shared.hideAll() }
    @objc func lockNow(_ sender: Any?) { KabanLock.shared.lockByCommand() }

    /// Команды ⌘K: «Скрыть все окна» и «Запереть Kaban» — те же, что в меню Kaban.
    static var quickOpenCommands: [QuickOpenCommand] {
        [QuickOpenCommand("lockHideAll", String(localized: "Скрыть все окна"), "eye.slash",
                          ["скрыть", "спрятать", "спрятать окна", "скрыть окна", "hide", "hide windows", "boss"]) { _ in KabanLock.shared.hideAll() },
         QuickOpenCommand("lockNow", String(localized: "Запереть Kaban"), "lock",
                          ["запереть", "замок", "закрыть на замок", "lock", "lock kaban"]) { _ in KabanLock.shared.lockByCommand() }]
    }
    @objc func unlock(_ sender: Any?) { KabanLock.shared.requestUnlock() }

    /// В меню «Kaban», рядом со «Скрыть Kaban».
    static func addItems(to menu: NSMenu) {
        menu.addItem(MainMenuBuilder.item("Скрыть все окна", #selector(hideAllWindows(_:)), "h", [.command, .control], target: shared))
        menu.addItem(MainMenuBuilder.item("Запереть Kaban", #selector(lockNow(_:)), "l", [.command, .control], target: shared))
    }
}

/// Строки настроек: выключатель замка и срок бездействия.
struct LockSettingsRows: View {
    @ObservedObject private var live = SettingsLive.shared
    @State private var note: String?

    var body: some View {
        SettingToggle("Замок Kaban", "Окна и пульт скрыты, пока вы не подтвердите себя: Touch ID или пароль этого Mac. Kaban запирается при запуске, по команде «Запереть Kaban» (⌃⌘L), при блокировке экрана и сне Mac.", isOn: Binding(get: { LockSettings.isEnabled }, set: { change($0) }))
        if LockSettings.isEnabled {
            Picker("Запирать после бездействия", selection: live.binding({ LockSettings.idleMinutes }, {
                LockSettings.idleMinutes = $0
                KabanLock.shared.triggers.refresh()
            })) {
                ForEach(LockPolicy.idleChoices, id: \.self) { Text(verbatim: LockPolicy.idleTitle($0)).tag($0) }
            }
        }
        if let note {
            Text(verbatim: note).settingNote()
        }
    }

    /// Включить и выключить замок можно только с подтверждением; до ответа выключатель стоит как был.
    private func change(_ want: Bool) {
        KabanLock.shared.setEnabled(want) { result in
            live.changed()
            note = Self.note(for: result)
        }
    }

    static func note(for result: KabanLock.SwitchResult) -> String? {
        switch result {
        case .done: nil
        case .noPassword: String(localized: "У этого Mac нет пароля входа — подтвердить себя нечем, замок включить нельзя.")
        case .notConfirmed: String(localized: "Не подтверждено — замок остался как был.")
        case .notSaved: String(localized: "Настройка не записалась — замок остался как был. Проверьте свободное место на диске.")
        }
    }
}
