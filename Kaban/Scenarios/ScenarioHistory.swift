// Итоги проходов сценариев: что вышло в каждом профиле. Пишет `ScenarioRunner` в конце прохода, читают раздел
// «Сценарии» и команды macOS. Лежат в таблице `settings` — последние проходы, а не все.
import AppKit

/// Чем кончился сценарий в одном профиле.
struct ScenarioOutcome: Codable, Equatable, Sendable {
    /// `left` — не запущен вовсе (в архиве, удалён, без прокси).
    enum Kind: String, Codable, Sendable { case done, failed, stopped, left }
    var profileID: UUID
    /// Имя профиля на время прохода. В `settings` не пишется (см. `CodingKeys`): хранится номер, имя берётся при показе
    /// (`ScenarioHistory.shownName`) — профиль переименуют или удалят, а итоги не должны помнить старое имя.
    var name = ""
    var kind: Kind
    /// Шаг, на котором встал (с единицы); 0 — до первого шага.
    var step = 0
    var note = ""
    /// Сколько необязательных шагов пропущено.
    var skipped = 0

    private enum CodingKeys: String, CodingKey { case profileID, kind, step, note, skipped }
}

/// Один проход сценария по профилям.
struct ScenarioPass: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var scenarioID: UUID
    var scenarioName: String
    var startedAt: Date
    var finishedAt: Date
    var lines: [ScenarioOutcome]

    func count(_ kind: ScenarioOutcome.Kind) -> Int { lines.filter { $0.kind == kind }.count }
    /// У кого не вышло: не прошёл, остановлен или не запущен.
    var unfinished: [UUID] { lines.filter { $0.kind != .done }.map(\.profileID) }

    /// «готово 37 из 40, не вышло 2, не запущено 1» — без имён профилей: строка уходит в уведомление и в ответ команды.
    var summary: String {
        var parts = [String(localized: "готово \(count(.done)) из \(lines.count)")]
        if count(.failed) > 0 { parts.append(String(localized: "не вышло: \(count(.failed))")) }
        if count(.stopped) > 0 { parts.append(String(localized: "остановлено: \(count(.stopped))")) }
        if count(.left) > 0 { parts.append(String(localized: "не запущено: \(count(.left))")) }
        let skipped = lines.reduce(0) { $0 + $1.skipped }
        if skipped > 0 { parts.append(String(localized: "пропущено шагов: \(skipped)")) }
        return parts.joined(separator: ", ")
    }

    /// «вчера», «2 часа назад».
    var when: String { finishedAt.formatted(.relative(presentation: .named)) }
}

@MainActor
final class ScenarioHistory: ObservableObject {
    static let shared = ScenarioHistory()
    static let key = "scenarios.passes"
    /// Сколько проходов и строк профилей хранится: запись в `settings` одна, большой ей быть нельзя.
    static let keepPasses = 20, keepLines = 5000

    /// Свежие — первыми.
    @Published private(set) var passes: [ScenarioPass] = []

    init() { reload() }

    private struct Lenient: Decodable {
        var value: ScenarioPass?
        init(from d: Decoder) throws { value = try? ScenarioPass(from: d) }
    }

    func reload() {
        let db = BrowserApp.shared.database
        let saved: [Lenient] = db.json(Self.key) ?? []
        passes = saved.compactMap(\.value)
        // Запись прежнего вида хранила имена профилей текстом — переписываем без них.
        if db.setting(Self.key)?.contains("\"name\":") == true { write() }
    }

    /// Имя профиля для строки итога: нынешнее; профиля уже нет — «удалённый профиль».
    static func shownName(_ id: UUID) -> String {
        BrowserApp.shared.profiles.profile(id)?.name ?? String(localized: "удалённый профиль")
    }

    /// Профили удалены: их строки уходят из итогов (с ними — причина остановки); проход без строк уходит целиком.
    func forget(profiles ids: Set<UUID>) {
        ScenarioRunner.shared.forget(profiles: ids)   // идущий проход в конце записал бы эти строки заново
        guard passes.contains(where: { $0.lines.contains { ids.contains($0.profileID) } }) else { return }
        passes = passes.compactMap { pass in
            var p = pass
            p.lines.removeAll { ids.contains($0.profileID) }
            return p.lines.isEmpty ? nil : p
        }
        write()
    }

    /// Последний проход сценария; без номера — последний из всех.
    func last(_ scenario: UUID? = nil) -> ScenarioPass? {
        scenario.map { id in passes.first { $0.scenarioID == id } } ?? passes.first
    }

    func add(_ p: ScenarioPass) {
        passes = Self.trimmed([p] + passes)
        write()
    }

    func forget(scenario id: UUID) {
        ScenarioRunner.shared.forget(scenario: id)
        guard passes.contains(where: { $0.scenarioID == id }) else { return }
        passes.removeAll { $0.scenarioID == id }
        write()
    }

    /// Самый свежий проход остаётся всегда, дальше — пока хватает места.
    static func trimmed(_ all: [ScenarioPass]) -> [ScenarioPass] {
        var lines = 0
        var kept: [ScenarioPass] = []
        for p in all.prefix(keepPasses) {
            lines += p.lines.count
            if !kept.isEmpty, lines > keepLines { break }
            kept.append(p)
        }
        return kept
    }

    private func write() { BrowserApp.shared.database.setJSON(Self.key, passes.isEmpty ? nil : passes) }
}

/// Уведомление macOS о конце прохода — тем же путём, что уведомления сайтов и напоминания.
@MainActor
enum ScenarioNotice {
    static let prefix = "scenario."
    /// Человек смотрит на Kaban: проверку на одном профиле он видит и так. Подменяется в тестах.
    static var isWatching: @MainActor () -> Bool = { NSApp.isActive }

    /// «Не беспокоить» — молча: итог остаётся в разделе «Сценарии». Kaban заперт — без названия сценария и чисел.
    /// Текст собирается в ту секунду, когда система ответила о разрешении: пока она думала (первый раз — пока человек
    /// читал её вопрос), Kaban могли запереть или включить «Не беспокоить».
    static func passEnded(_ p: ScenarioPass) {
        guard !DoNotDisturb.shared.isOn, p.lines.count > 1 || !isWatching() else { return }
        SiteNotifications.shared.presenter.show(afterAuthorizing: { content(p) })
    }

    /// Что показать прямо сейчас; nil — молчать.
    static func content(_ p: ScenarioPass) -> SiteNotificationContent? {
        guard !DoNotDisturb.shared.isOn else { return nil }
        let locked = !KabanLock.shared.isOpen
        return SiteNotificationContent(id: prefix + p.id.uuidString,
                                       title: locked ? "Kaban" : String(localized: "Сценарий «\(p.scenarioName)» закончен"),
                                       body: locked ? String(localized: "Сценарий закончен") : p.summary.prefix(1).uppercased() + p.summary.dropFirst(),
                                       thread: "scenarios", silent: false, profile: "", host: "")
    }

    /// Нажали на уведомление — раздел «Сценарии» с итогами этого прохода.
    static func clicked(_ id: String) {
        let pass = ScenarioHistory.shared.passes.first { prefix + $0.id.uuidString == id }
        guard KabanLock.shared.gate("scenario-notice", later: { clicked(id) }) else { return }
        if let pass { ScenarioPaneModel.shared.showPass(pass) } else { ControlCenter.show(.scenarios()) }
    }
}
