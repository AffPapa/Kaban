import AppKit
import ServiceManagement
import SwiftUI

/// «Запускать вместе с Mac»: прогрев по расписанию и напоминания идут, только пока Kaban открыт. Выключено; включает
/// только человек — строкой в «Основных» или кнопкой в плашке, которая появляется один раз (`offerOnce`).
@MainActor
enum MacStart {
    /// Запись входа macOS. Под проверками — подмена с памятью: настоящую запись тесты не создают никогда.
    struct Service {
        var status: @MainActor () -> SMAppService.Status
        var register: @MainActor () throws -> Void
        var unregister: @MainActor () throws -> Void
        var openSystemSettings: @MainActor () -> Void

        static var mac: Service {
            Service(status: { SMAppService.mainApp.status }, register: { try SMAppService.mainApp.register() },
                    unregister: { try SMAppService.mainApp.unregister() }, openSystemSettings: { SMAppService.openSystemSettingsLoginItems() })
        }

        static func memory() -> Service {
            @MainActor final class Box { var on = false }
            let box = Box()
            return Service(status: { box.on ? .enabled : .notRegistered }, register: { box.on = true }, unregister: { box.on = false },
                           openSystemSettings: {})
        }
    }

    static var service: Service = KabanLock.isUnderChecks ? .memory() : .mac
    static let offeredKey = "macStart.offered"

    /// Человек включил; `needsApproval` — но macOS ещё ждёт его разрешения в «Объектах входа».
    static var isOn: Bool { service.status() == .enabled || needsApproval }
    static var needsApproval: Bool { service.status() == .requiresApproval }

    /// false — macOS не дала (программа лежит не в «Программах», запрет администратора).
    @discardableResult
    static func set(_ on: Bool) -> Bool {
        guard on != isOn else { return true }
        do {
            if on { try service.register() } else { try service.unregister() }
        } catch {
            // Запрет в «Объектах входа» macOS отдаёт ошибкой, но запись уже есть и ждёт разрешения.
            guard on, needsApproval else { return false }
        }
        return true
    }

    /// Человек завёл расписание или напоминание: один раз за всё время предложить запуск вместе с Mac.
    static func offerOnce(in window: NSWindow?) {
        let db = BrowserApp.shared.database
        guard let window, db.setting(offeredKey) == nil, !isOn else { return }
        db.setSetting(offeredKey, "1")
        Toast.show("Сработает, только пока Kaban открыт.", in: window, action: Toast.Action(String(localized: "Запускать вместе с Mac")) {
            report(set(true), in: window)
        })
    }

    private static func report(_ done: Bool, in window: NSWindow?) {
        SettingsLive.shared.changed()
        if !done { Toast.show("macOS не разрешила запускать Kaban при входе.", in: window, isError: true) }
        else if needsApproval { service.openSystemSettings() }
        else { Toast.show("Kaban будет открываться при входе в Mac. Выключить — в «Настройках», «Основные».", in: window) }
    }
}

/// Строка «Основных».
struct MacStartRow: View {
    @ObservedObject private var live = SettingsLive.shared
    @State private var refused = false

    var body: some View {
        SettingToggle("Запускать вместе с Mac", "Прогрев по расписанию и напоминания работают, пока Kaban открыт.", isOn: live.binding({ MacStart.isOn }, { refused = !MacStart.set($0) }))
        if refused {
            Text("macOS не разрешила запускать Kaban при входе. Проверьте, что Kaban лежит в папке «Программы».").settingNote()
        } else if MacStart.needsApproval {
            LabeledContent {
                Button("Открыть настройки macOS") { MacStart.service.openSystemSettings() }
            } label: { Text("Осталось разрешить Kaban в «Объектах входа» macOS.").settingNote() }
        }
    }
}
