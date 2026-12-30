import Foundation
import os

/// Этап работы с профилем: готовый (`key`, пока не переименован — название на языке интерфейса) или свой.
struct ProfileStage: Identifiable, Equatable, Sendable {
    let id: UUID
    var key: ProfileStatusPreset?
    var name = ""
    /// Прежние названия: по ним находят этап старые файлы, шаблоны, списки и фильтры.
    var aliases: [String] = []
    var color: ProfileColor = .gray
    var sortOrder = 0

    var title: String { name.isEmpty ? key?.title ?? "" : name }
}

/// Список этапов и поиск этапа по строке профиля. Снимок: не меняется, читается из любого места.
struct ProfileStageBook: Equatable, Sendable {
    let list: [ProfileStage]
    private let index: [String: Int]

    init(_ list: [ProfileStage]) {
        self.list = list
        var index: [String: Int] = [:]
        // Нынешние названия важнее прежних, прежние — важнее готовых слов («warming», «прогреваю»).
        for (i, s) in list.enumerated() { let n = Self.norm(s.title); if index[n] == nil { index[n] = i } }
        for (i, s) in list.enumerated() { for a in s.aliases { let n = Self.norm(a); if index[n] == nil { index[n] = i } } }
        for (i, s) in list.enumerated() {
            guard let k = s.key else { continue }
            for a in [k.rawValue, k.title] + k.aliases { let n = Self.norm(a); if index[n] == nil { index[n] = i } }
        }
        index[""] = nil
        self.index = index
    }

    static let builtin = ProfileStageBook(ProfileStatusPreset.allCases.enumerated().map { i, k in
        ProfileStage(id: UUID(uuidString: "5A6E0000-0000-4000-8000-00000000000\(i + 1)")!, key: k, color: k.color, sortOrder: i + 1)
    })

    static func norm(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// Этап по строке из базы; nil — пусто или незнакомый.
    func stage(_ status: String) -> ProfileStage? {
        if status.isEmpty { return nil }
        return index[Self.norm(status)].map { list[$0] }
    }
    /// Чьё это имя: видимое название любого этапа либо слово, под которым готовый этап лежит в базе («Бан» и «banned» —
    /// это «Banned» английского интерфейса). Второй этап с таким именем забрал бы чужие профили.
    /// Готовый этап переименован — его профили записаны новым именем, прежние слова свободны.
    func owner(of name: String) -> ProfileStage? {
        let n = Self.norm(name)
        return list.first { Self.norm($0.title) == n }
            ?? list.first { s in s.name.isEmpty && s.key.map { ([$0.rawValue] + $0.aliases).contains { Self.norm($0) == n } } == true }
    }
    func stage(id: UUID?) -> ProfileStage? { list.first { $0.id == id } }
    func stage(key: ProfileStatusPreset) -> ProfileStage? { list.first { $0.key == key } }
}

/// Этапы базы приложения: их спрашивают таблица, поиск, фильтр, файлы.
enum ProfileStages {
    private static let box = OSAllocatedUnfairLock(initialState: ProfileStageBook.builtin)
    static var book: ProfileStageBook {
        get { box.withLock { $0 } }
        set { box.withLock { $0 = newValue } }
    }
    static var all: [ProfileStage] { book.list }
    static func stage(_ status: String) -> ProfileStage? { book.stage(status) }
    static func display(_ status: String) -> String {
        status.isEmpty ? "" : book.stage(status)?.title ?? status.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Один ли это этап (для фильтра): пустая строка — «без этапа».
    static func same(_ a: String, _ b: String) -> Bool {
        let b1 = book
        if let x = b1.stage(a), let y = b1.stage(b) { return x.id == y.id }
        return ProfileStageBook.norm(a) == ProfileStageBook.norm(b)
    }
}

extension Profile {
    /// Этап для файла и таблицы: «Прогрев», который на время прогрева поставил сам Kaban, туда не едет — из файла он
    /// вернулся бы как поставленный руками, и снять его было бы некому.
    var ownStage: String { stageAuto ? "" : ProfileStages.display(status) }
}

@MainActor
extension ProfileStore {
    var stages: [ProfileStage] { stageBook.list }

    func loadStages() {
        let rows = (try? dbHandle.query("SELECT * FROM profile_stages ORDER BY sort_order, rowid")) ?? []
        stageBook = ProfileStageBook(rows.compactMap { r in
            guard let id = r.uuid("id") else { return nil }
            return ProfileStage(id: id, key: ProfileStatusPreset(rawValue: r.string("key")), name: r.string("name"),
                                aliases: r.string("aliases").split(separator: "\n").map(String.init),
                                color: ProfileColor(rawValue: r.string("color")) ?? .gray, sortOrder: r.int("sort_order"))
        })
    }

    /// Незнакомые названия становятся своими этапами: прежние статусы, строки из файлов, запись старой сборки.
    func adoptStages(_ statuses: some Sequence<String>, color: ProfileColor = .gray) {
        var fresh: [String] = [], seen = Set<String>()
        for s in statuses where !s.isEmpty && !seen.contains(s) {
            seen.insert(s)
            let n = Self.stageName(s)
            guard !n.isEmpty, stageBook.stage(n) == nil, seen.insert("\u{1}" + ProfileStageBook.norm(n)).inserted else { continue }
            fresh.append(n)
        }
        for n in fresh.sorted() { insertStage(n, color) }
        if !fresh.isEmpty { loadStages() }
    }

    static func stageName(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    private func insertStage(_ name: String, _ color: ProfileColor) -> UUID? {
        let id = UUID()
        let ok = try? dbHandle.run("""
            INSERT INTO profile_stages(id,name,color,sort_order) VALUES(?,?,?,(SELECT COALESCE(MAX(sort_order),0)+1 FROM profile_stages))
            """, [id, name, color.rawValue])
        return ok == nil ? nil : id
    }

    @discardableResult
    private func writeStage(_ s: ProfileStage) -> Bool {
        (try? dbHandle.run("UPDATE profile_stages SET name=?,aliases=?,color=?,sort_order=? WHERE id=?",
                           [s.name, s.aliases.joined(separator: "\n"), s.color.rawValue, s.sortOrder, s.id])) != nil
    }

    /// Новый этап; такой уже есть — вернуть его.
    @discardableResult
    func addStage(_ name: String, color: ProfileColor = .gray) -> UUID? {
        let n = Self.stageName(name)
        guard !n.isEmpty else { return nil }
        if let s = stageBook.owner(of: n) { return s.id }
        let id = insertStage(n, color)
        loadStages()
        notifyChange()
        return id
    }

    /// Переименовать этап вместе с профилями. false — имя пустое или занято другим этапом.
    @discardableResult
    func renameStage(_ id: UUID, to name: String) -> Bool {
        let n = Self.stageName(name)
        guard var s = stageBook.stage(id: id), !n.isEmpty, stageBook.owner(of: n).map({ $0.id == id }) ?? true else { return false }
        let old = s.title
        guard old != n else { return true }
        let ids = profileIDs(inStage: id), before = s
        if !s.aliases.contains(old) { s.aliases.append(old) }
        s.name = n
        // База не приняла название или статусы профилей — переименования нет: справочник и профили остаются прежними вместе.
        guard writeStage(s) else { return false }
        loadStages()
        guard setColumn("status", n, ids: ids, { $0.status = n }) else {
            writeStage(before)
            loadStages()
            notifyChange()
            return false
        }
        notifyChange()
        return true
    }

    func setStageColor(_ id: UUID, _ color: ProfileColor) {
        guard var s = stageBook.stage(id: id) else { return }
        s.color = color
        writeStage(s)
        loadStages()
        notifyChange()
    }

    /// Переставить этап на место `to` (номер в списке после перестановки).
    func moveStage(_ id: UUID, to: Int) {
        var list = stages
        guard let from = list.firstIndex(where: { $0.id == id }) else { return }
        let s = list.remove(at: from)
        list.insert(s, at: min(max(0, to), list.count))
        try? dbHandle.transaction { for i in list.indices { list[i].sortOrder = i + 1; writeStage(list[i]) } }
        loadStages()
        notifyChange()
    }

    /// Удалить этап; его профили — на этап `target` (nil — без этапа). Прежние названия переходят к `target`:
    /// шаблоны и списки, которые знали старое имя, попадут туда же.
    func deleteStage(_ id: UUID, moveTo target: UUID?) {
        guard let s = stageBook.stage(id: id), id != target else { return }
        setStage(profileIDs(inStage: id), stageBook.stage(id: target)?.title ?? "")
        // Профили не перенеслись (база не приняла запись) — этап остаётся: иначе они оказались бы в этапе, которого нет.
        guard profileIDs(inStage: id).isEmpty else { notifyChange(); return }
        if var t = stageBook.stage(id: target) {
            t.aliases += ([s.title] + s.aliases).filter { !t.aliases.contains($0) }
            writeStage(t)
        }
        _ = try? dbHandle.run("DELETE FROM profile_stages WHERE id=?", [id])
        loadStages()
        notifyChange()
    }

    /// Вернуть только что удалённый этап на прежнее место.
    func restoreStage(_ s: ProfileStage) {
        guard stageBook.stage(id: s.id) == nil, stageBook.owner(of: s.title) == nil else { return }
        _ = try? dbHandle.run("INSERT INTO profile_stages(id,key,name,aliases,color,sort_order) VALUES(?,?,?,?,?,?)",
                              [s.id, s.key?.rawValue ?? "", s.name, s.aliases.joined(separator: "\n"), s.color.rawValue, s.sortOrder])
        loadStages()
        notifyChange()
    }

    /// Профили этапа — все, включая архив.
    func profileIDs(inStage id: UUID) -> [UUID] {
        var known: [String: Bool] = [:]
        return profiles.filter { p in
            if let k = known[p.status] { return k }
            let k = stageBook.stage(p.status)?.id == id
            known[p.status] = k
            return k
        }.map(\.id)
    }

    /// Поставить этап пачкой; `auto` — ставит сам Kaban по прогреву.
    func setStage(_ ids: [UUID], _ status: String, auto: Bool = false) {
        let v = Self.stageName(status)
        adoptStages([v])
        let changed = ids.filter { profile($0).map { $0.status != v || $0.stageAuto != auto } ?? false }
        let moved = changed.filter { id in profile(id).map { !sameStage($0.status, v) } ?? false }
        guard !changed.isEmpty else { return }
        let flag = changed.filter { profile($0)?.stageAuto != auto }
        guard setColumn("status", v, ids: ids, { $0.status = v }) else { return }   // не записалось — ни отметки «сам», ни строки в журнале
        if !flag.isEmpty { setColumn("stage_auto", auto, ids: flag) { $0.stageAuto = auto } }
        journal.note(moved, .stage, v)
    }

    private func sameStage(_ a: String, _ b: String) -> Bool {
        if let x = stageBook.stage(a), let y = stageBook.stage(b) { return x.id == y.id }
        return ProfileStageBook.norm(a) == ProfileStageBook.norm(b)
    }

    /// Этап сменили, не тронув отметку «поставил Kaban», — значит, руками.
    func byHand(_ p: Profile) -> Profile {
        // ⌘Z вернула «Прогрев», который ставил Kaban, а прогрев уже кончился: снять его было бы некому.
        if p.stageAuto, profile(p.id)?.stageAuto == false, !warmingNow.contains(p.id) {
            var p = p
            p.stageAuto = false
            p.status = ""
            return p
        }
        guard p.stageAuto, let old = profile(p.id), old.stageAuto, old.status != p.status else { return p }
        var p = p
        p.stageAuto = false
        return p
    }

    // MARK: Прогрев

    /// Начался настоящий прогрев: этапа нет — ставим «Прогрев». Поставленный руками не трогаем; этап «Прогрев» удалён — тоже.
    func warmStarted(_ id: UUID) {
        warmingNow.insert(id)
        guard let p = profile(id), stageBook.stage(p.status) == nil, p.status.trimmingCharacters(in: .whitespaces).isEmpty,
              let s = stageBook.stage(key: .warming) else { return }
        setStage([id], s.title, auto: true)
    }

    /// Прогрев кончился (или оборвался): свой «Прогрев» снимаем. `done` — прошёл до конца, пишем в журнал.
    func warmEnded(_ id: UUID, done: Bool) {
        warmingNow.remove(id)
        if done { journal.note([id], .warmed) }
        guard let p = profile(id), p.stageAuto else { return }
        setStage([id], "")
    }

    /// Запуск программы: «Прогрев», оставшийся от прогрева, который оборвал выход из Kaban.
    func clearStaleWarming() {
        let ids = profiles.filter(\.stageAuto).map(\.id)
        if !ids.isEmpty { setStage(ids, "") }
    }
}
