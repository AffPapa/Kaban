import SwiftUI

/// Строки настроек в ⌘K: каждая открывает свою вкладку, прокручивает к себе и на секунду подсвечивается.
extension SettingsRow {
    /// Подсветка держится столько — успеть найти глазами.
    static let highlightTime: TimeInterval = 1.8

    /// Название на экране и слова поиска — рядом, чтобы новая строка получала их вместе.
    private var words: (title: String, keywords: [String]) {
        switch self {
        case .defaultBrowser: (String(localized: "Браузер по умолчанию"), ["по умолчанию", "default browser"])
        case .restore: (String(localized: "Открывать окна и вкладки прошлого сеанса"), ["восстановить вкладки", "restore session"])
        case .startsClean: (String(localized: "Начинать профиль с чистого окна"), ["вкладки", "закрытый профиль", "пустое окно", "clean window", "tabs"])
        case .macStart: (String(localized: "Запускать вместе с Mac"), ["автозапуск", "при входе", "объекты входа", "launch at login", "startup", "login items"])
        case .search: (String(localized: "Поисковая система"), ["яндекс", "google", "search engine"])
        case .suggestions: (String(localized: "Подсказки поисковика в адресной строке"), ["search suggestions"])
        case .downloadFolders: (String(localized: "Раскладывать загрузки по профилям"), ["папка загрузок", "куда скачивать", "свои папки", "download location", "downloads folder"])
        case .howItWorks: (String(localized: "Знакомство с Kaban"), ["обучение", "приветствие", "tour"])
        case .launch: (String(localized: "При запуске открывать"), ["при запуске", "начальный раздел", "launch"])
        case .menuBarIcon: (String(localized: "Значок в строке меню"), ["менюбар", "возле часов", "трей", "menu bar", "tray"])
        case .homeLook: (String(localized: "Таблица и блоки «Главной»"), ["таблица профилей", "размер строк", "блоки", "home table"])
        case .sidebar: (String(localized: "Боковое меню"), ["порядок меню", "левое меню пульта", "значки", "свернуть меню", "sidebar", "collapse sidebar", "icons only"])
        case .browserLook: (String(localized: "Панель инструментов и новая вкладка"), ["кнопки", "избранное", "стартовая страница", "toolbar", "favorites", "new tab"])
        case .tabs: (String(localized: "Полоса вкладок"), ["вертикальные вкладки", "вкладки слева", "вкладки сверху", "одна вкладка", "прятать полосу", "tab layout", "single tab"])
        case .theme: (String(localized: "Тема Kaban"), ["тёмная", "светлая", "dark mode", "theme"])
        case .resetLook: (String(localized: "Вернуть вид как был"), ["сбросить", "reset look"])
        case .blocker: (String(localized: "Блокировать рекламу и трекеры"), ["реклама", "ad blocker"])
        case .consent: (String(localized: "Закрывать окна согласия на куки"), ["баннеры", "cookie banner"])
        case .externalLinks: (String(localized: "Ссылки из других приложений"), ["внешние ссылки", "external links"])
        case .linkRules: (String(localized: "Сайт со своим профилем"), ["правила ссылок", "link rules"])
        case .unread: (String(localized: "Показывать число непрочитанного"), ["значок в dock", "badge"])
        case .siteNotifications: (String(localized: "Показывать уведомления сайтов"), ["текст сообщения", "имя профиля в уведомлении", "notifications"])
        case .lock: (String(localized: "Замок Kaban"), ["touch id", "запирать", "бездействие", "lock"])
        case .hideLogins: (String(localized: "Скрывать логины"), ["показ экрана", "hide logins"])
        case .hideProfileNames: (String(localized: "Скрывать имя профиля в окне"), ["показ экрана", "созвон", "скриншот", "спрятать имя", "screen sharing", "hide profile name"])
        case .passwords: (String(localized: "Настройки паролей"), ["сохранять пароли", "passwords"])
        case .privacy: (String(localized: "Приватность"), ["политика", "privacy policy"])
        case .autoWarm: (String(localized: "Прогревать новые профили"), ["автопрогрев", "auto warm-up"])
        case .warmTraffic: (TrafficSaverWords.warmToggle, ["экономия трафика", "traffic"])
        case .warmLists: (String(localized: "Маршруты и время прогрева"), ["расписание прогрева", "списки сайтов", "warm-up schedule"])
        case .backupNow: (String(localized: "Сделать копию сейчас…"), ["бэкап", "backup"])   // «Копия базы» — уже название вкладки
        case .backupSchedule: (String(localized: "Копия сама по расписанию"), ["хранить копий", "пароль копий", "backup schedule"])
        case .backupRestore: (String(localized: "Возврат из копии"), ["восстановить базу", "restore backup"])
        case .developer: (String(localized: "Режим разработчика"), ["инспектор", "отладка", "developer mode"])
        case .sleep: (String(localized: "Сон фоновых вкладок"), ["память", "усыплять", "tab sleep"])
        case .cleanup: (String(localized: "Данные без владельца"), ["освободить место", "clean up"])
        case .separateWindow: (String(localized: "Настройки — отдельным окном"), ["окно настроек", "вкладка настроек", "settings window", "settings tab"])
        }
    }
    /// Как строка называется на экране.
    var title: String { words.title }
    /// Другие слова, которыми это называют (на обоих языках).
    var keywords: [String] { words.keywords }

    var tab: SettingsTab { SettingsTab.allCases.first { $0.sections.joined().contains(self) } ?? .general }

    @MainActor static var quickOpenCommands: [QuickOpenCommand] {
        allCases.map { row in
            QuickOpenCommand("settings.row.\(row.rawValue)", String(localized: "Настройки: \(row.title)"), row.tab.systemImage, row.keywords) { _ in
                SettingsWindow.show(row: row)
            }
        }
    }
}

extension SettingsWindow {
    /// Открыть вкладку этой строки и показать саму строку.
    static func show(row: SettingsRow) {
        guard KabanLock.shared.gate("settings", ask: false, later: { show(row: row) }) else { return }
        SettingsPlace.open(row.tab, row: row)
    }
}

/// Прокрутка к найденной строке: вкладка бывает выше окна.
struct SettingsRowFinder: ViewModifier {
    @ObservedObject private var live = SettingsLive.shared
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        content
            .onAppear { reveal(live.highlighted) }
            .onChange(of: live.highlighted) { _, row in reveal(row) }
    }

    private func reveal(_ row: SettingsRow?) {
        if let row { proxy.scrollTo(row, anchor: .center) }
    }
}
