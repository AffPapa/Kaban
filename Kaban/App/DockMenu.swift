import AppKit

/// Меню значка Kaban в Dock (правая кнопка): закреплённые и недавние профили, «Не беспокоить», «Скрыть все окна».
/// Зовёт `AppDelegate.applicationDockMenu`. Список окон, «Параметры» и «Завершить» система дописывает сама.
@MainActor
enum DockMenu {
    nonisolated static let profileLimit = 8
    /// Система читает меню сразу, но нажатие приходит позже — пункты должны дожить до него.
    private static var shown: NSMenu?

    static func build() -> NSMenu {
        let menu = NSMenu()
        shown = menu
        let lock = KabanLock.shared
        // Заперт или скрыт — ни профилей, ни их числа: значок в Dock виден любому, кто подошёл к Mac.
        guard lock.isOpen else {
            menu.addItem(ClosureMenuItem(plain: lock.isLocked ? String(localized: "Отпереть Kaban…") : String(localized: "Показать окна Kaban")) {
                AppFocus.activate()
                lock.requestUnlock()
            })
            return menu
        }
        let app = BrowserApp.shared
        for p in profiles(app.profiles.active) {
            // «Скрывать имя профиля» — в меню то же, что в заголовке окна: без имени.
            let it = ClosureMenuItem(plain: ProfileNameMask.title(p)) { app.windows.open(urls: [], in: .persistent(p.id)) }
            it.image = ProfileChipColors.dot(p.color)
            menu.addItem(it)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        QuietMenuDelegate.addItems(to: menu)
        // Подменю в Dock само себя не заполняет: система забирает меню целиком в момент показа.
        if let quiet = menu.items.last?.submenu { QuietMenuDelegate.shared.menuNeedsUpdate(quiet) }
        menu.addItem(ClosureMenuItem(title: "Скрыть все окна") { lock.hideAll() })
        return menu
    }

    /// Закреплённые, за ними недавно открытые (свежие первыми) — всего не больше `profileLimit`. Ни разу не открытые не показываются.
    nonisolated static func profiles(_ all: [Profile]) -> [Profile] {
        let pinned = all.filter(\.pinned)
        let recent = all.filter { !$0.pinned && $0.lastOpenedAt != nil }.sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
        return Array((pinned + recent).prefix(profileLimit))
    }
}
