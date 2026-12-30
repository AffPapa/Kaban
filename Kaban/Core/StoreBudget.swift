import AppKit
import WebKit

/// Запас WebKit на число разных профилей (записка `docs/redesign/записки/L.md`).
///
/// Что известно из опытов на macOS 27.2: сетевой процесс WebKit обслуживает 174 разных хранилища профилей
/// (`WKWebsiteDataStore(forIdentifier:)`); у 175-го и следующих данные сайтов на диск не пишутся — localStorage,
/// IndexedDB, Cache API и файлы сайта (OPFS) молча не работают, куки и sessionStorage работают. Загрузки перестают
/// сохраняться ещё раньше — со 172-го («Cannot create file»), сразу во всех профилях (опыт `downloads`, 25.12.2026). Повторное открытие
/// уже знакомого хранилища счёт не тратит. Счёт обнуляется только вместе с сетевым процессом, а он сменяется, когда
/// в программе не остаётся ни одного живого хранилища (ни окна, ни прогрева, ни частного окна), — или при перезапуске.
///
/// Здесь — числа и слова в одном месте; сам счёт ведёт `DataStoreRegistry`.
enum StoreBudget {
    /// Сколько разных хранилищ профилей WebKit обслуживает за жизнь одного сетевого процесса (замер).
    static let webKitLimit = 174
    /// Порог с запасом: дойдя до него, автоматы новых профилей не открывают, а человеку показывается строка.
    static let threshold = 150
    /// Запас сверх порога для чатов Telegram: 165 — с отступом от 172, где WebKit перестаёт сохранять данные.
    static let chatReserve = 15
    /// Хранилище, которым никто не пользуется дольше этого, отпускается (окно закрыто, прогрев кончился).
    static let idleRelease: TimeInterval = 120
    /// Сколько программа должна прожить совсем без хранилищ и окон, чтобы считать сетевой процесс WebKit сменившимся.
    /// После закрытия последней страницы WebKit держит хранилище ещё до ~30 с (замер), отсюда запас.
    static let resetQuiet: TimeInterval = 60
    /// Как часто реестр проверяет, что можно отпустить.
    static let sweepEvery: TimeInterval = 20

    static let barKey = "store-budget"

    /// Строка для окна профиля и пульта.
    static var notice: String {
        String(localized: "С запуска открыто больше \(threshold) профилей. Новые могут не сохранять входы на сайтах, а загрузки — не сохраняться. Завершите Kaban и откройте снова")
    }
    /// Загрузка не сохранилась, потому что запас исчерпан.
    static var downloadFailed: String {
        String(localized: "С запуска открыто слишком много профилей, macOS не даёт сохранить файл. Завершите Kaban, откройте снова и повторите загрузку")
    }
    /// Строка прогрева, пока в программе открыты окна (сам прогрев не продолжится).
    static var warmWaitsRestart: String { String(localized: "Прогрев продолжится после перезапуска Kaban") }
    /// Строка прогрева, когда окон нет: счёт обнулится сам, как только закончатся идущие проходы.
    static var warmWaitsShort: String { String(localized: "Прогрев продолжится сам через несколько минут") }
    /// Какая из двух строк прогрева верна сейчас.
    @MainActor static var warmWaits: String { BrowserApp.shared.registry.budgetResetsItself ? warmWaitsShort : warmWaitsRestart }
    /// Кнопка строки «больше 150»: человек открывает Kaban сам — окна вернутся, если включено восстановление сеанса.
    /// Перезапуск одной кнопкой — у счётчика в боковом меню пульта (`AppRelaunch`, ниже).
    static var quitTitle: String { String(localized: "Завершить Kaban") }
    /// Подсказка кнопки: что будет после нажатия.
    static var quitHint: String { String(localized: "Kaban закроется. Откройте его снова — счёт профилей начнётся с нуля") }

    /// Завершить программу обычным путём (тот же, что ⌘Q: сеанс сохраняется).
    @MainActor static func quit() { NSApp.terminate(nil) }
}

// MARK: Счётчик заранее: «Открыто с запуска: 120 из 150»

extension StoreBudget {
    /// Что показывает счётчик в боковом меню пульта. `warns` — порог близко (значок предупреждения).
    struct Counter: Equatable {
        var used: Int
        var limit: Int
        var warns: Bool
    }

    /// Счётчик виден, когда занято две трети порога (100 из 150), и предупреждает за пятую часть до него (с 120).
    /// До этого его нет: тому, кто открывает десяток профилей в день, он не нужен. Порога нет (тесты) — счётчика нет.
    static func counter(used: Int, limit: Int) -> Counter? {
        guard limit >= 0, used >= limit - limit / 3 else { return nil }
        return Counter(used: used, limit: limit, warns: used >= limit - limit / 5)
    }

    /// Счётчик для общего счёта программы.
    @MainActor static var counter: Counter? {
        let r = BrowserApp.shared.registry
        return counter(used: r.budgetUsed, limit: r.threshold)
    }

    static func counterTitle(_ c: Counter) -> String { String(localized: "Открыто с запуска: \(c.used) из \(c.limit)") }
    /// Подсказка счётчика: что это за число и что с ним делать.
    static var counterHint: String {
        String(localized: "Сколько разных профилей открыто или прогрето с запуска Kaban. После \(threshold) новые профили могут не сохранять входы на сайтах. Перезапуск начинает счёт с нуля")
    }
    static var restartTitle: String { String(localized: "Перезапустить Kaban") }
    /// Подсказка кнопки: что будет после нажатия.
    static var restartHint: String {
        String(localized: "Kaban закроется и откроется снова: окна и вкладки профилей вернутся, счёт начнётся с нуля. Частные окна не вернутся")
    }

    /// В счёт попал ещё один профиль: счётчик пульта перечитывается. Отдельно от `changed` — та рассылка для
    /// перехода через порог и будит прогрев, а эта приходит на каждый новый профиль.
    @MainActor static func counted() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: .kabanStoreBudgetCounted, object: nil) }
    }
}

// MARK: Перезапуск программы с возвратом окон

/// «Перезапустить Kaban»: программа завершается обычным путём (как ⌘Q — сеанс сохранён), а открывает её снова
/// маленький помощник — системная оболочка, которая ждёт, пока уходящая программа совсем закончится, и только потом
/// зовёт `open`. Двух копий Kaban над одними данными профилей не бывает ни на миг: помощник узнаёт о конце программы
/// по закрытию канала, который держит только она, и после этого ждёт ещё секунду, пока уйдут процессы WebKit.
/// Окна и вкладки возвращаются и у тех, кто выключил «Открывать окна и вкладки прошлого сеанса»: перезапуск ставит
/// отметку «вернуть один раз» (`restoreOnceKey`).
/// Помощник не запустился или система не дала ему открыть программу — Kaban просто закрыт, как после «Завершить
/// Kaban»; при следующем запуске окна вернутся по той же отметке.
@MainActor
enum AppRelaunch {
    /// Настройка-отметка: при следующем запуске вернуть окна прошлого сеанса один раз.
    static let restoreOnceKey = "relaunch.restoreOnce"
    /// Сколько помощник ждёт после конца программы (процессы WebKit уходящей копии закрывают свои файлы).
    static let settleSeconds = 1

    /// Что делает кнопка. Подменяется в тестах: под автотестами настоящий перезапуск не выполняется никогда.
    static var perform: @MainActor () -> Void = { AppRelaunch.relaunchNow() }
    /// Завершение программы. Подменяется в тестах.
    static var terminate: @MainActor () -> Void = { NSApp.terminate(nil) }
    /// Чем помощник открывает программу. Подменяется в тестах безобидной командой.
    static var openCommand = "/usr/bin/open -n"
    /// Путь к программе, которую откроет помощник.
    static var appPath: () -> String = { Bundle.main.bundlePath }

    /// Нажата «Перезапустить Kaban».
    static func request() { perform() }

    /// Команды помощника: ждать конца ввода (канал закрылся — программа закончилась), подождать, открыть программу.
    /// Путь передаётся отдельным аргументом (`$1`), а не вклеивается в текст команд: пробелы и кавычки в нём безопасны.
    static func helperArguments(appPath: String, command: String = openCommand, settle: Int = settleSeconds) -> [String] {
        ["-c", "read -r _; /bin/sleep \(settle); exec \(command) \"$1\"", "sh", appPath]
    }

    /// Запустить помощника. Возвращает его процесс и канал: пока программа жива и держит канал, помощник ждёт.
    static func startHelper(arguments: [String]) throws -> (process: Process, hold: Pipe) {
        let hold = Pipe()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = arguments
        p.standardInput = hold
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        return (p, hold)
    }

    /// Помощник и его канал живут до конца программы: отпустить канал раньше — помощник откроет вторую копию.
    private static var helper: (process: Process, hold: Pipe)?

    static func relaunchNow() {
        guard NSClassFromString("XCTestCase") == nil else { return }   // под автотестами — никогда, даже по ошибке теста
        markRestoreOnce()
        helper = try? startHelper(arguments: helperArguments(appPath: appPath()))
        terminate()
        // Сюда доходим, только если завершение отменено: перезапуска не будет — помощника снять, отметку убрать.
        helper?.process.terminate()
        helper = nil
        _ = consumeRestoreOnce()
    }

    static func markRestoreOnce() { BrowserApp.shared.database.setSetting(restoreOnceKey, "1") }

    /// Запуск после «Перезапустить Kaban»? Отметка снимается: окна возвращаются по ней один раз.
    static func consumeRestoreOnce() -> Bool {
        let db = BrowserApp.shared.database
        guard db.setting(restoreOnceKey) != nil else { return false }
        db.setSetting(restoreOnceKey, nil)
        return true
    }
}

extension StoreBudget {
    /// Счёт изменился: строки пульта, раздела «Прогрев» и карточек перечитываются.
    @MainActor static func changed(_ storeUUID: UUID? = nil) {
        NotificationCenter.default.post(name: .kabanStoreBudgetChanged, object: storeUUID)
        AutoWarm.shared.objectWillChange.send()
        NotificationCenter.default.post(name: .kabanAutoWarmChanged, object: nil)
    }
}

extension Notification.Name {
    /// Счёт хранилищ изменился: перейдён порог, счёт обнулён или открыт профиль за порогом (object — его store_uuid).
    static let kabanStoreBudgetChanged = Notification.Name("kaban.storebudget.changed")
    /// В счёт хранилищ попал ещё один профиль (счётчик «Открыто с запуска: N из 150» в пульте).
    static let kabanStoreBudgetCounted = Notification.Name("kaban.storebudget.counted")
}

/// Полоска «С запуска открыто больше 150 профилей…» в окнах профиля, открытого за порогом. Страница под ней работает.
@MainActor
enum StoreBudgetNotice {
    /// Окна, где человек полоску закрыл: второй раз в том же окне не показываем.
    private static var dismissed: Set<ObjectIdentifier> = []

    /// Показать полоску во всех окнах профиля с этим хранилищем. Зовётся из реестра на следующем витке: окно,
    /// ради которого хранилище заводилось, к этому моменту уже в списке окон.
    static func show(storeUUID: UUID) {
        let app = BrowserApp.shared
        guard app.registry.isLate(storeUUID), let p = app.profiles.profiles.first(where: { $0.storeUUID == storeUUID }) else { return }
        for wc in app.windows.controllers where wc.ref == .persistent(p.id) { show(in: wc) }
    }

    static func show(in wc: BrowserWindowController) {
        let id = ObjectIdentifier(wc)
        guard wc.infoBar(StoreBudget.barKey) == nil, !dismissed.contains(id) else { return }
        let bar = InfoBarView(key: StoreBudget.barKey, symbol: "exclamationmark.triangle", tint: .systemOrange, text: StoreBudget.notice,
                              actions: [InfoBarAction(title: StoreBudget.quitTitle) { StoreBudget.quit() }])
        bar.buttons.first?.toolTip = StoreBudget.quitHint
        bar.onDismiss = { dismissed.insert(id) }
        wc.showInfoBar(bar)
    }

    /// Счёт обнулён — полоски больше не к месту.
    static func hideAll() {
        for wc in BrowserApp.shared.windows.controllers { wc.infoBar(StoreBudget.barKey)?.dismiss() }
        dismissed = []
    }
}
