// Группы вкладок профиля в базе.
import Foundation

struct TabGroup: Identifiable, Equatable, Sendable {
    var id = UUID()
    var profileID: UUID
    var name: String
    var color: ProfileColor = .blue
    var sortOrder = 0
}

struct TabGroupItem: Identifiable, Equatable, Sendable {
    var id = UUID()
    var groupID: UUID
    var url: String
    var title: String
    var sortOrder = 0
}

/// Группы вкладок (как в Safari): именованный набор сайтов внутри профиля.
@MainActor
final class TabGroupStore {
    private let db: SQLiteDatabase
    var onChange: (() -> Void)?
    init(database: AppDatabase) { db = database.db }

    func groups(for ref: ProfileRef?) -> [TabGroup] {
        guard let pid = ref?.profileID else { return [] }
        return ((try? db.query("SELECT * FROM tab_groups WHERE profile_id=? ORDER BY sort_order, name", [pid])) ?? []).compactMap {
            guard let id = $0.uuid("id") else { return nil }
            return TabGroup(id: id, profileID: pid, name: $0.string("name"), color: ProfileColor(rawValue: $0.string("color")) ?? .blue, sortOrder: $0.int("sort_order"))
        }
    }

    func items(_ groupID: UUID) -> [TabGroupItem] {
        ((try? db.query("SELECT * FROM tab_group_items WHERE group_id=? ORDER BY sort_order", [groupID])) ?? []).compactMap {
            guard let id = $0.uuid("id") else { return nil }
            return TabGroupItem(id: id, groupID: groupID, url: $0.string("url"), title: $0.string("title"), sortOrder: $0.int("sort_order"))
        }
    }

    @discardableResult
    func create(name: String, profileID: UUID, tabs: [(String, String)]) -> TabGroup {
        let g = TabGroup(profileID: profileID, name: name.isEmpty ? String(localized: "Группа") : name, sortOrder: groups(for: .persistent(profileID)).count)
        _ = try? db.run("INSERT INTO tab_groups(id,profile_id,name,color,sort_order) VALUES(?,?,?,?,?)", [g.id, profileID, g.name, g.color.rawValue, g.sortOrder])
        for (i, t) in tabs.enumerated() { addItem(g.id, url: t.0, title: t.1, order: i) }
        onChange?()
        return g
    }

    func addItem(_ groupID: UUID, url: String, title: String, order: Int? = nil) {
        let o = order ?? items(groupID).count
        _ = try? db.run("INSERT INTO tab_group_items(id,group_id,url,title,sort_order) VALUES(?,?,?,?,?)", [UUID(), groupID, url, title, o])
        onChange?()
    }

    func add(tab: BrowserTab, to groupID: UUID) {
        guard let u = tab.url?.absoluteString else { return }
        addItem(groupID, url: u, title: tab.title)
    }

    func delete(_ id: UUID) { _ = try? db.run("DELETE FROM tab_groups WHERE id=?", [id]); onChange?() }
}
