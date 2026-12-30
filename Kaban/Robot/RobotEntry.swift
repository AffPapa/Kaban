import AppKit
import SwiftUI

/// Вход в прогрев: откуда бы ни позвали «Прогреть с настройками…», решает, что открыть —
/// короткий лист «Прогреть N» поверх пульта или раздел «Прогрев», — и задаёт вопрос «напрямую».
/// Ни списка профилей, ни маршрутов здесь нет: выбор — в `RobotSetupModel`, вид раздела — в `RobotView`.
@MainActor
enum RobotWindow {
    static let model = RobotSetupModel()
    /// Открытый лист «Прогреть N профилей» (для тестов и чтобы не открыть второй).
    private(set) static var warmSheet: NSWindow?

    /// «Прогреть с настройками…» из таблицы или карточки профиля — короткий лист поверх пульта, без перехода в раздел.
    /// Из других мест (меню, ⌘K, без профилей) — раздел «Прогрев».
    static func show(profiles: [UUID] = []) {
        if !profiles.isEmpty, ControlCenter.isVisible, ControlCenter.model.showsProfilesTable,
           let w = ControlCenter.window, w.attachedSheet == nil {
            presentWarm(profiles, on: w)
            return
        }
        openSection(profiles: profiles)
    }

    /// Раздел «Прогрев» в пульте (очередь, наборы сайтов, расписание).
    static func openSection(profiles: [UUID] = []) {
        closeWarm()
        ControlCenter.show(.robot(profiles: profiles))
    }

    static func presentWarm(_ profiles: [UUID], on parent: NSWindow) {
        closeWarm()
        let ids = profiles.filter { BrowserApp.shared.workingProfile($0) != nil }
        guard !ids.isEmpty else { openSection(profiles: profiles); return }
        model.preselect(ids)   // раздел «Прогрев» потом откроется с теми же профилями
        let hc = NSHostingController(rootView: RobotWarmSheet(profiles: ids) { RobotWindow.closeWarm() })
        let sheet = NSWindow(contentViewController: hc)
        sheet.title = String(localized: "Прогрев")
        warmSheet = sheet
        parent.beginSheet(sheet)
    }

    static func closeWarm() {
        guard let s = warmSheet else { return }
        warmSheet = nil
        if let p = s.sheetParent { p.endSheet(s) } else { s.close() }
    }

    /// Профили без прокси пойдут с IP этого Mac — спросить, прежде чем греть их «напрямую».
    static func confirmDirect(_ ids: [UUID]) -> Bool {
        let direct = RobotSetupModel.directProfiles(ids)
        guard !direct.isEmpty else { return true }
        return RobotView.directAlert(direct: direct.count, total: ids.count).runModal() == .alertFirstButtonReturn
    }
}
