import AppIntents
import Foundation

/// Что команды системы видят из Kaban: номер записи, название и, у профиля, его номер в списке. Прокси, куки, пароли,
/// заметки и сохранённые входы сюда не попадают. В Spotlight профили не отдаются: его список лежит вне Kaban и показывал
/// бы имена и при запертом Kaban.
struct KabanProfileEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Профиль"
    static let defaultQuery = KabanProfileQuery()

    let id: UUID
    let name: String
    var number: Int?

    var displayRepresentation: DisplayRepresentation {
        if let number { return DisplayRepresentation(title: "\(name)", subtitle: "№ \(String(number))") }
        return DisplayRepresentation(title: "\(name)")
    }
}

struct KabanGroupEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Группа"
    static let defaultQuery = KabanGroupQuery()

    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct KabanTemplateEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Шаблон"
    static let defaultQuery = KabanTemplateQuery()

    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct KabanScenarioEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Сценарий"
    static let defaultQuery = KabanScenarioQuery()

    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

/// Поиск для списков выбора. Запертый Kaban отвечает пустым списком, а на уже сохранённый в команде выбор — безымянной
/// записью для любого номера: по ответу не узнать ни имени, ни того, есть ли такая запись. Отказ скажет сама команда.
@MainActor
enum IntentLookup {
    /// Больше стольких записей разом не отдаётся: у человека могут быть тысячи профилей.
    static let limit = 50

    static func profiles(for ids: [UUID]) -> [KabanProfileEntity] {
        guard IntentGate.namesVisible else {
            return ids.map { KabanProfileEntity(id: $0, name: String(localized: "Профиль")) }
        }
        return ids.compactMap { BrowserApp.shared.usableProfile($0) }.map(entity)
    }

    /// По словам названия и по номеру («#12»): точное совпадение, потом начало названия, потом остальные.
    static func profiles(matching query: String) -> [KabanProfileEntity] {
        guard IntentGate.namesVisible else { return [] }
        let terms = ProfileSearch.terms(query)
        guard !terms.isEmpty else { return suggestedProfiles() }
        let whole = ProfileSearch.fold(query).trimmingCharacters(in: .whitespaces)
        let numbers = ProfileListCache.shared.numbers
        var found: [[Profile]] = [[], [], []]
        for p in BrowserApp.shared.profiles.profiles where p.state == .active {
            let name = ProfileSearch.fold(p.name)
            let fits = terms.allSatisfy { term in
                switch term {
                case .text(let t): name.contains(t)
                case .number(let n): numbers[p.id] == n
                }
            }
            if fits { found[name == whole ? 0 : name.hasPrefix(whole) ? 1 : 2].append(p) }
        }
        return found.joined().prefix(limit).map(entity)
    }

    /// Без запроса — недавно открытые, потом остальные по порядку списка.
    static func suggestedProfiles() -> [KabanProfileEntity] {
        guard IntentGate.namesVisible else { return [] }
        let list = BrowserApp.shared.profiles.profiles.filter { $0.state == .active }
        let recent = list.filter { $0.lastOpenedAt != nil }.sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
        return (recent.prefix(limit) + list.lazy.filter { $0.lastOpenedAt == nil }.prefix(limit)).prefix(limit).map(entity)
    }

    static func entity(_ p: Profile) -> KabanProfileEntity {
        KabanProfileEntity(id: p.id, name: p.name, number: ProfileListCache.shared.number(p.id))
    }

    static func groups(for ids: [UUID]) -> [KabanGroupEntity] {
        guard IntentGate.namesVisible else { return ids.map { KabanGroupEntity(id: $0, name: String(localized: "Группа")) } }
        let all = ProfileListCache.shared.groups
        return ids.compactMap { id in all.first { $0.id == id } }.map { KabanGroupEntity(id: $0.id, name: $0.name) }
    }

    /// Пустой запрос — первые группы списка.
    static func groups(matching query: String) -> [KabanGroupEntity] {
        guard IntentGate.namesVisible else { return [] }
        return named(ProfileListCache.shared.groups, query, name: \.name).map { KabanGroupEntity(id: $0.id, name: $0.name) }
    }

    static func templates(for ids: [UUID]) -> [KabanTemplateEntity] {
        guard IntentGate.namesVisible else { return ids.map { KabanTemplateEntity(id: $0, name: String(localized: "Шаблон")) } }
        return ids.compactMap { BrowserApp.shared.templates.template($0) }.map { KabanTemplateEntity(id: $0.id, name: $0.name) }
    }

    static func templates(matching query: String) -> [KabanTemplateEntity] {
        guard IntentGate.namesVisible else { return [] }
        return named(BrowserApp.shared.templates.templates, query, name: \.name).map { KabanTemplateEntity(id: $0.id, name: $0.name) }
    }

    static func scenarios(for ids: [UUID]) -> [KabanScenarioEntity] {
        guard IntentGate.namesVisible else { return ids.map { KabanScenarioEntity(id: $0, name: String(localized: "Сценарий")) } }
        return ids.compactMap { ScenarioStore.shared.scenario($0) }.map { KabanScenarioEntity(id: $0.id, name: $0.name) }
    }

    static func scenarios(matching query: String) -> [KabanScenarioEntity] {
        guard IntentGate.namesVisible else { return [] }
        return named(ScenarioStore.shared.all, query, name: \.name).map { KabanScenarioEntity(id: $0.id, name: $0.name) }
    }

    /// Названия тегов и этапов — подсказки для «Найти профили».
    static func tagNames() -> [String] {
        IntentGate.namesVisible ? Array(ProfileListCache.shared.tags.map(\.name).prefix(limit)) : []
    }

    static func stageNames() -> [String] {
        IntentGate.namesVisible ? ProfileStages.all.map(\.title).filter { !$0.isEmpty } : []
    }

    private static func named<T>(_ all: [T], _ query: String, name: (T) -> String) -> [T] {
        let words = ProfileSearch.words(query)
        return Array(all.filter { item in
            let text = ProfileSearch.fold(name(item))
            return words.allSatisfy { text.contains($0) }
        }.prefix(limit))
    }
}

struct KabanProfileQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [KabanProfileEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.profiles(for: identifiers)
    }
    @MainActor func entities(matching string: String) async throws -> [KabanProfileEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.profiles(matching: string)
    }
    @MainActor func suggestedEntities() async throws -> [KabanProfileEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.suggestedProfiles()
    }
}

struct KabanGroupQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [KabanGroupEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.groups(for: identifiers)
    }
    @MainActor func entities(matching string: String) async throws -> [KabanGroupEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.groups(matching: string)
    }
    @MainActor func suggestedEntities() async throws -> [KabanGroupEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.groups(matching: "")
    }
}

struct KabanTemplateQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [KabanTemplateEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.templates(for: identifiers)
    }
    @MainActor func entities(matching string: String) async throws -> [KabanTemplateEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.templates(matching: string)
    }
    @MainActor func suggestedEntities() async throws -> [KabanTemplateEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.templates(matching: "")
    }
}

struct KabanScenarioQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [KabanScenarioEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.scenarios(for: identifiers)
    }
    @MainActor func entities(matching string: String) async throws -> [KabanScenarioEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.scenarios(matching: string)
    }
    @MainActor func suggestedEntities() async throws -> [KabanScenarioEntity] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.scenarios(matching: "")
    }
}

struct KabanTagOptions: DynamicOptionsProvider {
    @MainActor func results() async throws -> [String] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.tagNames()
    }
}

struct KabanStageOptions: DynamicOptionsProvider {
    @MainActor func results() async throws -> [String] {
        _ = await IntentGate.waitUntilReady()
        return IntentLookup.stageNames()
    }
}
