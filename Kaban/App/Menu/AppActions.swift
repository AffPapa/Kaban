import AppKit

/// Действия, которые работают даже без открытого окна.
@MainActor
final class AppActions: NSObject, NSMenuItemValidation {
    static let shared = AppActions()

    @objc func showSync(_ sender: Any?) { ControlCenter.show(.sync) }
    @objc func stopSync(_ sender: Any?) { SyncSession.shared.stop() }
    @objc func stopAutomation(_ sender: Any?) { AutomationStop.byHand() }
    @objc func reopenClosedTab(_ sender: Any?) { BrowserApp.shared.windows.reopenClosedTab(preferring: BrowserApp.shared.windows.frontmost) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(stopSync(_:)): return SyncSession.shared.isRunning
        case #selector(stopAutomation(_:)): return AutomationStop.isAnythingRunning
        case #selector(recordScenario(_:)):
            // Всегда доступен: окна нет или их несколько — раздел «Сценарии» спросит, где записать.
            item.title = ScenarioRecorder.shared.isRecording ? String(localized: "Закончить запись") : String(localized: "Записать сценарий")
            return true
        case #selector(reopenClosedTab(_:)): return !BrowserApp.shared.windows.closedTabs.isEmpty
        default: return true
        }
    }

    @objc func newWindow(_ sender: Any?) {
        let ref = BrowserApp.shared.windows.frontmost?.ref
        BrowserApp.shared.windows.openWindow(profile: ref?.isPrivate == true ? nil : ref, urls: [])
    }
    @objc func newPrivateWindow(_ sender: Any?) { BrowserApp.shared.windows.newPrivateWindow() }
    @objc func newTab(_ sender: Any?) {
        if let wc = BrowserApp.shared.windows.frontmost { wc.newTab(url: nil, select: true); wc.window?.makeKeyAndOrderFront(nil) }
        else { BrowserApp.shared.windows.openWindow(profile: nil, urls: []) }
    }
    @objc func openFile(_ sender: Any?) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.html, .pdf, .image, .plainText]
        guard p.runModal() == .OK, let url = p.url else { return }
        if let wc = BrowserApp.shared.windows.frontmost { wc.newTab(url: url, select: true) }
        else { BrowserApp.shared.windows.openWindow(profile: nil, urls: [url]) }
    }
    /// «О программе» — с полным именем, как в App Store.
    @objc func showAbout(_ sender: Any?) { AppName.showAbout() }
    @objc func showSettings(_ sender: Any?) { SettingsMoved.dismiss(); SettingsWindow.show() }
    /// Запасной путь (⌥⌘,): настройки отдельным окном, как до вкладки.
    @objc func showSettingsWindow(_ sender: Any?) {
        SettingsMoved.dismiss()
        guard KabanLock.shared.gate("settings", ask: false, later: { SettingsWindow.showWindow() }) else { return }
        SettingsWindow.showWindow()
    }
    @objc func showControlCenter(_ sender: Any?) { ControlCenter.showForFrontWindow() }
    @objc func showHome(_ sender: Any?) { ControlCenter.show(.today) }
    @objc func showInbox(_ sender: Any?) { ControlCenter.show(.inbox) }
    @objc func showWorkChats(_ sender: Any?) { ControlCenter.show(.workChats()) }
    /// «Вид → Настроить меню пульта…»: пульт вперёд и режим настройки левого меню.
    @objc func customizeSidebar(_ sender: Any?) { ControlCenter.show(); ControlCenter.model.customizing = true }
    @objc func showProfiles(_ sender: Any?) { ControlCenter.show(.profiles()) }
    /// «Закладки и история» — на той половине, где раздел оставили.
    @objc func showLibrary(_ sender: Any?) {
        ControlCenter.show(ControlCenter.model.libraryPage == 0 ? .bookmarks(profile: frontRef) : .history(profile: frontRef))
    }
    @objc func showDownloads(_ sender: Any?) {
        if let wc = BrowserApp.shared.windows.keyBrowser { wc.showDownloads(sender) } else { ControlCenter.show(.downloads) }
    }
    @objc func showDocuments(_ sender: Any?) { ControlCenter.show(.documents) }
    @objc func showSheets(_ sender: Any?) { ControlCenter.show(.sheets) }
    @objc func showNotes(_ sender: Any?) { ControlCenter.show(.notes) }
    @objc func showMail(_ sender: Any?) { ControlCenter.show(.mail) }
    @objc func showTempMail(_ sender: Any?) { ControlCenter.show(.tempMail) }
    @objc func showProxies(_ sender: Any?) { ProxiesWindow.show() }
    @objc func showCookies(_ sender: Any?) { CookiesWindow.show(profile: frontRef) }
    @objc func showRobot(_ sender: Any?) { RobotWindow.show(profiles: frontRef?.profileID.map { [$0] } ?? []) }
    @objc func showScenarios(_ sender: Any?) { ControlCenter.show(.scenarios()) }
    @objc func recordScenario(_ sender: Any?) { ScenarioPaneModel.shared.record() }
    @objc func showPasswords(_ sender: Any?) { ControlCenter.show(.passwords(profile: frontRef?.profileID)) }
    @objc func showHistory(_ sender: Any?) { ControlCenter.show(.history(profile: frontRef)) }
    @objc func showBookmarks(_ sender: Any?) { ControlCenter.show(.bookmarks(profile: frontRef)) }
    /// Профиль окна браузера, которое сейчас впереди (частное окно и пульт не считаются — тогда остаётся текущий выбор раздела).
    private var frontRef: ProfileRef? {
        guard let r = BrowserApp.shared.windows.keyBrowser?.ref, !r.isPrivate else { return nil }
        return r
    }
    @objc func showHelp(_ sender: Any?) { HelpSearch.open() }
    @objc func showWhatsNew(_ sender: Any?) { WhatsNew.show() }
}
