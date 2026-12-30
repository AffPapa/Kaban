import AppKit
import SwiftUI

/// Значок Kaban в строке меню macOS («Вид», выключен): где новое, открытые профили, «Не беспокоить», «Скрыть все окна» —
/// не доставая окон Kaban. Меню собирается при открытии. Скрытый или запертый Kaban не показывает в нём ни имён, ни чисел.
@MainActor
final class MenuBarIcon: NSObject, NSMenuDelegate {
    static let shared = MenuBarIcon()
    static let key = "menuBarIcon"
    /// Больше строк меню не показывает: дальше — «Входящие» и «Открытые профили» пульта.
    static let rowLimit = 8

    static var isOn: Bool {
        get { BrowserApp.shared.database.setting(key) == "1" }
        set {
            BrowserApp.shared.database.setSetting(key, newValue ? "1" : nil)
            shared.refresh()
        }
    }

    /// Ставить ли настоящий значок. Под проверками — никогда: строка меню владельца не трогается.
    private let showsItem = !KabanLock.isUnderChecks
    private var item: NSStatusItem?
    private var watch: [NSObjectProtocol] = []

    /// Поставить или убрать значок по настройке (запуск программы, выключатель, «Вернуть вид»).
    func refresh() {
        guard Self.isOn, showsItem else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            watch.forEach(NotificationCenter.default.removeObserver)
            watch = []
            return
        }
        if item == nil {
            let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let image = NSImage.symbol(BrowserToolbar.controlCenterSymbol, "Kaban")
            image.isTemplate = true
            it.button?.image = image
            it.button?.imagePosition = .imageLeading
            let menu = NSMenu()
            menu.delegate = self
            it.menu = menu
            item = it
            watch = NotificationCenter.watch([.kabanUnreadChanged, .kabanLockChanged]) { [weak self] in self?.updateCount() }
        }
        updateCount()
    }

    private func updateCount() {
        let text = Self.countText
        if item?.button?.title != text { item?.button?.title = text }
    }

    /// Число рядом со значком — то же, что на значке в Dock.
    static var countText: String {
        let n = UnreadCenter.shared.total
        return KabanLock.shared.isOpen && n > 0 ? (n > UnreadTitle.limit ? "\(UnreadTitle.limit)+" : "\(n)") : ""
    }

    // MARK: Меню

    func menuNeedsUpdate(_ menu: NSMenu) { Self.fill(menu) }

    static func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let lock = KabanLock.shared
        guard lock.isOpen else {
            menu.addItem(ClosureMenuItem(plain: lock.isLocked ? String(localized: "Отпереть Kaban…") : String(localized: "Показать окна Kaban")) {
                AppFocus.activate()
                lock.requestUnlock()
            })
            return
        }
        addNews(to: menu)
        addOpenProfiles(to: menu)
        menu.addItem(.separator())
        QuietMenuDelegate.addItems(to: menu)
        menu.addItem(ClosureMenuItem(title: "Скрыть все окна") { lock.hideAll() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Пульт Kaban") { ControlCenter.show() })
        menu.addItem(ClosureMenuItem(title: "Убрать значок из строки меню") {
            isOn = false
            SettingsLive.shared.changed()
        })
    }

    private static func addNews(to menu: NSMenu) {
        let model = InboxModel.shared
        model.reload()
        guard !model.rows.isEmpty else { menu.addItem(.header(String(localized: "Нового нет"))); return }
        menu.addItem(.header(String(localized: "Где новое")))
        for row in model.rows.prefix(rowLimit) {
            let p = BrowserApp.shared.profiles.profile(row.profileID)
            let who = p.map(ProfileNameMask.title) ?? "\(row.profileIcon) \(row.profileName)"
            let it = ClosureMenuItem(plain: "\(who) — \(row.host) · \(row.countText)") {
                AppFocus.activate()
                model.open(row)
            }
            if p != nil { it.image = ProfileChipColors.dot(row.color) }
            menu.addItem(it)
        }
        if model.rows.count > rowLimit { menu.addItem(ClosureMenuItem(title: "Все «Входящие»…") { ControlCenter.show(.inbox) }) }
    }

    private static func addOpenProfiles(to menu: NSMenu) {
        let app = BrowserApp.shared
        var seen = Set<UUID>()
        // Последнее окно, где работали, — первым.
        let open = app.windows.controllers.reversed().compactMap(\.ref.profileID).filter { seen.insert($0).inserted }.compactMap(app.profiles.profile)
        guard !open.isEmpty else { return }
        menu.addItem(.separator())
        menu.addItem(.header(String(localized: "Открытые профили")))
        for p in open.prefix(rowLimit) {
            let it = ClosureMenuItem(plain: ProfileNameMask.title(p)) { app.windows.open(urls: [], in: .persistent(p.id)) }
            it.image = ProfileChipColors.dot(p.color)
            menu.addItem(it)
        }
        if open.count > rowLimit {
            menu.addItem(ClosureMenuItem(plain: String(localized: "Все открытые: \(open.count)…")) {
                ControlCenter.show()
                ControlCenter.model.sidebarSelection = .profiles(.running)
            })
        }
    }
}

/// Строка вкладки «Вид».
struct MenuBarIconRow: View {
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        SettingToggle("Значок в строке меню", "Где новое, открытые профили, «Не беспокоить» и «Скрыть все окна» — рядом с часами Mac.", isOn: live.binding({ MenuBarIcon.isOn }, { MenuBarIcon.isOn = $0 }))
    }
}
