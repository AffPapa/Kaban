// Настройки программы (UserDefaults): поисковик, вкладки, внешние ссылки. Показывает их окно настроек.
import Foundation

/// Где у окна вкладки. Полоса сверху есть всегда, кроме «Только слева» при показанном левом меню: закрыли меню —
/// полоса возвращается. `both` — полоса и левое меню разом (его включает кнопка «Боковая панель вкладок»).
enum TabLayout: String, CaseIterable, Sendable {
    case separate, compact, vertical, both
    var title: String {
        switch self {
        case .separate: String(localized: "Сверху")
        case .compact: String(localized: "Компактная")
        case .both: String(localized: "Сверху и слева")
        case .vertical: String(localized: "Только слева")
        }
    }
    /// В раскладке есть левое меню вкладок.
    var hasSideList: Bool { self == .vertical || self == .both }
}

/// Разовый перенос (N4, 28.12.2026). Раньше кнопка «Боковая панель вкладок» сама включала раскладку «только слева»:
/// полоса вкладок пропадала и после закрытия меню не возвращалась. Поэтому сохранённое «только слева» выбором человека
/// не считаем и один раз ставим «Сверху и слева»: полоса на месте, левое меню — как было. Дальше «Только слева» —
/// только явный выбор в настройках или меню «Вид».
@MainActor
enum TabLayoutFix {
    static let key = "tabLayoutFixN4"
    static func run(_ db: AppDatabase) {
        guard db.setting(key) == nil else { return }
        if db.setting("tabLayout") == TabLayout.vertical.rawValue { db.setSetting("tabLayout", TabLayout.both.rawValue) }
        db.setSetting(key, "1")
    }
}

/// Куда открывать внешние ссылки (из других приложений).
enum ExternalLinkMode: String, CaseIterable, Sendable {
    case ask, lastActive, fixed
    var title: String { switch self { case .ask: String(localized: "Спрашивать профиль"); case .lastActive: String(localized: "В последнем активном окне"); case .fixed: String(localized: "Всегда в выбранном профиле") } }
}

@MainActor
final class AppSettings {
    private let db: AppDatabase
    init(database: AppDatabase) { db = database; TabLayoutFix.run(database) }

    private func get(_ k: String, _ d: String) -> String { db.setting(k) ?? d }
    private func set(_ k: String, _ v: String) { db.setSetting(k, v) }

    var searchEngine: SearchEngine {
        get { SearchEngine(rawValue: get("searchEngine", Locale.current.region?.identifier == "RU" ? "yandex" : "google")) ?? .google }
        set { set("searchEngine", newValue.rawValue) }
    }
    var searchSuggestions: Bool { get { get("searchSuggestions", "1") == "1" } set { set("searchSuggestions", newValue ? "1" : "0") } }
    var developerMode: Bool { get { get("developerMode", "0") == "1" } set { set("developerMode", newValue ? "1" : "0") } }
    var tabLayout: TabLayout { get { TabLayout(rawValue: get("tabLayout", "separate")) ?? .separate } set { set("tabLayout", newValue.rawValue) } }
    /// «Прятать полосу при одной вкладке» (как в Safari). Выключено: полоса вкладок видна всегда (N7, 28.12.2026).
    static let hideLoneTabStripKey = "hideLoneTabStrip"
    var hideLoneTabStrip: Bool { get { get(Self.hideLoneTabStripKey, "0") == "1" } set { set(Self.hideLoneTabStripKey, newValue ? "1" : "0") } }
    var blockerEnabled: Bool { get { get("blocker", "1") == "1" } set { set("blocker", newValue ? "1" : "0") } }
    var firstRunDone: Bool { get { get("firstRunDone", "0") == "1" } set { set("firstRunDone", newValue ? "1" : "0") } }
    var controlCenterOpen: Bool { get { get("ccOpen", "0") == "1" } set { set("ccOpen", newValue ? "1" : "0") } }
    var passwordsTouchID: Bool { get { get("passwordsTouchID", "1") == "1" } set { set("passwordsTouchID", newValue ? "1" : "0") } }
    var offerSavePasswords: Bool { get { get("offerSavePasswords", "1") == "1" } set { set("offerSavePasswords", newValue ? "1" : "0") } }
    var cookieBannerAutoClose: Bool { get { get("cookieBanners", "0") == "1" } set { set("cookieBanners", newValue ? "1" : "0") } }
    var restoreSession: Bool { get { get("restoreSession", "1") == "1" } set { set("restoreSession", newValue ? "1" : "0") } }
    /// «Начинать профиль с чистого окна»: вкладки закрытого профиля не запоминаются (`WindowParking`).
    var startsClean: Bool { get { get("startsClean", "0") == "1" } set { set("startsClean", newValue ? "1" : "0") } }
    var externalLinkMode: ExternalLinkMode {
        get { ExternalLinkMode(rawValue: get("externalLinkMode", "lastActive")) ?? .lastActive }
        set { set("externalLinkMode", newValue.rawValue) }
    }
    var externalLinkProfile: UUID? {
        get { UUID(uuidString: get("externalLinkProfile", "")) }
        set { set("externalLinkProfile", newValue?.uuidString ?? "") }
    }
    var hibernateAfterMinutes: Int { get { Int(get("hibernateMin", "30")) ?? 30 } set { set("hibernateMin", String(newValue)) } }
    /// Число непрочитанного из заголовков страниц: на вкладке, в таблице профилей и на значке программы в Dock.
    var showUnread: Bool { get { get("showUnread", "1") == "1" } set { set("showUnread", newValue ? "1" : "0") } }
    /// «Скрывать логины»: в столбце «Аккаунты», его подсказке и ⌘K имя входа показывается как «a•••@mail.com» (`LoginMask`).
    var hideLogins: Bool { get { get("hideLogins", "0") == "1" } set { set("hideLogins", newValue ? "1" : "0") } }
    /// «Скрывать имя профиля в окне» (`ProfileNameMask`).
    var hideProfileNames: Bool { get { get("hideProfileNames", "0") == "1" } set { set("hideProfileNames", newValue ? "1" : "0") } }
    /// «Раскладывать загрузки по профилям»: «Загрузки/Kaban/<профиль>/» (`DownloadManager.folder`).
    var downloadsByProfile: Bool { get { get("downloadsByProfile", "0") == "1" } set { set("downloadsByProfile", newValue ? "1" : "0") } }
    /// Панель избранного по умолчанию скрыта, как в Safari; выбор пользователя сохраняется.
    var showBookmarksBar: Bool { get { get("bookmarksBar", "0") == "1" } set { set("bookmarksBar", newValue ? "1" : "0") } }

    /// Полоса значков панели сайтов в окнах профилей (Вид → «Панель сайтов»); по умолчанию показана.
    var showSidePanel: Bool { get { get("sidePanel", "1") == "1" } set { set("sidePanel", newValue ? "1" : "0") } }
    /// То же в пульте (KK37): полоса значков у правого края пульта; по умолчанию показана, помнится отдельно от окон профилей.
    var showPultSidePanel: Bool { get { get("pultSidePanel", "1") == "1" } set { set("pultSidePanel", newValue ? "1" : "0") } }

    /// Сайты, скрытые крестиком из «Часто посещаемых» на стартовой странице профиля.
    func hiddenTopSites(_ profileID: UUID) -> Set<String> {
        Set(get("hiddenTop." + profileID.uuidString, "").split(separator: "\n").map(String.init))
    }
    func setTopSite(_ host: String, hidden: Bool, profileID: UUID) {
        var s = hiddenTopSites(profileID)
        if hidden { s.insert(host) } else { s.remove(host) }
        set("hiddenTop." + profileID.uuidString, s.sorted().joined(separator: "\n"))
    }
}

/// Решение, в каком профиле открыть внешнюю ссылку. Чистая логика (тестируется).
enum ExternalLinkRouter {
    enum Decision: Equatable { case open(UUID), ask }

    static func decide(mode: ExternalLinkMode, fixed: UUID?, lastActive: UUID?, activeProfiles: [UUID]) -> Decision {
        // Человек назначил ссылкам профиль, а тот ушёл в архив: единственный оставшийся — другой аккаунт, молча туда нельзя.
        if mode == .fixed, let f = fixed, !activeProfiles.contains(f) { return .ask }
        if activeProfiles.count == 1 { return .open(activeProfiles[0]) }
        switch mode {
        case .ask: return .ask
        case .fixed:
            if let f = fixed, activeProfiles.contains(f) { return .open(f) }
            return .ask
        case .lastActive:
            if let l = lastActive, activeProfiles.contains(l) { return .open(l) }
            return activeProfiles.first.map(Decision.open) ?? .ask
        }
    }
}
