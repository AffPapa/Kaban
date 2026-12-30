import Foundation

/// Шаблоны профилей в базе (таблица profile_templates, миграция v2). Список держится в памяти.
@MainActor
final class ProfileTemplateStore {
    /// Один на базу приложения.
    static let shared = ProfileTemplateStore(db: BrowserApp.shared.database.db)

    private let db: SQLiteDatabase
    private(set) var templates: [ProfileTemplate] = []

    init(db: SQLiteDatabase) {
        self.db = db
        reload()
    }

    func reload() {
        templates = ((try? db.query("SELECT * FROM profile_templates ORDER BY sort_order, created_at")) ?? []).compactMap { r in
            guard let id = r.uuid("id") else { return nil }
            return ProfileTemplate(id: id, name: r.string("name"), settings: TemplateSettings.decode(r.string("settings_json")),
                                   isDefault: r.bool("is_default"), sortOrder: r.int("sort_order"), createdAt: r.date("created_at") ?? Date())
        }
    }

    func template(_ id: UUID?) -> ProfileTemplate? { id.flatMap { id in templates.first { $0.id == id } } }

    /// Шаблон по умолчанию (подставляется в лист «Новый профиль» и в «Создать несколько…»).
    var defaultTemplate: ProfileTemplate? { templates.first { $0.isDefault } }

    /// Свободное имя шаблона: «Имя», «Имя 2», «Имя 3»…
    func freeName(_ base: String) -> String {
        let b = base.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "Шаблон") : base.trimmingCharacters(in: .whitespaces)
        let taken = Set(templates.map { $0.name.lowercased() })
        guard taken.contains(b.lowercased()) else { return b }
        var n = 2
        while taken.contains("\(b) \(n)".lowercased()) { n += 1 }
        return "\(b) \(n)"
    }

    /// Сохранить новый или изменённый шаблон. Шаблон по умолчанию может быть только один.
    @discardableResult
    func save(_ t: ProfileTemplate) -> ProfileTemplate {
        var t = t
        t.name = t.name.trimmingCharacters(in: .whitespaces)
        if t.name.isEmpty { t.name = freeName("") }
        if template(t.id) == nil { t.sortOrder = (templates.map(\.sortOrder).max() ?? 0) + 1 }
        let tt = t
        do {
            try db.transaction {
                if tt.isDefault { try db.run("UPDATE profile_templates SET is_default=0 WHERE id<>?", [tt.id]) }
                try db.run("""
                    INSERT INTO profile_templates(id,name,settings_json,is_default,sort_order,created_at) VALUES(?,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET name=excluded.name,settings_json=excluded.settings_json,
                      is_default=excluded.is_default,sort_order=excluded.sort_order
                    """, [tt.id, tt.name, tt.settings.json, tt.isDefault, tt.sortOrder, tt.createdAt])
            }
        } catch {
            NSLog("Kaban: шаблон не сохранён: %@", String(describing: error))
        }
        changed()
        return template(t.id) ?? t
    }

    /// Тег переименован: новые профили по шаблону получают новое название, а не воскрешают прежнее.
    /// `only` — трогать только эти шаблоны (возврат). Возвращает поправленные.
    @discardableResult
    func renameTag(_ old: String, to new: String, only: [UUID]? = nil) -> [UUID] {
        func merged(_ tags: [String], _ from: String, _ to: String) -> [String] {
            var seen = Set<String>()
            return tags.map { $0.caseInsensitiveCompare(from) == .orderedSame ? to : $0 }.filter { seen.insert($0.lowercased()).inserted }
        }
        // Возврат слияния («А» влили в «Б», теперь «Б» → «А»): у шаблона, где были оба тега, обратная замена потеряла бы «Б».
        // Пока теги шаблона с тех пор не трогали, возвращается прежний набор целиком.
        let back = only == nil ? [:] : tagsBeforeMerge[Self.mergeKey(new, old)] ?? [:]
        if only == nil { tagsBeforeMerge[Self.mergeKey(old, new)] = [:] }
        return templates.filter { t in t.settings.tags.contains { $0.caseInsensitiveCompare(old) == .orderedSame } && only?.contains(t.id) != false }.map { t in
            var t = t
            if let before = back[t.id], merged(before, new, old) == t.settings.tags {
                t.settings.tags = before
            } else {
                if only == nil { tagsBeforeMerge[Self.mergeKey(old, new)]?[t.id] = t.settings.tags }
                t.settings.tags = merged(t.settings.tags, old, new)
            }
            return save(t).id
        }
    }

    /// Наборы тегов шаблонов до переименования тега (до выхода из программы): ключ — «прежнее → новое».
    private var tagsBeforeMerge: [String: [UUID: [String]]] = [:]
    private static func mergeKey(_ old: String, _ new: String) -> String { old.lowercased() + "\u{1}" + new.lowercased() }

    func rename(_ id: UUID, _ name: String) {
        guard var t = template(id) else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        t.name = n
        save(t)
    }

    /// Сделать шаблоном по умолчанию (nil — без шаблона по умолчанию).
    func setDefault(_ id: UUID?) {
        _ = try? db.transaction {
            try db.run("UPDATE profile_templates SET is_default=0")
            if let id { try db.run("UPDATE profile_templates SET is_default=1 WHERE id=?", [id]) }
        }
        changed()
    }

    func delete(_ id: UUID) {
        _ = try? db.run("DELETE FROM profile_templates WHERE id=?", [id])
        changed()
    }

    /// Удаление с возвратом: «Шаблон «X» удалён · Вернуть» и ⌘Z. `refreshed` — перерисовать список после возврата.
    static func deleteWithUndo(_ id: UUID, refreshed: @escaping @MainActor () -> Void = {}) {
        let store = BrowserApp.shared.templates
        guard let t = store.template(id) else { return }
        store.delete(id)
        UndoCenter.offer(String(localized: "Шаблон «\(t.name)» удалён"), actionName: String(localized: "удаление шаблона")) {
            store.save(t)
            if t.isDefault { store.setDefault(t.id) }
            refreshed()
        }
    }

    private func changed() {
        reload()
        NotificationCenter.default.post(name: .kabanTemplatesChanged, object: nil)
    }
}

extension Notification.Name {
    static let kabanTemplatesChanged = Notification.Name("kaban.templates.changed")
}

extension BrowserApp {
    /// Шаблоны профилей.
    var templates: ProfileTemplateStore { ProfileTemplateStore.shared }
}
