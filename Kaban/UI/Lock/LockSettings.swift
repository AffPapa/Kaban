import Foundation

/// Настройки замка Kaban — в общей таблице настроек (новой версии базы нет).
@MainActor
enum LockSettings {
    private static var db: AppDatabase { BrowserApp.shared.database }

    /// «Замок Kaban». По умолчанию выключен. Менять — через `KabanLock.setEnabled` (с подтверждением владельца).
    static var isEnabled: Bool {
        get { db.setting("lock.enabled") == "1" }
        set { db.setSetting("lock.enabled", newValue ? "1" : "0") }
    }

    /// Таблица настроек не читается: «выключен» в таком ответе — не решение человека, и Kaban запирается, как при
    /// включённом замке (`KabanLock.lock`), — иначе запуск с занятой или повреждённой базой показал бы окна без
    /// подтверждения. Подменяется в тестах.
    static var settingsUnreadable: @MainActor () -> Bool = { BrowserApp.shared.database.settingsUnreadable }

    /// Через сколько минут бездействия запирать; 0 — не запирать по бездействию.
    static var idleMinutes: Int {
        get {
            let m = db.setting("lock.idleMinutes").flatMap(Int.init) ?? LockPolicy.defaultIdleMinutes
            return LockPolicy.idleChoices.contains(m) ? m : LockPolicy.defaultIdleMinutes
        }
        set { db.setSetting("lock.idleMinutes", String(LockPolicy.idleChoices.contains(newValue) ? newValue : LockPolicy.defaultIdleMinutes)) }
    }
}

/// Правила замка без окон и системы (чистые функции — проверяются напрямую).
enum LockPolicy {
    /// Сроки бездействия на выбор, в минутах; 0 — «никогда».
    static let idleChoices = [0, 1, 5, 15, 30, 60]
    static let defaultIdleMinutes = 5
    /// Как часто сверять бездействие, секунд.
    static let idleCheckEvery: TimeInterval = 20
    /// Страховочная уборка окон у запертого Kaban и её допуск. Главную работу делают события окон и сверка на каждом
    /// витке главного потока (`KabanLock.startSweeping`), поэтому таймер редкий.
    static let sweepEvery: TimeInterval = 10
    static let sweepSlack: TimeInterval = 2
    /// Столько сверок на витке подряд, каждая из которых что-то убирала, — и уборка переходит на таймер раз в
    /// `sweepFallbackEvery` секунды: окно, которое не удаётся убрать, не должно крутить главный поток.
    static let sweepBurst = 8
    static let sweepFallbackEvery: TimeInterval = 0.5

    /// Пора ли запирать: человек не трогал клавиатуру и мышь `idleSeconds` секунд, срок — `minutes` минут.
    static func idleExpired(idleSeconds: TimeInterval, minutes: Int) -> Bool {
        minutes > 0 && idleSeconds >= TimeInterval(minutes) * 60
    }

    /// Подпись срока в настройках.
    static func idleTitle(_ minutes: Int) -> String {
        switch minutes {
        case 0: String(localized: "Никогда")
        case 1: String(localized: "1 минута")
        case 60: String(localized: "1 час")
        default: String(localized: "\(minutes) минут")
        }
    }

    /// Служебные окна самой системы (строка меню, полноэкранный режим, сенсорная панель): в них нет ничего от Kaban,
    /// и трогать их нельзя — замок их не убирает.
    static let systemWindowPrefixes = ["NSStatusBar", "NSMenuWindowManager", "NSCarbonMenu", "_NSFullScreen", "NSToolbarFullScreen", "TUINS", "NSTouchBar"]

    static func isSystemWindow(className: String) -> Bool {
        systemWindowPrefixes.contains { className.hasPrefix($0) }
    }
}
