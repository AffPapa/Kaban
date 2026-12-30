// Группы и метки профилей: создать, переименовать, назначить, посчитать.
import SwiftUI

struct ProfileGroup: Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var color: ProfileColor = .blue
    var sortOrder = 0
}

struct ProfileTag: Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var color: String = "gray"
}

/// Группы, теги, массовые операции.
@MainActor
extension ProfileStore {
    // MARK: Группы
    func groups() -> [ProfileGroup] {
        ((try? dbHandle.query("SELECT * FROM profile_groups ORDER BY sort_order, name")) ?? []).compactMap {
            guard let id = $0.uuid("id") else { return nil }
            return ProfileGroup(id: id, name: $0.string("name"), color: ProfileColor(rawValue: $0.string("color")) ?? .blue, sortOrder: $0.int("sort_order"))
        }
    }

    @discardableResult
    func addGroup(_ name: String) -> ProfileGroup {
        let all = groups(), n = all.count
        // Новые группы — разными цветами, чтобы папки в боковом меню различались с первого взгляда.
        let g = ProfileGroup(name: name, color: ProfileColor.allCases[n % ProfileColor.allCases.count], sortOrder: (all.map(\.sortOrder).max() ?? -1) + 1)
        _ = try? dbHandle.run("INSERT INTO profile_groups(id,name,color,sort_order) VALUES(?,?,?,?)", [g.id, g.name, g.color.rawValue, g.sortOrder])
        notifyChange()
        return g
    }

    /// Новый порядок групп в боковом меню и в списках выбора.
    func moveGroups(from: IndexSet, to: Int) {
        var list = groups()
        list.move(fromOffsets: from, toOffset: to)
        try? dbHandle.transaction {
            for (i, g) in list.enumerated() { try dbHandle.run("UPDATE profile_groups SET sort_order=? WHERE id=?", [i, g.id]) }
        }
        notifyChange()
    }

    func setGroupColor(_ id: UUID, _ color: ProfileColor) {
        _ = try? dbHandle.run("UPDATE profile_groups SET color=? WHERE id=?", [color.rawValue, id]); notifyChange()
    }

    func renameGroup(_ id: UUID, _ name: String) { _ = try? dbHandle.run("UPDATE profile_groups SET name=? WHERE id=?", [name, id]); notifyChange() }

    func deleteGroup(_ id: UUID) {
        guard (try? dbHandle.transaction {
            try dbHandle.run("UPDATE profiles SET group_id=NULL WHERE group_id=?", [id])
            try dbHandle.run("DELETE FROM profile_groups WHERE id=?", [id])
        }) != nil else { return }
        // В памяти — та же правка, что в базе (раньше ради неё перечитывались все профили).
        clearGroupInMemory(id)
        notifyChange()
    }

    // MARK: Теги
    func tags() -> [ProfileTag] {
        ((try? dbHandle.query("SELECT * FROM tags ORDER BY name")) ?? []).compactMap {
            guard let id = $0.uuid("id") else { return nil }
            return ProfileTag(id: id, name: $0.string("name"), color: $0.string("color"))
        }
    }

    func tags(of profileID: UUID) -> [ProfileTag] {
        ((try? dbHandle.query("SELECT t.* FROM tags t JOIN profile_tags pt ON pt.tag_id=t.id WHERE pt.profile_id=? ORDER BY t.name", [profileID])) ?? []).compactMap {
            guard let id = $0.uuid("id") else { return nil }
            return ProfileTag(id: id, name: $0.string("name"), color: $0.string("color"))
        }
    }

    /// Теги всех профилей одним запросом: профиль → названия тегов по алфавиту.
    func tagMap() -> [UUID: [String]] {
        var out: [UUID: [String]] = [:]
        for r in (try? dbHandle.query("SELECT pt.profile_id AS pid, t.name AS name FROM profile_tags pt JOIN tags t ON t.id=pt.tag_id ORDER BY t.name")) ?? [] {
            guard let id = r.uuid("pid") else { continue }
            out[id, default: []].append(r.string("name"))
        }
        return out
    }

    @discardableResult
    func tag(named name: String) -> ProfileTag {
        let n = name.trimmingCharacters(in: .whitespaces)
        if let t = tags().first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) { return t }
        let t = ProfileTag(name: n)
        _ = try? dbHandle.run("INSERT INTO tags(id,name,color) VALUES(?,?,?)", [t.id, t.name, t.color])
        return t
    }

    /// Одной транзакцией: сбой посередине не оставит профиль без тегов. false — база не приняла, теги прежние.
    @discardableResult
    func setTags(_ profileID: UUID, _ names: [String]) -> Bool {
        let wanted = Set(names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        // Список тегов читается один раз, а не на каждое название.
        var known = tags()
        let saved: Void? = try? dbHandle.transaction {
            try dbHandle.run("DELETE FROM profile_tags WHERE profile_id=?", [profileID])
            for n in wanted {
                let t: ProfileTag
                if let have = known.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
                    t = have
                } else {
                    t = ProfileTag(name: n)
                    try dbHandle.run("INSERT INTO tags(id,name,color) VALUES(?,?,?)", [t.id, t.name, t.color])
                    known.append(t)
                }
                try dbHandle.run("INSERT OR IGNORE INTO profile_tags(profile_id,tag_id) VALUES(?,?)", [profileID, t.id])
            }
            try dbHandle.run("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM profile_tags)")
        }
        notifyChange()
        return saved != nil
    }

    /// Заменить набор тегов профиля внутри общей транзакции пачки (обновление из таблицы): лишние сняты, недостающие
    /// добавлены, регистр названий не важен. Ошибка базы уходит наверх — пачка откатывается целиком, а не остаётся
    /// «старые теги сняты, новые не добавлены». Рассылки и чистки пустых тегов здесь нет: их делает тот, кто ведёт
    /// пачку, один раз в конце (`dropUnusedTags`, `notifyChange`) — иначе на каждую строку перечитывались бы все списки.
    /// `known` — список тегов, прочитанный один раз на пачку; новые теги в него дописываются.
    func replaceTags(_ profileID: UUID, _ names: [String], known: inout [ProfileTag]) throws {
        var want: [String: String] = [:]   // название без регистра → как написано
        for raw in names {
            let n = raw.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty, want[n.lowercased()] == nil { want[n.lowercased()] = n }
        }
        let byID = Dictionary(known.map { ($0.id, $0.name.lowercased()) }, uniquingKeysWith: { a, _ in a })
        var have = Set<String>()
        for r in try dbHandle.query("SELECT tag_id FROM profile_tags WHERE profile_id=?", [profileID]) {
            guard let t = r.uuid("tag_id") else { continue }
            if let name = byID[t], want[name] != nil { have.insert(name); continue }
            try dbHandle.run("DELETE FROM profile_tags WHERE profile_id=? AND tag_id=?", [profileID, t])
        }
        for (key, name) in want where !have.contains(key) {
            let t: ProfileTag
            if let old = known.first(where: { $0.name.lowercased() == key }) { t = old } else {
                t = ProfileTag(name: name)
                try dbHandle.run("INSERT INTO tags(id,name,color) VALUES(?,?,?)", [t.id, t.name, t.color])
                known.append(t)
            }
            try dbHandle.run("INSERT OR IGNORE INTO profile_tags(profile_id,tag_id) VALUES(?,?)", [profileID, t.id])
        }
    }

    /// Убрать теги, которых не осталось ни у одного профиля (после `replaceTags` на пачке).
    func dropUnusedTags() throws {
        try dbHandle.run("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM profile_tags)")
    }

    /// Снять тег со многих профилей: одна запись, одна чистка пустых тегов, одна рассылка.
    func removeTagMany(_ ids: [UUID], _ name: String) {
        guard !ids.isEmpty, let t = tags().first(where: { $0.name == name }) else { return }
        _ = try? dbHandle.transaction {
            try dbHandle.run("DELETE FROM profile_tags WHERE tag_id=? AND profile_id IN (SELECT value FROM json_each(?))", [t.id, ids.sqlList])
            try dbHandle.run("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM profile_tags)")
        }
        notifyChange()
    }

    // MARK: Архив, этап, группа
    // Массовые действия — одной транзакцией и одним уведомлением (см. update(ids:)).
    // Одно поле — одним UPDATE на пачку (см. setColumn), а не записью всех полей каждой строки.
    func archive(_ ids: [UUID]) { setColumn("state", ProfileState.archived.rawValue, ids: ids) { $0.state = .archived } }
    func setStatus(_ ids: [UUID], _ status: String) {
        setStage(ids, status)
    }
    func setPinned(_ ids: [UUID], _ on: Bool) { setColumn("pinned", on, ids: ids) { $0.pinned = on } }
    func unarchive(_ ids: [UUID]) { setColumn("state", ProfileState.active.rawValue, ids: ids) { $0.state = .active } }
    func setGroup(_ ids: [UUID], _ group: UUID?) { setColumn("group_id", group?.uuidString, ids: ids) { $0.groupID = group } }
}
