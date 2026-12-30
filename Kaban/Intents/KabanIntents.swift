import AppIntents
import Foundation

// Команды Kaban для программы «Команды», Spotlight и Siri. Здесь только описание и вызов; дела — в `KabanCommands`.
// Все команды, кроме «Скрыть Kaban», требуют разблокированного Mac (`requiresLocalDeviceAuthentication`).

private func dialog(_ text: String) -> IntentDialog { IntentDialog(stringLiteral: text) }

struct OpenProfileIntent: AppIntent {
    static let title: LocalizedStringResource = "Открыть профиль"
    static let description = IntentDescription("Открывает окно профиля, а если указан адрес — сайт в нём. Прокси проверяется как обычно.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Профиль") var profile: KabanProfileEntity
    @Parameter(title: "Адрес сайта") var url: URL?

    static var parameterSummary: some ParameterSummary {
        Summary("Открыть профиль \(\.$profile)") { \.$url }
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentGate.enter(showsWindows: true)
        return .result(dialog: dialog(try KabanCommands.openProfile(profile.id, url: url).text))
    }
}

struct OpenGroupIntent: AppIntent {
    static let title: LocalizedStringResource = "Открыть группу"
    static let description = IntentDescription("Открывает все профили группы и раскладывает окна по экрану.")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Группа") var group: KabanGroupEntity

    static var parameterSummary: some ParameterSummary { Summary("Открыть группу \(\.$group)") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentGate.enter(showsWindows: true)
        let ask = try KabanCommands.groupQuestion(group.id)
        if let n = ask, try await !$group.requestConfirmation(for: group, dialog: dialog(String(localized: "Открыть окон: \(n)?"))) {
            return .result(dialog: dialog(String(localized: "Группа не открыта.")))
        }
        return .result(dialog: dialog(try KabanCommands.openGroup(group.id, confirmed: ask != nil, upTo: ask).text))
    }
}

struct CreateProfilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Создать профили"
    static let description = IntentDescription("Создаёт профили по шаблону. Шаблон не выбран — берётся шаблон по умолчанию, если он есть.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Сколько", default: 1, inclusiveRange: (1, 500)) var count: Int
    @Parameter(title: "Начало названия") var prefix: String?
    @Parameter(title: "Шаблон") var template: KabanTemplateEntity?
    @Parameter(title: "Группа") var group: KabanGroupEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Создать профили: \(\.$count)") { \.$template; \.$group; \.$prefix }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[KabanProfileEntity]> & ProvidesDialog {
        try await IntentGate.enter()
        let ids = try await KabanCommands.createProfiles(count: count, prefix: prefix, templateID: template?.id, groupID: group?.id)
        return .result(value: IntentLookup.profiles(for: ids), dialog: dialog(KabanCommands.createdText(ids.count)))
    }
}

struct StartWarmUpIntent: AppIntent {
    static let title: LocalizedStringResource = "Запустить прогрев"
    static let description = IntentDescription("Прогревает выбранные профили или всю группу. Профили без прокси пропускаются.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Профили") var profiles: [KabanProfileEntity]?
    @Parameter(title: "Группа") var group: KabanGroupEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Запустить прогрев: \(\.$profiles)") { \.$group }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        try await IntentGate.enter()
        let a = try KabanCommands.startWarmUp(profiles: (profiles ?? []).map(\.id), groupID: group?.id)
        return .result(value: a.count, dialog: dialog(a.text))
    }
}

struct CheckProxiesIntent: AppIntent {
    static let title: LocalizedStringResource = "Проверить прокси"
    static let description = IntentDescription("Проверяет все прокси и отвечает, сколько из них работает.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        try await IntentGate.enter()
        let a = try await KabanCommands.checkProxies()
        return .result(value: a.count, dialog: dialog(a.text))
    }
}

struct CloseProfileWindowsIntent: AppIntent {
    static let title: LocalizedStringResource = "Закрыть все окна профилей"
    static let description = IntentDescription("Закрывает окна профилей. Пульт и частные окна остаются, закрытое можно вернуть в Kaban.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentGate.enter()
        return .result(dialog: dialog(try await KabanCommands.closeAllWindows().text))
    }
}

struct RunScenarioIntent: AppIntent {
    static let title: LocalizedStringResource = "Запустить сценарий"
    static let description = IntentDescription("Запускает сценарий в выбранных профилях или во всей группе. Профили без прокси не запускаются. Итог отдаёт команда «Итог сценария».")
    static let openAppWhenRun = true
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Сценарий") var scenario: KabanScenarioEntity
    @Parameter(title: "Профили") var profiles: [KabanProfileEntity]?
    @Parameter(title: "Группа") var group: KabanGroupEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Запустить сценарий \(\.$scenario) в профилях \(\.$profiles)") { \.$group }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        try await IntentGate.enter(showsWindows: true)
        let a = try KabanCommands.runScenario(scenario.id, profiles: (profiles ?? []).map(\.id), groupID: group?.id)
        return .result(value: a.count, dialog: dialog(a.text))
    }
}

struct ScenarioResultIntent: AppIntent {
    static let title: LocalizedStringResource = "Итог сценария"
    static let description = IntentDescription("Чем кончился последний проход сценария: сколько профилей прошло и у кого не вышло. Отдаёт профили, у которых не вышло, — для следующей команды.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Сценарий") var scenario: KabanScenarioEntity?

    static var parameterSummary: some ParameterSummary { Summary("Итог сценария \(\.$scenario)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[KabanProfileEntity]> & ProvidesDialog {
        try await IntentGate.enter()
        let r = try KabanCommands.scenarioResult(scenario?.id)
        return .result(value: IntentLookup.profiles(for: r.unfinished), dialog: dialog(r.answer.text))
    }
}

struct FindProfilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Найти профили"
    static let description = IntentDescription("Находит профили по группе, тегу и этапу и отдаёт их список следующим командам: прогреву, сценарию.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Группа") var group: KabanGroupEntity?
    @Parameter(title: "Тег", optionsProvider: KabanTagOptions()) var tag: String?
    @Parameter(title: "Этап", optionsProvider: KabanStageOptions()) var stage: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Найти профили: группа \(\.$group), тег \(\.$tag), этап \(\.$stage)")
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[KabanProfileEntity]> & ProvidesDialog {
        try await IntentGate.enter()
        let ids = try KabanCommands.findProfiles(groupID: group?.id, tag: tag, stage: stage)
        return .result(value: IntentLookup.profiles(for: ids), dialog: dialog(KabanCommands.foundText(ids.count)))
    }
}

struct StopAutomationIntent: AppIntent {
    static let title: LocalizedStringResource = "Остановить всю автоматику"
    static let description = IntentDescription("Останавливает сценарии, прогрев (ручной, по расписанию и прогрев новых профилей) и синхронизатор. Отвечает, что остановлено.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        try await IntentGate.enter()
        let a = try KabanCommands.stopAutomation()
        return .result(value: a.count, dialog: dialog(a.text))
    }
}

struct HideKabanIntent: AppIntent {
    static let title: LocalizedStringResource = "Скрыть Kaban"
    static let description = IntentDescription("Убирает все окна Kaban и выключает звук вкладок. Если включён замок, Kaban запирается.")

    @MainActor func perform() async throws -> some IntentResult {
        guard await IntentGate.waitUntilReady() else { throw KabanIntentError.notReady }
        KabanCommands.hide()
        return .result()
    }
}

/// Готовые команды: появляются в «Командах», Spotlight и Siri сами. Система берёт не больше десяти: «Итог сценария»
/// в их число не входит и доступен как действие в «Командах». Имён профилей в них нет намеренно: фразы
/// с подставленным профилем система хранит у себя и показывала бы и при запертом Kaban.
struct KabanShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenProfileIntent(), phrases: ["Открыть профиль в \(.applicationName)"],
                    shortTitle: "Открыть профиль", systemImageName: "person.crop.circle")
        AppShortcut(intent: OpenGroupIntent(), phrases: ["Открыть группу в \(.applicationName)"],
                    shortTitle: "Открыть группу", systemImageName: "rectangle.3.group")
        AppShortcut(intent: CreateProfilesIntent(), phrases: ["Создать профили в \(.applicationName)"],
                    shortTitle: "Создать профили", systemImageName: "person.2.badge.plus")
        AppShortcut(intent: StartWarmUpIntent(), phrases: ["Запустить прогрев в \(.applicationName)"],
                    shortTitle: "Запустить прогрев", systemImageName: "flame")
        AppShortcut(intent: CheckProxiesIntent(), phrases: ["Проверить прокси в \(.applicationName)"],
                    shortTitle: "Проверить прокси", systemImageName: "network")
        AppShortcut(intent: CloseProfileWindowsIntent(), phrases: ["Закрыть все окна профилей в \(.applicationName)"],
                    shortTitle: "Закрыть все окна профилей", systemImageName: "xmark.rectangle")
        AppShortcut(intent: RunScenarioIntent(), phrases: ["Запустить сценарий в \(.applicationName)"],
                    shortTitle: "Запустить сценарий", systemImageName: "play.rectangle")
        AppShortcut(intent: FindProfilesIntent(), phrases: ["Найти профили в \(.applicationName)"],
                    shortTitle: "Найти профили", systemImageName: "magnifyingglass")
        AppShortcut(intent: StopAutomationIntent(), phrases: ["Остановить всю автоматику в \(.applicationName)"],
                    shortTitle: "Остановить всю автоматику", systemImageName: "stop.circle")
        AppShortcut(intent: HideKabanIntent(), phrases: ["Скрыть \(.applicationName)"],
                    shortTitle: "Скрыть Kaban", systemImageName: "eye.slash")
    }
}
