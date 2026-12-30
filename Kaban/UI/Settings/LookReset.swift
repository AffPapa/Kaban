import SwiftUI

/// «Вернуть вид как был»: всё с вкладки «Вид» — как сразу после установки, с возвратом через «Вернуть».
/// Новая настройка вида — строкой в `settings`, а если её мало записать, то и в `refresh`. Окно браузера и тема — `BrowserLook`.
@MainActor
enum LookReset {
    /// Ключ в таблице `settings` и что в нём лежит, когда человек выбрал обычное (`nil` — записи нет).
    static let settings: [(key: String, usual: String?)] = [
        (LaunchStart.key, nil), (PaneShelf.key, nil), (SidebarLayout.key, nil), (PultSidebarMetrics.widthKey, nil), (HomeLayout.key, nil), (ProfileRowSize.key, nil),
        (MenuBarIcon.key, nil),
        ("tabLayout", TabLayout.separate.rawValue), (AppSettings.hideLoneTabStripKey, nil), ("sidePanel", "1"), ("pultSidePanel", "1"), (TabSidebarMemory.key, nil), (PultSidebarMemory.key, nil), (PultSidebarMemory.shownKey, nil), (TabSwitchOrder.key, nil),
    ]

    private static var db: AppDatabase { BrowserApp.shared.database }

    /// Есть что возвращать.
    static var isChanged: Bool { settings.contains { s in db.setting(s.key).map { $0 != s.usual } ?? false } || BrowserLook.isChanged }

    static func run() {
        // Возврат — только того, что сброс действительно убрал; изменённое после сброса остаётся (`SettingsSectionReset.restore`).
        let done = SettingsSectionReset.clear(settings.map(\.key))
        let look = BrowserLook.reset()
        refresh()
        UndoCenter.offerReporting(String(localized: "Вид — как после установки"), actionName: String(localized: "возврат обычного вида"),
                                  in: SettingsPlace.window, profiles: []) {
            let outcome = SettingsSectionReset.restore(done)
            BrowserLook.restore(look)
            refresh()
            return outcome
        }
    }

    /// Показать новое во всех открытых окнах.
    private static func refresh() {
        ControlCenter.model.syncHome()   // таблица на «Главной» могла появиться или уйти
        ProfilesWindow.model.tick += 1   // высота строк
        ControlCenter.model.tick += 1
        PultSidebar.shared.reload()
        WorkChatsModel.shared.revision += 1   // полоса сайтов в пульте
        MenuBarIcon.shared.refresh()
        SettingsTabView.updateChrome()
        SettingsLive.shared.changed()
    }
}

struct LookResetRow: View {
    @ObservedObject private var live = SettingsLive.shared
    /// «Главную» и меню меняют и в самом пульте.
    @ObservedObject private var pult = ControlCenter.model

    var body: some View {
        SettingRow("Обычный вид", "Всё на этой вкладке станет таким, как сразу после установки.") {
            Button("Вернуть вид как был") { LookReset.run() }.disabled(!LookReset.isChanged)
        }
    }
}
