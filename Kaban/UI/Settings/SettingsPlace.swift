// Где открываются настройки: вкладка в окне браузера (по умолчанию) или запасное окно.
import AppKit

/// Решение «куда» для `SettingsWindow.show(...)`: все прежние точки входа (⌘,, ⌘K, «Что нового», пульт, поиск настроек) идут сюда.
/// Раздел пульта — когда впереди окно пульта. Иначе вкладка — в окне браузера,
/// которое сейчас впереди. Запасное окно — в четырёх случаях:
/// 1. человек выбрал «Настройки — отдельным окном» (вкладка «Дополнительно») или ⌥ у пункта меню;
/// 2. окон браузера нет (открыта только программа или пульт): окно браузера ради настроек не заводим — оно бы запустило профиль;
/// 3. впереди только частное окно или окна синхронизатора (там вкладка без страницы сбила бы повторение действий);
/// 4. запертый Kaban — решает `KabanLock.gate`, вызывающий уже спросил.
@MainActor
enum SettingsPlace {
    static let separateKey = "settings.separateWindow"

    /// Скрытая настройка: настройки — отдельным окном, как до вкладки.
    static var opensSeparately: Bool {
        get { UserDefaults.standard.bool(forKey: separateKey) }
        set { UserDefaults.standard.set(newValue, forKey: separateKey) }
    }

    /// Окно браузера, подходящее для вкладки настроек: впереди стоящее, иначе любое другое подходящее. nil — подходящих нет.
    static var host: BrowserWindowController? {
        let wins = BrowserApp.shared.windows
        func fits(_ wc: BrowserWindowController) -> Bool { !wc.ref.isPrivate && wc.syncRole == .none && wc.window != nil }
        if let front = wins.frontmost, fits(front) { return front }
        return wins.controllers.last(where: fits)
    }

    /// Подмена в проверках: окна в тихом режиме не бывают главными.
    static var pultKeyOverride: Bool?

    /// Настройки открывать разделом пульта: окно пульта сейчас главное (человек нажал шестерёнку или ⌘, в нём).
    static var pultHosts: Bool {
        if let o = pultKeyOverride { return o }
        return ControlCenter.window?.isKeyWindow == true
    }

    /// Окно, в котором настройки видны сейчас: запасное окно, пульт на разделе «Настройки» или окно браузера с их вкладкой впереди.
    /// Для листов и отмены.
    static var window: NSWindow? {
        let separate = SettingsWindow.isVisible ? SettingsWindow.window : nil
        let pult = ControlCenter.model.pane == .settings ? ControlCenter.window.flatMap { $0.isVisible ? $0 : nil } : nil
        let tabs = BrowserApp.shared.windows.controllers.filter { $0.selectedTab?.isSettings == true }.compactMap(\.window)
        // Настройки открыты в нескольких местах — то, с которым человек работает (главное окно): плашка «Вернуть» и
        // лист не должны появляться в окне позади. Главного среди них нет — прежний порядок.
        return front([separate, pult].compactMap { $0 } + tabs.reversed(), isKey: isKey)
    }

    /// Подмена в проверках: окна в тихом режиме не бывают главными.
    static var isKey: (NSWindow) -> Bool = { $0.isKeyWindow }

    /// Главное из окон с настройками, иначе первое по порядку.
    static func front(_ list: [NSWindow], isKey: (NSWindow) -> Bool) -> NSWindow? { list.first(where: isKey) ?? list.first }

    /// Настройки открыты вкладкой хоть в одном окне.
    static var isOpenAsTab: Bool { BrowserApp.shared.windows.controllers.contains { $0.settingsTab != nil } }

    /// Открыть настройки там, где положено. Запертый Kaban спросили уже раньше.
    static func open(_ section: SettingsTab?, row: SettingsRow?) {
        if !opensSeparately, pultHosts { openInPult(section, row: row); return }
        if !opensSeparately, let wc = host {
            let tab = wc.openSettingsTab(section, row: row)
            _ = tab
            KabanLock.shared.present(wc, key: true)
            AppFocus.activate()
            return
        }
        SettingsWindow.showWindow(row?.tab ?? section)
        if let row { SettingsLive.shared.highlight(row) }
    }

    /// Шестерёнка пульта: раздел «Настройки» внутри пульта; выбрали «отдельным окном» — запасное окно.
    static func openInPult(_ section: SettingsTab?, row: SettingsRow?) {
        if opensSeparately {
            guard KabanLock.shared.gate("settings", ask: false, later: { openInPult(section, row: row) }) else { return }
            SettingsWindow.showWindow(row?.tab ?? section)
            if let row { SettingsLive.shared.highlight(row) }
            return
        }
        ControlCenter.openSettings(section, row: row)
    }
}
