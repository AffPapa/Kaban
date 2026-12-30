import AppIntents
import AppKit

/// Почему команда из «Команд», Spotlight или Siri не выполнена. Слова — для человека; имён профилей, адресов прокси
/// и причин отказа прокси в них нет: ответ команды виден и озвучивается вне Kaban.
enum KabanIntentError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case notReady
    case locked
    case noProfile
    case archived
    case noGroup
    case emptyGroup
    case noTemplate
    case badAddress
    case badCount(Int)
    case budget
    case notEnoughProxies(have: Int, need: Int)
    case notCreated(done: Int, need: Int)
    case nothingToWarm
    case chooseProfiles
    case noProxies
    case offline
    case noScenario
    case chooseScenarioProfiles
    case scenarioRefused(String)
    case chooseFilter
    case noPass

    var text: String {
        switch self {
        case .notReady: String(localized: "Kaban ещё запускается. Повторите команду чуть позже.")
        case .locked: String(localized: "Kaban заперт. Отоприте его и повторите команду.")
        case .noProfile: String(localized: "Такого профиля в Kaban нет.")
        case .archived: String(localized: "Профиль в архиве. Верните его из архива и повторите команду.")
        case .noGroup: String(localized: "Такой группы в Kaban нет.")
        case .emptyGroup: String(localized: "В группе нет профилей, которые можно открыть.")
        case .noTemplate: String(localized: "Такого шаблона в Kaban нет.")
        case .badAddress: String(localized: "Адрес не подходит: нужен сайт, который начинается с http или https.")
        case .badCount(let limit): String(localized: "Одной командой можно создать от 1 до \(limit) профилей.")
        case .budget: String(localized: "С запуска открыто слишком много профилей. Перезапустите Kaban, и счёт начнётся с нуля.")
        case .notEnoughProxies(let have, let need):
            String(localized: "Профили не созданы: по шаблону каждому нужен свободный рабочий прокси, есть \(have) из \(need).")
        case .notCreated(let done, let need): String(localized: "Создано профилей: \(done) из \(need). Остальные записать не удалось.")
        case .nothingToWarm: String(localized: "Прогревать некого: у выбранных профилей нет прокси, они в архиве или уже прогреваются.")
        case .chooseProfiles: String(localized: "Выберите профили или группу для прогрева.")
        case .noProxies: String(localized: "В Kaban нет ни одного прокси.")
        case .offline: String(localized: "Прокси не проверены: нет интернета.")
        case .noScenario: String(localized: "Такого сценария в Kaban нет.")
        case .chooseScenarioProfiles: String(localized: "Выберите профили или группу, в которых запустить сценарий.")
        case .scenarioRefused(let why): String(localized: "Сценарий не запущен: \(why).")
        case .chooseFilter: String(localized: "Укажите группу, тег или этап, по которым искать профили.")
        case .noPass: String(localized: "Этот сценарий ещё не запускали: итога нет.")
        }
    }

    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: text) }
}

/// Вход для команд системы. Запертый Kaban не выполняет ничего и имён не отдаёт; команда, пришедшая раньше, чем
/// программа запустилась, ждёт: до конца запуска замок ещё не встал, и пропустить её значило бы обойти замок.
@MainActor
enum IntentGate {
    /// Запуск дошёл до замка. `BrowserApp.start` и `KabanLock.startAtLaunch` идут подряд на главном потоке без передышки,
    /// поэтому `started`, увиденный отсюда, означает и вставший замок. Подменяется в тестах.
    static var isReady: @MainActor () -> Bool = { BrowserApp.shared.started }
    /// Сколько ждать запуска программы.
    static var launchWait: TimeInterval = 15

    static func waitUntilReady() async -> Bool {
        let deadline = Date().addingTimeInterval(launchWait)
        while !isReady() {
            // Отменённая команда не ждёт: её сон возвращается сразу, и без этой проверки круг шёл бы без пауз до срока.
            guard Date() < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// Можно ли сейчас отдавать наружу имена профилей, групп и шаблонов.
    static var namesVisible: Bool { isReady() && KabanLock.shared.isOpen && !BrowserApp.shared.isTerminating }

    /// Проверка перед действием. `showsWindows` — команда выводит окна: скрытый (не запертый) Kaban сначала
    /// возвращается, как по щелчку на значок в Dock.
    static func enter(showsWindows: Bool = false) async throws {
        let ready = await waitUntilReady()
        try Task.checkCancellation()   // отменённая команда ничего не делает — даже если Kaban успел запуститься
        guard ready, !BrowserApp.shared.isTerminating else { throw KabanIntentError.notReady }
        try check(showsWindows: showsWindows)
    }

    /// То же без ожидания — повторно, после вопроса человеку: за это время Kaban могли запереть.
    static func check(showsWindows: Bool = false) throws {
        let lock = KabanLock.shared
        if lock.isLocked { throw KabanIntentError.locked }
        if showsWindows, !lock.isOpen { lock.requestUnlock() }
    }
}
