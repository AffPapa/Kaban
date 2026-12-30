import Foundation

/// Быстрый ответ — короткий текст с вариантами `{а|б}` и подстановкой `{имя}` (`TextVariants`).
struct QuickReply: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var text: String

    /// Первая непустая строка — название в меню и ⌘K.
    var title: String {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return line.count > 60 ? String(line.prefix(60)) + "…" : line
    }
}

/// Быстрые ответы: общий список и список профиля. Лежат в общей таблице настроек; удалили профиль навсегда — его список уходит.
@MainActor
enum QuickReplies {
    /// Как можно назвать подстановку имени профиля: в быстрых ответах и в синхронизаторе слова одни — `{имя}`.
    nonisolated static func nameValues(_ name: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: ["имя", "name", "профиль", "имя профиля", "profile", "profile name"].map { ($0, name) })
    }

    static let commonKey = "quickReplies"
    static let limit = 200
    static let maxLength = 4000

    private static var db: AppDatabase { BrowserApp.shared.database }
    private static func key(_ profile: UUID?) -> String { profile.map { commonKey + "." + $0.uuidString } ?? commonKey }

    /// Список профиля; `nil` — общий. Испорченные записи пропускаются по одной.
    static func list(_ profile: UUID?) -> [QuickReply] {
        guard let json = db.setting(key(profile)), let rows = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [Any] else { return [] }
        var seen = Set<UUID>()
        return rows.compactMap { row in
            guard let o = row as? [String: Any], let text = o["text"] as? String, !text.isEmpty else { return nil }
            var id = (o["id"] as? String).flatMap(UUID.init) ?? UUID()
            if !seen.insert(id).inserted { id = UUID(); seen.insert(id) }
            return QuickReply(id: id, text: text)
        }
    }

    /// Записать список. Пустые ответы отбрасываются, длинные обрезаются.
    static func save(_ replies: [QuickReply], profile: UUID?) {
        let clean = replies.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(limit)
            .map { QuickReply(id: $0.id, text: String($0.text.prefix(maxLength))) }
        db.setJSON(key(profile), clean.isEmpty ? nil : clean)
    }

    static func forget(_ profile: UUID) { db.setSetting(key(profile), nil) }

    /// Что доступно в окне: сначала ответы профиля, потом общие. У частного окна — только общие.
    static func available(_ ref: ProfileRef) -> [QuickReply] { (ref.profileID.map(list) ?? []) + list(nil) }

    /// Готовый текст: вариант выбран, имя профиля подставлено. В частном окне имени нет — подстановка пустая.
    static func text(_ reply: QuickReply, for ref: ProfileRef) -> String {
        let name = ref.profileID.flatMap { BrowserApp.shared.profiles.profile($0)?.name } ?? ""
        return TextVariants.render(reply.text, values: nameValues(name))
    }
}
