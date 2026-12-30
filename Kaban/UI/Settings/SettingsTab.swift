// Список вкладок окна настроек и строк в них — по нему ищет поиск настроек.
import Foundation

/// Одна строка (или неразрывная группа строк) окна настроек. Каждая стоит ровно на одной вкладке — `SettingsTab.sections`.
enum SettingsRow: String, CaseIterable {
    case defaultBrowser, restore, startsClean, macStart, search, suggestions, downloadFolders, howItWorks
    case launch, menuBarIcon, homeLook, sidebar, browserLook, tabs, theme, resetLook
    case blocker, consent, externalLinks, linkRules
    case unread, siteNotifications
    case lock, hideLogins, hideProfileNames, passwords, privacy
    case autoWarm, warmTraffic, warmLists
    case backupNow, backupSchedule, backupRestore
    case developer, sleep, cleanup, separateWindow
}

/// Разделы настроек (вкладка «Настройки» в окне браузера и запасное окно). Порядок здесь = порядок в списке слева (или значков сверху),
/// порядок в `sections` = порядок на экране.
enum SettingsTab: String, CaseIterable {
    case general, look, sites, notifications, protection, warm, backup, advanced

    /// Название и значок.
    private var look: (title: String, systemImage: String) {
        switch self {
        case .general: (String(localized: "Основные"), "gearshape")
        case .look: (String(localized: "Вид (настройки)", defaultValue: "Вид"), "paintbrush")   // по-английски не «View», как у меню
        case .sites: (String(localized: "Сайты"), "globe")
        case .notifications: (String(localized: "Уведомления"), "bell.badge")
        case .protection: (String(localized: "Защита"), "lock")
        case .warm: (String(localized: "Прогрев"), ControlPane.robot.systemImage)
        case .backup: (String(localized: "Копия базы"), "externaldrive")
        case .advanced: (String(localized: "Дополнительно"), "gearshape.2")
        }
    }
    var title: String { look.title }
    var systemImage: String { look.systemImage }

    /// Блоки вкладки: внутренний список — строки одного блока.
    var sections: [[SettingsRow]] {
        switch self {
        case .general: [[.defaultBrowser], [.search, .suggestions], [.restore, .startsClean, .macStart], [.downloadFolders], [.howItWorks]]
        case .look: [[.launch, .menuBarIcon], [.theme], [.tabs, .browserLook], [.homeLook, .sidebar], [.resetLook]]
        case .sites: [[.blocker, .consent], [.externalLinks, .linkRules]]
        case .notifications: [[.unread], [.siteNotifications]]
        case .protection: [[.lock], [.hideLogins, .hideProfileNames, .passwords], [.privacy]]
        case .warm: [[.autoWarm, .warmTraffic], [.warmLists]]
        case .backup: [[.backupNow, .backupSchedule], [.backupRestore]]
        case .advanced: [[.separateWindow], [.developer], [.sleep, .cleanup]]
        }
    }

    /// По каким словам вкладка находится в ⌘K (поиска в самом окне нет).
    var keywords: [String] {
        switch self {
        case .general: ["поисковик", "чистое окно", "вкладки профиля", "clean window", "поисковая система", "браузер по умолчанию", "прошлый сеанс", "подсказки", "знакомство", "как это работает", "папка загрузок", "search engine", "default browser", "downloads folder"]
        case .look: ["внешний вид", "оформление", "начальная страница", "стартовая страница", "главная вкладка", "при запуске", "порядок меню", "боковое меню", "тема", "тёмная", "светлая",
                     "таблица на главной", "размер строк", "окно браузера", "полоса вкладок", "вид вкладок", "вернуть вид", "appearance", "start page", "open at launch",
                     "sidebar order", "theme", "dark mode", "table on home", "tab layout", "reset look"]
        case .sites: ["реклама", "трекеры", "согласие на куки", "ссылки из других приложений", "профиль для ссылок", "блокировщик", "баннеры", "ad blocker", "consent", "external links"]
        case .notifications: ["число непрочитанного", "текст сообщения", "уведомления сайтов", "непрочитанное", "значок в dock", "notification settings", "badges"]
        case .protection: ["замок", "touch id", "скрывать логины", "политика приватности", "запирать", "пароль на kaban", "lock", "hide logins", "privacy"]
        case .warm: ["прогревать новые профили", "без картинок", "автопрогрев", "расписание прогрева", "warm-up settings"]
        case .backup: ["расписание копий", "пароль копий", "хранить копий", "резервная копия", "бэкап", "восстановить", "backup schedule"]
        case .advanced: ["режим разработчика", "сон вкладок", "данные без владельца", "память", "отладка", "инспектор", "очистка", "настройки окном", "developer mode", "tab sleep", "advanced", "settings window"]
        }
    }

    /// Команды ⌘K: само окно и каждая его вкладка.
    @MainActor static var quickOpenCommands: [QuickOpenCommand] {
        allCases.map { tab in
            QuickOpenCommand("settings.\(tab.rawValue)", String(localized: "Настройки: \(tab.title)"), tab.systemImage, tab.keywords) { _ in
                SettingsWindow.show(tab)
            }
        }
    }
}
