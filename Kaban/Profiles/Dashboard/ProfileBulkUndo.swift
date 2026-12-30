import Foundation

// «Вернуть» для массовых правок таблицы профилей. Правка делается сразу, без вопроса; перед ней и после неё
// снимается состояние затронутых профилей, а «Вернуть» (плашка и ⌘Z) возвращает ровно то, что правка поменяла.
// Новая массовая правка получает возврат одной обёрткой `ProfilesModel.bulkEdit` — отдельного кода возврата не нужно.

/// Какие поля профиля меняет массовая правка: только их «Вернуть» и возвращает.
struct ProfileBulkFields: OptionSet, Sendable {
    let rawValue: Int
    static let group = ProfileBulkFields(rawValue: 1 << 0)
    /// Статус («Прогрев», «Готов»… или свой).
    static let status = ProfileBulkFields(rawValue: 1 << 1)
    static let pinned = ProfileBulkFields(rawValue: 1 << 2)
    static let tags = ProfileBulkFields(rawValue: 1 << 3)
    /// Прокси вместе с тем, что подстраивается под него: режим сети и устройство (пояс, язык, место).
    static let proxy = ProfileBulkFields(rawValue: 1 << 4)
    static let color = ProfileBulkFields(rawValue: 1 << 5)
    static let note = ProfileBulkFields(rawValue: 1 << 6)
    /// Режим сети («только через прокси» или прямой выход) — когда его меняют отдельно от прокси.
    static let netMode = ProfileBulkFields(rawValue: 1 << 7)
    /// Устройство (маскировка) — когда его меняют отдельно от прокси.
    static let device = ProfileBulkFields(rawValue: 1 << 8)
    /// В архиве или нет.
    static let state = ProfileBulkFields(rawValue: 1 << 9)
}

/// Состояние пачки профилей в один момент: сами профили и (если правка про теги) их теги.
@MainActor
struct ProfileBulkSnapshot {
    private(set) var profiles: [UUID: Profile] = [:]
    private(set) var tags: [UUID: Set<String>] = [:]

    init(_ ids: [UUID], fields: ProfileBulkFields) {
        let store = BrowserApp.shared.profiles
        for id in ids { if let p = store.profile(id) { profiles[id] = p } }
        if fields.contains(.tags) {
            // Одним запросом прямо из базы, мимо `ProfileListCache`: его обновление заодно раздаёт номера новым
            // профилям (по записи на профиль) — снимку это не нужно, а правку тысячи профилей удвоило бы в запросах.
            let map = store.tagMap()
            for id in ids { tags[id] = Set(map[id] ?? []) }
        }
    }
}

/// Сделанная массовая правка: что было, что стало и у каких профилей действительно что-то поменялось.
@MainActor
struct ProfileBulkChange {
    let fields: ProfileBulkFields
    let before: ProfileBulkSnapshot
    let after: ProfileBulkSnapshot
    /// Профили, у которых правка что-то поменяла, в порядке выделения.
    let changed: [UUID]

    init(_ ids: [UUID], fields: ProfileBulkFields, before: ProfileBulkSnapshot, after: ProfileBulkSnapshot) {
        self.fields = fields
        self.before = before
        self.after = after
        changed = ids.filter { id in
            guard let b = before.profiles[id], let a = after.profiles[id] else { return false }
            if fields.contains(.tags), before.tags[id] != after.tags[id] { return true }
            return (fields.contains(.group) && a.groupID != b.groupID)
                || (fields.contains(.status) && (a.status != b.status || a.stageAuto != b.stageAuto))
                || (fields.contains(.pinned) && a.pinned != b.pinned)
                || (fields.contains(.proxy) && (a.proxyID != b.proxyID || a.netMode != b.netMode || a.fingerprintJSON != b.fingerprintJSON))
                || (fields.contains(.color) && a.color != b.color)
                || (fields.contains(.note) && a.note != b.note)
                || (fields.contains(.netMode) && a.netMode != b.netMode)
                || (fields.contains(.device) && a.fingerprintJSON != b.fingerprintJSON)
                || (fields.contains(.state) && a.state != b.state)
        }
    }

    /// Вернуть как было. Поле возвращается, только если с момента правки его никто не менял: то, что человек успел
    /// поправить после, остаётся. Профиль, удалённый навсегда, пропускается; группы или прокси, которых уже нет,
    /// не воскресают (профиль остаётся без группы / с нынешним прокси). Возвращает число поправленных профилей.
    @discardableResult
    func restore() -> Int { restoreReport().touched }

    /// Если А сохраняет X, Б не вернётся на X и сохранит Y. Тогда и В не должен получить Y.
    /// Свободные циклы меняются целиком, исходно общий прокси сам по себе возврату не мешает.
    private func heldProxies(open: Set<UUID>) -> [UUID: ProfileBulkRestoreReport.Miss] {
        guard fields.contains(.proxy) else { return [:] }
        let app = BrowserApp.shared
        var dependencies: [UUID: [UUID]] = [:]
        var pending: [(UUID, ProfileBulkRestoreReport.Miss)] = []
        for id in changed {
            guard let p = app.profiles.profile(id), let current = p.proxyID,
                  let b = before.profiles[id], let a = after.profiles[id], current != b.proxyID else { continue }
            if open.contains(id) {
                pending.append((current, .openNow))
            } else if p.state == .pendingDeletion || current != a.proxyID || p.netMode != a.netMode {
                pending.append((current, .changedSince))
            } else if let old = b.proxyID {
                if app.proxies.proxy(old) == nil { pending.append((current, .proxyGone)) }
                else { dependencies[old, default: []].append(current) }
            }
        }
        var held: [UUID: ProfileBulkRestoreReport.Miss] = [:]
        while let (proxy, reason) = pending.popLast() {
            if let known = held[proxy], known <= reason { continue }
            held[proxy] = reason
            for next in dependencies[proxy] ?? [] { pending.append((next, reason)) }
        }
        return held
    }

    /// То же, с честным итогом: у скольких профилей всё стало как до правки, у скольких нет и почему.
    func restoreReport(skipOpen: Bool = false) -> ProfileBulkRestoreReport {
        let openNow = skipOpen ? ProxyDeal.openNow() : []
        let app = BrowserApp.shared
        let store = app.profiles
        let groups = ProfileListCache.shared.groupsByID
        var plans: [UUID: Profile] = [:]
        var wasBefore: [UUID: Profile] = [:]
        var order: [UUID] = []
        var reapply: [UUID] = []
        var archivedBack: [UUID] = []
        var report = ProfileBulkRestoreReport(total: changed.count)
        var misses: [UUID: ProfileBulkRestoreReport.Miss] = [:]
        let held = heldProxies(open: openNow)
        for id in changed {
            guard var p = store.profile(id), p.state != .pendingDeletion, let b = before.profiles[id], let a = after.profiles[id] else {
                misses[id] = .deleted
                continue
            }
            if openNow.contains(id) { misses[id] = .openNow; continue }   // открытому профилю прокси на ходу не меняем
            let was = p
            // Причина, по которой профиль вернулся не целиком; из нескольких остаётся самая весомая (первая в `Miss`).
            func miss(_ m: ProfileBulkRestoreReport.Miss) { misses[id] = min(misses[id] ?? m, m) }
            // Поле правка меняла, а сейчас в нём не то, что она поставила, и не то, что было, — его поправили после.
            func back<V: Equatable>(_ key: WritableKeyPath<Profile, V>) {
                guard a[keyPath: key] != b[keyPath: key], p[keyPath: key] != b[keyPath: key] else { return }
                if p[keyPath: key] == a[keyPath: key] { p[keyPath: key] = b[keyPath: key] } else { miss(.changedSince) }
            }
            if fields.contains(.group), a.groupID != b.groupID, p.groupID != b.groupID {
                if p.groupID == a.groupID {
                    p.groupID = b.groupID.flatMap { groups[$0] == nil ? nil : $0 }
                    if p.groupID != b.groupID { miss(.groupGone) }
                } else {
                    miss(.changedSince)
                }
            }
            // Этап и отметка «поставил автомат» — одно значение: возвращаются только вместе. Этап с тех пор сменили —
            // не трогаем и отметку, иначе конец прогрева стёр бы чужой ручной этап.
            if fields.contains(.status), a.status != b.status || a.stageAuto != b.stageAuto, p.status != b.status || p.stageAuto != b.stageAuto {
                if p.status == a.status, p.stageAuto == a.stageAuto { p.status = b.status; p.stageAuto = b.stageAuto } else { miss(.changedSince) }
            }
            if fields.contains(.pinned) { back(\.pinned) }
            if fields.contains(.color) { back(\.color) }
            if fields.contains(.note) { back(\.note) }
            if fields.contains(.state) { back(\.state) }
            // Прокси вернуть не вышло (его больше нет или его сменили после правки) — устройство остаётся под нынешний.
            var proxyStays = false
            if fields.contains(.proxy) {
                var proxyBack = p.proxyID == b.proxyID && p.netMode == b.netMode
                if !proxyBack {
                    if p.proxyID != a.proxyID || p.netMode != a.netMode {
                        miss(.changedSince)
                    } else if let old = b.proxyID, old != p.proxyID, let reason = held[old] {
                        miss(reason)
                    } else if b.proxyID == nil || app.proxies.proxy(b.proxyID) != nil {
                        p.proxyID = b.proxyID
                        p.netMode = b.netMode
                        proxyBack = true
                    } else {
                        miss(.proxyGone)
                    }
                }
                // Устройство подстраивалось под прокси и возвращается вместе с ним — но, как любое поле, только если
                // после правки его не меняли руками. Прокси не вернулся — устройство остаётся под нынешний прокси.
                if proxyBack, p.fingerprintJSON != b.fingerprintJSON {
                    if p.fingerprintJSON == a.fingerprintJSON { p.fingerprintJSON = b.fingerprintJSON } else { miss(.changedSince) }
                }
                proxyStays = !proxyBack
            }
            if fields.contains(.netMode) { back(\.netMode) }
            // «Сделать как у…» меняет прокси и устройство одной правкой: прежнее устройство (с поясом прежнего прокси)
            // без прежнего прокси не возвращается — иначе пояс и адрес разошлись бы.
            if fields.contains(.device), !proxyStays { back(\.fingerprintJSON) }
            guard p != was else { continue }
            plans[id] = p
            wasBefore[id] = was
            order.append(id)
            if p.proxyID != was.proxyID || p.netMode != was.netMode || p.fingerprintJSON != was.fingerprintJSON { reapply.append(id) }
            if p.state == .archived, was.state != .archived { archivedBack.append(id) }
        }
        // В архив возвращаются без окон — как при обычном переносе в архив.
        archivedBack.forEach { app.retire($0, reason: BrowserApp.archivedReason, keepsTabs: true) }
        var touched = Set(order)
        // Закрытие окон могло дозаписать правку карточки, ждавшую перезапуска окна (прокси, защита): поверх неё
        // ложится только то, что меняет сам возврат, а не вся прежняя копия профиля.
        if !order.isEmpty, !store.update(ids: order, { p in
            guard let plan = plans[p.id], let was = wasBefore[p.id] else { return }
            p = p == was ? plan : Self.carry(plan, from: was, onto: p)
        }) {
            // База запись не приняла: всё осталось как было до «Вернуть», и сказать надо именно это.
            for id in order { misses[id] = .notSaved }
            touched = []
            reapply = []
        }
        // Открытые профили перезапускаются по разу — как при самой смене прокси или устройства.
        reapply.forEach { app.reapplyProfile($0) }
        if fields.contains(.tags) {
            let now = ProfileListCache.shared.tagMap
            var add: [String: [UUID]] = [:], remove: [String: [UUID]] = [:]
            for id in changed {
                guard let p = store.profile(id), p.state != .pendingDeletion else { continue }
                let b = before.tags[id] ?? [], a = after.tags[id] ?? [], have = Set(now[id] ?? [])
                for t in a.subtracting(b) where have.contains(t) { remove[t, default: []].append(id) }
                for t in b.subtracting(a) where !have.contains(t) { add[t, default: []].append(id) }
            }
            for (t, ids) in remove.sorted(by: { $0.key < $1.key }) { store.removeTagMany(ids, t); touched.formUnion(ids) }
            for (t, ids) in add.sorted(by: { $0.key < $1.key }) { store.addTagsMany(ids, [t]); touched.formUnion(ids) }
        }
        report.touched = touched.count
        for m in misses.values { report.missed[m, default: 0] += 1 }
        return report
    }
}

extension ProfileBulkChange {
    /// Перенести правку возврата (разницу `was` → `plan`) на свежую запись профиля: поля, которые возврат
    /// не трогает, остаются такими, какими их успели записать.
    static func carry(_ plan: Profile, from was: Profile, onto fresh: Profile) -> Profile {
        var p = fresh
        func move<V: Equatable>(_ key: WritableKeyPath<Profile, V>) {
            if plan[keyPath: key] != was[keyPath: key] { p[keyPath: key] = plan[keyPath: key] }
        }
        move(\.groupID); move(\.status); move(\.stageAuto); move(\.pinned); move(\.color); move(\.note)
        move(\.state); move(\.proxyID); move(\.netMode); move(\.fingerprintJSON)
        return p
    }
}

/// Итог возврата массовой правки: у скольких профилей всё стало как до правки, у скольких нет и почему.
struct ProfileBulkRestoreReport: Equatable {
    /// Почему профиль вернулся не целиком. Порядок — от самой весомой причины.
    enum Miss: Int, Comparable, CaseIterable {
        /// Профиль удалён навсегда (или удаляется).
        case deleted
        /// База не приняла запись.
        case notSaved
        /// Прежнего прокси больше нет — остался нынешний.
        case proxyGone
        /// Профиль открыт, а менять прокси открытым профилям человек не разрешал.
        case openNow
        /// Прежней группы больше нет — профиль остался без группы.
        case groupGone
        /// Поле успели поменять после правки — правка человека сохранена.
        case changedSince

        static func < (l: Miss, r: Miss) -> Bool { l.rawValue < r.rawValue }

        func text(_ n: Int) -> String {
            switch self {
            case .deleted: String(localized: "профиль удалён — \(n)")
            case .notSaved: String(localized: "база не приняла запись — \(n)")
            case .proxyGone: String(localized: "прежнего прокси больше нет — \(n)")
            case .openNow: String(localized: "профиль открыт — \(n)")
            case .groupGone: String(localized: "прежней группы больше нет — \(n)")
            case .changedSince: String(localized: "изменены после правки — \(n)")
            }
        }
    }

    /// Сколько профилей правка изменила.
    var total = 0
    /// Сколько профилей возврат поправил записью (у остальных либо уже всё как было, либо вернуть нечего).
    var touched = 0
    /// Профили, вернувшиеся не целиком, по причинам.
    var missed: [Miss: Int] = [:]

    /// У скольких профилей теперь всё как до правки.
    var restored: Int { total - missed.values.reduce(0, +) }

    /// Что сказать человеку: «Возвращено» — только когда вернулось всё.
    var outcome: UndoOutcome {
        guard restored < total else { return .restored }
        let why = Miss.allCases.compactMap { m in missed[m].map { m.text($0) } }.joined(separator: ", ")
        // «Ничего не возвращено» — только когда возврат и правда ничего не тронул; профиль, оставшийся без группы
        // (прежней группы больше нет), тронут, хотя прежним не стал.
        return restored == 0 && touched == 0
            ? .failed(String(localized: "Ничего не возвращено: \(why)"))
            : .partial(String(localized: "Возвращено: \(restored) из \(total). Не возвращено: \(why)"))
    }
}

@MainActor
extension ProfilesModel {
    /// Со скольких профилей о правке сообщает плашка «… · Вернуть». Правка одного профиля плашку не показывает
    /// (её и так видно в строке), но ⌘Z её возвращает.
    static let bulkToastFrom = 2

    /// Массовая правка с «Вернуть»: `edit` выполняется сразу; если он что-то поменял в полях `fields` —
    /// плашка «<message(N)> · Вернуть» и пункт «Отменить <actionName>» по ⌘Z. Возвращает изменённые профили.
    /// `toast` — показывать ли плашку; nil — по числу профилей (`bulkToastFrom`). Правке, которую в строке
    /// может быть не видно (заметка при скрытом столбце), плашка нужна и для одного профиля.
    /// `alsoUndo` — что вернуть тем же «Вернуть» сверх полей `fields`.
    @discardableResult
    func bulkEdit(_ ids: [UUID], fields: ProfileBulkFields, actionName: String, message: (Int) -> String, toast: Bool? = nil,
                  undoSkipsOpen: Bool = false, alsoUndo: (@MainActor () -> Void)? = nil, _ edit: () -> Void) -> [UUID] {
        var seen = Set<UUID>()
        let ids = ids.filter { seen.insert($0).inserted }
        let before = ProfileBulkSnapshot(ids, fields: fields)
        // Тег сняли с последнего профиля — запись вида его раздела убирается как лишняя; «Вернуть» возвращает и её.
        let tagViews = fields.contains(.tags) ? ProfileViewMemory.tagRecords(Set(before.tags.values.joined())) : [:]
        edit()
        let change = ProfileBulkChange(ids, fields: fields, before: before, after: ProfileBulkSnapshot(ids, fields: fields))
        let n = change.changed.count
        guard n > 0 else { return [] }
        UndoCenter.offerReporting(message(n), actionName: actionName, toast: toast ?? (n >= Self.bulkToastFrom)) {
            let report = change.restoreReport(skipOpen: undoSkipsOpen)
            ProfileViewMemory.putBackTagRecords(tagViews)
            alsoUndo?()
            return report.outcome
        }
        return change.changed
    }

    // MARK: Группа целиком

    /// Удалить группу (профили остаются, но уже без группы) — сразу, с «Вернуть»: группа возвращается с тем же
    /// названием, цветом и местом в списке, профили — обратно в неё (кроме тех, что за это время попали в другую).
    func deleteGroup(_ id: UUID) {
        let app = BrowserApp.shared
        let store = app.profiles
        guard let g = ProfileListCache.shared.groupsByID[id] else { return }
        let members = store.profiles.filter { $0.groupID == id }.map(\.id)
        let viewKey = ProfileViewMemory.key(.group(id))
        let view = app.database.setting(viewKey)
        store.deleteGroup(id)
        // База удаление не приняла — группа на месте: ни «удалена», ни «Вернуть».
        guard !store.groups().contains(where: { $0.id == id }) else {
            Toast.showError(String(localized: "Не удалось удалить группу «\(g.name)»: база не приняла запись"), details: "", in: Toast.controlCenterWindow)
            return
        }
        UndoCenter.offerReporting(String(localized: "Группа «\(g.name)» удалена"), actionName: String(localized: "удаление группы")) {
            let store = BrowserApp.shared.profiles
            // База не приняла группу — профили не трогаем: иначе они оказались бы в группе, которой нет,
            // и пропали бы из всех разделов групп.
            guard store.restoreGroup(g) else { return .failed(String(localized: "Не удалось вернуть группу «\(g.name)»: база не приняла запись")) }
            let alive = members.filter { id in store.profile(id).map { $0.state != .pendingDeletion } ?? false }
            let back = alive.filter { store.profile($0)?.groupID == nil }
            if !back.isEmpty { store.setGroup(back, g.id) }
            if let view { BrowserApp.shared.database.setSetting(viewKey, view) }   // сортировка и фильтр группы — тоже
            guard back.count < alive.count else { return .restored }
            return .partial(String(localized: "Группа «\(g.name)» возвращена. Профилей в ней: \(back.count) из \(alive.count) — остальные уже в другой группе"))
        }
    }

    // MARK: Переименование тега

    /// Тег переименован (или слит с другим): запомненный вид раздела и условия своих списков переезжают на новое
    /// название, а «Вернуть» возвращает прежнее — и расклеивает слитые теги по профилям, как было.
    func tagRenamed(_ rename: ProfileTagRename, to real: String) {
        let old = rename.old
        guard old != real else { return }
        // У тега-получателя свой вид раздела уже был: при слиянии вид старого тега просто пропадает — «Вернуть» его вернёт.
        let targetHadView = ProfileViewMemory.tagRecord(real) != nil
        ProfileViewMemory.moveTagRecord(rename.view, from: old, to: real)
        let refs = TagRefs.renamed(old, to: real)
        let onScreen = quickFilter.tags.contains(old)
        // Условие «А или Б» после слияния стало «Б»: обратное переименование дало бы «А» и потеряло Б. Помним набор целиком.
        let liveBefore = quickFilter.tags
        if onScreen { quickFilter.renameTag(old, to: real) }
        let liveAfter = quickFilter.tags
        UndoCenter.offer(String(localized: "Тег «\(old)» переименован в «\(real)»"), actionName: String(localized: "переименование тега")) { [weak self] in
            let store = BrowserApp.shared.profiles
            let wasOpen = self?.section == .tag(real)
            if rename.merged {
                // Теги были слиты: старый тег — обратно его профилям; новый снимается с тех, у кого его не было.
                let alive = rename.holders.filter { store.profile($0) != nil }
                store.addTagsMany(alive, [old])
                store.removeTagMany(alive.filter { !rename.hadTarget.contains($0) }, real)
                if targetHadView {
                    if let view = rename.view { BrowserApp.shared.database.setSetting(ProfileViewMemory.key(.tag(old)), view) }
                } else {
                    ProfileViewMemory.moveTagRecord(ProfileViewMemory.tagRecord(real), from: real, to: old)
                }
            } else {
                let view = ProfileViewMemory.tagRecord(real)
                store.renameTag(real, to: old)
                ProfileViewMemory.moveTagRecord(view, from: real, to: old)
            }
            refs.renameBack(real, to: old)
            if wasOpen { self?.section = .tag(old) }
            if onScreen, self?.quickFilter.tags == liveAfter {
                self?.quickFilter.tags = liveBefore   // фильтр с тех пор не трогали — прежний набор целиком
            } else if onScreen || !rename.merged, self?.quickFilter.tags.contains(real) == true {
                self?.quickFilter.renameTag(real, to: old)
            }
        }
    }
}

/// Всё, что помнит тег по названию вне профилей: свои списки, запомненные фильтры разделов, начальный раздел, расписания
/// прогрева и шаблоны. Новое место, которое запоминает тег, добавляется сюда — иначе после переименования оно
/// молча ищет тег, которого нет. Группы запоминаются номером, им это не нужно.
@MainActor
struct TagRefs {
    private var lists: [UUID] = [], views: [String] = [], schedules: [UUID] = [], templates: [UUID] = []
    private var atLaunch = false
    /// Условия списков и запомненные виды до переименования и сразу после него. Слияние превращает «А или Б» в «Б»,
    /// и обратным переименованием прежний набор не получить: «Вернуть» кладёт запомненное целиком — там, где
    /// с тех пор ничего не меняли.
    private var listsWere: [UUID: (before: ProfileQuickFilter, after: ProfileQuickFilter)] = [:]
    private var viewsWere: [String: (before: String, after: String)] = [:]

    static func renamed(_ old: String, to new: String) -> TagRefs {
        var r = TagRefs()
        let db = BrowserApp.shared.database
        let listsBefore = Dictionary(ProfileSavedLists.all.map { ($0.id, $0.filter) }, uniquingKeysWith: { a, _ in a })
        var viewsBefore: [String: String] = [:]
        for k in db.settingKeys(prefix: ProfileViewMemory.keyPrefix) { viewsBefore[k] = db.setting(k) }
        r.lists = ProfileSavedLists.tagRenamed(old, to: new)
        r.views = ProfileViewMemory.retag(from: old, to: new)
        for l in ProfileSavedLists.all where r.lists.contains(l.id) { if let was = listsBefore[l.id] { r.listsWere[l.id] = (was, l.filter) } }
        for k in r.views { if let was = viewsBefore[k], let now = db.setting(k) { r.viewsWere[k] = (was, now) } }
        r.atLaunch = LaunchStart.tagRenamed(old, to: new)
        PultHistory.shared.renameTag(old, to: new)
        r.schedules = RobotScheduler.shared.renameTag(old, to: new)
        r.templates = BrowserApp.shared.templates.renameTag(old, to: new)
        return r
    }

    /// «Вернуть»: прежнее название — только там, где его меняли.
    func renameBack(_ new: String, to old: String) {
        let db = BrowserApp.shared.database
        var exact = Set<UUID>()
        for l in ProfileSavedLists.all { if let was = listsWere[l.id], l.filter == was.after { ProfileSavedLists.setFilter(l.id, was.before); exact.insert(l.id) } }
        ProfileSavedLists.renameTag(new, to: old, inLists: lists.filter { !exact.contains($0) })
        var exactViews = Set<String>()
        for (k, was) in viewsWere where db.setting(k) == was.after { db.setSetting(k, was.before); exactViews.insert(k) }
        let restViews = views.filter { !exactViews.contains($0) }
        if !restViews.isEmpty { ProfileViewMemory.retag(from: new, to: old, only: restViews) }
        if atLaunch { LaunchStart.tagRenamed(new, to: old) }
        PultHistory.shared.renameTag(new, to: old)
        RobotScheduler.shared.renameTag(new, to: old, only: schedules)
        BrowserApp.shared.templates.renameTag(new, to: old, only: templates)
    }
}

/// Что было с тегом до переименования (снимается до записи в базу).
@MainActor
struct ProfileTagRename {
    let old: String
    /// Профили со старым тегом.
    let holders: [UUID]
    /// Тег с новым названием уже был — переименование сольёт два тега в один.
    let merged: Bool
    /// Профили, у которых тег с новым названием уже стоял.
    let hadTarget: Set<UUID>
    /// Запомненный вид раздела этого тега.
    let view: String?

    init(_ old: String, to new: String) {
        self.old = old
        view = ProfileViewMemory.tagRecord(old)
        let cache = ProfileListCache.shared
        let map = cache.tagMap
        let target = cache.tags.first { $0.name != old && $0.name.caseInsensitiveCompare(new) == .orderedSame }?.name
        holders = map.filter { $0.value.contains(old) }.map(\.key)
        merged = target != nil
        hadTarget = target.map { t in Set(map.filter { $0.value.contains(t) }.map(\.key)) } ?? []
    }
}

@MainActor
extension ProfileStore {
    /// Вернуть удалённую группу с прежним номером, названием, цветом и местом в списке.
    /// true — группа снова в базе (записана сейчас или уже была там).
    @discardableResult
    func restoreGroup(_ g: ProfileGroup) -> Bool {
        _ = try? dbHandle.run("INSERT OR IGNORE INTO profile_groups(id,name,color,sort_order) VALUES(?,?,?,?)", [g.id, g.name, g.color.rawValue, g.sortOrder])
        let there = ((try? dbHandle.query("SELECT id FROM profile_groups WHERE id=?", [g.id])) ?? []).isEmpty == false
        notifyChange()
        return there
    }

}

@MainActor
extension ProfileViewMemory {
    /// Записи вида разделов этих тегов, как они лежат в настройках (у кого записи нет — того в ответе нет).
    static func tagRecords(_ names: Set<String>) -> [String: String] {
        var out: [String: String] = [:]
        for n in names { if let r = tagRecord(n) { out[n] = r } }
        return out
    }

    /// Вернуть записи вида разделов тегов, которые за это время убрались как лишние (тег исчезал и вернулся).
    /// Тега по-прежнему нет или у раздела уже новый вид — запись не трогается.
    static func putBackTagRecords(_ records: [String: String]) {
        guard !records.isEmpty else { return }
        let db = BrowserApp.shared.database
        let alive = Set(BrowserApp.shared.profiles.tagMap().values.joined())
        for (name, record) in records where alive.contains(name) && db.setting(key(.tag(name))) == nil {
            db.setSetting(key(.tag(name)), record)
        }
    }

    /// Тег переименован: в запомненных видах разделов условие «тег = old» становится «тег = new».
    /// `only` — трогать только эти записи (возврат переименования). Возвращает ключи поправленных записей.
    @discardableResult
    static func retag(from old: String, to new: String, only: [String]? = nil) -> [String] {
        let db = BrowserApp.shared.database
        var touched: [String] = []
        for k in only ?? db.settingKeys(prefix: keyPrefix) {
            guard let text = db.setting(k), var stored = try? JSONDecoder().decode(Stored.self, from: Data(text.utf8)), stored.renameTag(old, to: new) else { continue }
            guard let data = try? JSONEncoder().encode(stored), let out = String(data: data, encoding: .utf8) else { continue }
            db.setSetting(k, out)
            touched.append(k)
        }
        return touched
    }
}
