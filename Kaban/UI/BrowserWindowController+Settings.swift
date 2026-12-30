import AppKit

/// Вкладка «Настройки» окна (`SettingsPlace`, `SettingsPage`). Открывает её `openSettingsTab` в главном файле окна.
extension BrowserWindowController {
    /// Вкладка настроек этого окна, если открыта.
    var settingsTab: BrowserTab? { tabs.first(where: \.isSettings) }

    /// Шестерёнка в строке окна: настройки в этом окне (запертый Kaban спросит подтверждение).
    @objc func showSettingsTab(_ sender: Any?) {
        guard KabanLock.shared.gate("settings", ask: false, later: { [weak self] in self?.showSettingsTab(nil) }) else { return }
        if SettingsPlace.opensSeparately || ref.isPrivate || syncRole != .none { SettingsWindow.show(); return }
        openSettingsTab(nil, row: nil)
    }

    /// Вид вкладки: один на вкладку, держится, пока вкладка жива (прокрутка и выбранный раздел не теряются при переключении).
    func settingsView(of tab: BrowserTab) -> NSView {
        if let v = tab.hostedView { return v }
        let v = SettingsPageHost()
        tab.hostedView = v
        return v
    }
}
