import AppKit

// Режим импорта «Обновить найденные профили»: строка таблицы, чьё название совпало с профилем в Kaban, не пропускается, а
// меняет у него группу, теги, этап, заметку и прокси — только непустые ячейки. Перед записью — «было → стало», после —
// «Вернуть» (`ProfilesModel.bulkEdit`). Куки, устройство и стартовая страница не меняются; новых профилей этот режим не создаёт.

extension ProfileCsvImport {
    /// Профиль Kaban, каким он виден импорту.
    struct Current: Equatable {
        var id: UUID
        var name: String
        var group = ""
        var tags: [String] = []
        var status = ""
        var note = ""
        /// Ключ прокси (адрес, порт, логин, пароль) и его подпись без логина — «192.0.2.10:1080».
        var proxyKey: String?
        var proxyType: ProxyProtocol?
        var proxyText = ""
        /// Тот же ключ без пароля (адрес, порт, логин): таблица, выгруженная без паролей, пароля не знает — по этому
        /// ключу видно, что прокси в строке тот же самый, и менять его не надо. nil — прокси у профиля нет.
        var proxyAddressKey: String?
        /// Прямой выход запрещён: есть прокси или режим «только через прокси».
        var closed = false
        /// Номер профиля в Kaban (столбец «№» своей таблицы): по нему различаются профили с одним названием.
        var number: Int?
    }

    struct FieldChange: Equatable {
        enum Kind: Equatable { case group, tags, status, note, proxy }
        var kind: Kind
        var before: String
        var after: String

        var title: String {
            switch kind {
            case .group: String(localized: "Группа")
            case .tags: String(localized: "Теги")
            case .status: String(localized: "Этап")
            case .note: String(localized: "Заметка")
            case .proxy: String(localized: "Прокси")
            }
        }
    }

    struct Update: Equatable {
        var profile: UUID
        var line: Int
        var name: String
        var changes: [FieldChange]
        var row: Row
    }

    struct UpdatePlan: Equatable {
        /// Профили, у которых что-то изменится.
        var updates: [Update] = []
        /// Нашлись, но в таблице то же самое.
        var same = 0
        /// Строки, которым профиль не нашёлся (или у строки нет названия): в этом режиме ничего не создаётся.
        var notFound: [Int] = []
        /// Строки, чьё название носят несколько профилей, а номера профиля («№» своей таблицы) в строке нет или он
        /// не подошёл: какому из двойников что менять — не понять, ничего не меняется.
        var ambiguous: [Int] = []
        var skipped: [Skip] = []

        var fields: ProfileBulkFields {
            var f: ProfileBulkFields = []
            for c in updates.flatMap(\.changes) {
                switch c.kind {
                case .group: f.insert(.group)
                case .tags: f.insert(.tags)
                case .status: f.insert(.status)
                case .note: f.insert(.note)
                case .proxy: f.insert(.proxy)
                }
            }
            return f
        }
    }

    /// Что поменяется. Совпадение — по названию без учёта регистра. Название носят несколько профилей — нужен ещё
    /// и номер профиля из столбца «№» своей таблицы: порядок строк ничего не значит (таблицу могли отсортировать),
    /// и «первая строка — первому двойнику» меняло местами прокси, заметки и группы. Пустая ячейка не меняет ничего.
    static func updates(_ plan: Plan, _ current: [Current]) -> UpdatePlan {
        var byName: [String: [Current]] = [:]
        for c in current { byName[c.name.lowercased(), default: []].append(c) }
        let twins = Set(byName.filter { $0.value.count > 1 }.keys)
        var out = UpdatePlan(skipped: plan.skipped)
        let noGroup = String(localized: "Без группы"), noStage = String(localized: "Без этапа"), noTags = String(localized: "Без тегов")
        let noProxy = String(localized: "Без прокси"), noNote = String(localized: "Пусто")
        for row in plan.rows {
            let key = row.name.lowercased()
            guard !row.name.isEmpty, var list = byName[key] else { out.notFound.append(row.line); continue }
            let c: Current
            if twins.contains(key) {
                guard let n = row.number, let i = list.firstIndex(where: { $0.number == n }) else { out.ambiguous.append(row.line); continue }
                c = list.remove(at: i)
            } else {
                guard !list.isEmpty else { out.notFound.append(row.line); continue }
                c = list.removeFirst()
            }
            byName[key] = list
            var changes: [FieldChange] = []
            if !row.group.isEmpty, row.group.lowercased() != c.group.lowercased() {
                changes.append(FieldChange(kind: .group, before: c.group.isEmpty ? noGroup : c.group, after: row.group))
            }
            if !row.tags.isEmpty, Set(row.tags.map { $0.lowercased() }) != Set(c.tags.map { $0.lowercased() }) {
                changes.append(FieldChange(kind: .tags, before: c.tags.isEmpty ? noTags : c.tags.joined(separator: ", "), after: row.tags.joined(separator: ", ")))
            }
            if !row.status.isEmpty, row.status != ProfileStages.display(c.status) {
                let was = ProfileStages.display(c.status)
                changes.append(FieldChange(kind: .status, before: was.isEmpty ? noStage : was, after: row.status))
            }
            if !row.note.isEmpty, noteAfter(row, current: c.note) != c.note.trimmingCharacters(in: .whitespacesAndNewlines) {
                let adds = row.noteAppends && !c.note.isEmpty
                changes.append(FieldChange(kind: .note, before: c.note.isEmpty ? noNote : brief(c.note), after: (adds ? "+ " : "") + brief(row.note)))
            }
            if let p = row.proxy {
                let typeDiffers = !p.typeGuessed && c.proxyType != nil && p.proto != c.proxyType
                // Пароля в строке нет (таблица выгружена без паролей), а адрес, порт и логин те же — это тот же прокси:
                // иначе рабочий прокси с паролем заменялся бы новой записью без пароля.
                let sameWithoutPassword = p.password.isEmpty && c.proxyAddressKey != nil && ProxyRecord.dedupeKey(p) == c.proxyAddressKey
                if typeDiffers || (!sameWithoutPassword && ProxyRecord.dedupeKey(p) != c.proxyKey) {
                    changes.append(FieldChange(kind: .proxy, before: c.proxyText.isEmpty ? noProxy : c.proxyText, after: "\(p.host):\(p.port)"))
                }
            } else if row.proxyLost, !c.closed {
                // В таблице сказано «прокси нужен, но его нет»: профиль, который сейчас ходит напрямую, закрывается.
                changes.append(FieldChange(kind: .proxy, before: noProxy, after: closedText))
            }
            if changes.isEmpty { out.same += 1 } else { out.updates.append(Update(profile: c.id, line: row.line, name: c.name, changes: changes, row: row)) }
        }
        return out
    }

    /// «Стало» для профиля, который обновление закрывает для сети.
    static var closedText: String { String(localized: "прокси не назначен — без прокси в сеть не выйдет") }

    /// Заметка профиля после обновления. Столбец «Заметка» заменяет её целиком; дописываемое («В заметку», лишние
    /// стартовые страницы) добавляется к прежнему тексту — и только один раз, повторная загрузка той же таблицы не множит строки.
    static func noteAfter(_ row: ProfileCsvImport.Row, current: String) -> String {
        guard row.noteAppends else { return row.note }
        let now = current.trimmingCharacters(in: .whitespacesAndNewlines)
        return now.contains(row.note) ? now : ProfileCsvImport.appendToNote(now, [row.note])
    }

    /// Заметка для предпросмотра: одна строка, не длиннее 40 знаков.
    static func brief(_ note: String) -> String {
        let one = note.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.count > 40 ? String(one.prefix(40)) + "…" : one
    }

    /// Профили Kaban для сверки.
    @MainActor
    static func currentProfiles() -> [Current] {
        let app = BrowserApp.shared
        let cache = ProfileListCache.shared
        let groups = cache.groupsByID, tagMap = cache.tagMap, numbers = cache.numbers
        let records = Dictionary(app.proxies.proxies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return app.profiles.profiles.filter { $0.state != .pendingDeletion }.map { p in
            var c = Current(id: p.id, name: p.name)
            c.group = p.groupID.flatMap { groups[$0]?.name } ?? ""
            c.tags = tagMap[p.id] ?? []
            c.status = p.status
            c.note = p.note
            c.closed = p.proxyOnly
            c.number = numbers[p.id]
            if let r = p.proxyID.flatMap({ records[$0] }) {
                c.proxyAddressKey = ProxyRecord.dedupeKey(host: r.host, port: r.port, username: r.username, password: "")
                c.proxyKey = app.proxies.dedupeKey(r)
                c.proxyType = r.proto
                c.proxyText = "\(r.host.split(separator: "@").last.map(String.init) ?? r.host):\(r.port)"
            }
            return c
        }
    }

    /// Применить: одной правкой с одним «Вернуть». Новые прокси добавляются в список (их «Вернуть» не убирает: они
    /// ничему не мешают). Возвращает профили, у которых что-то изменилось.
    @MainActor @discardableResult
    static func applyUpdates(_ plan: UpdatePlan, model: ProfilesModel) -> [UUID] {
        applyUpdatesChecked(plan, model: model).changed
    }

    /// То же и строки таблицы, чей новый прокси не сохранился (Связка ключей не приняла пароль). Остальные поля таких
    /// строк записаны; профиль, у которого прокси не было, при этом закрыт («только через прокси» без прокси): строка
    /// просила прокси, и напрямую он не пойдёт. Прежний прокси, если он был, остаётся. `proxyStore` подменяется в тестах.
    @MainActor
    static func applyUpdatesChecked(_ plan: UpdatePlan, model: ProfilesModel, proxyStore: ProxyStore? = nil) -> (changed: [UUID], proxyFailed: [Int]) {
        guard !plan.updates.isEmpty else { return ([], []) }
        let app = BrowserApp.shared, store = app.profiles, proxies = proxyStore ?? app.proxies
        let ids = plan.updates.map(\.profile)
        let fields = plan.fields
        let wanted = plan.updates.compactMap { $0.changes.contains { $0.kind == .proxy } ? $0.row.proxy : nil }
        var added: [UUID] = []
        if !wanted.isEmpty { added = proxies.addBatch(wanted).0.map(\.id) }
        let matcher = ProxyMatcher(proxies)
        // Запись, чей пароль не лёг в Связку ключей, ни одной строке не подойдёт и работать не будет — убираем её.
        let used = Set(wanted.compactMap { matcher.find($0)?.id })
        let orphans = added.filter { !used.contains($0) }
        if !orphans.isEmpty { proxies.delete(orphans) }
        var groupIDs = Dictionary(store.groups().map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { a, _ in a })
        var proxyMoved: [UUID] = []
        var knownTags = store.tags(), tagsTouched = false   // теги: список читается раз на таблицу, рассылка — одна в конце
        var proxyFailed: [Int] = []
        let changed = model.bulkEdit(ids, fields: fields, actionName: String(localized: "обновление из таблицы"),
                                     message: { String(localized: "Обновлено из таблицы — профилей: \($0)") }, toast: true) {
            // Одна запись в базу на всю таблицу, а не по одной на строку.
            model.beginBulk()
            defer { model.endBulk() }
            do {
                try store.dbHandle.transaction {
                    for u in plan.updates {
                        for c in u.changes {
                            switch c.kind {
                            case .group:
                                let key = u.row.group.lowercased()
                                if groupIDs[key] == nil { groupIDs[key] = store.addGroup(u.row.group).id }
                                store.setGroup([u.profile], groupIDs[key])
                            case .status: store.setStatus([u.profile], u.row.status)
                            case .tags:
                                // Ошибка базы уходит в общую транзакцию: «старые теги сняты, новые не добавлены» не останется.
                                try store.replaceTags(u.profile, u.row.tags, known: &knownTags)
                                tagsTouched = true
                            case .note: store.update(ids: [u.profile]) { $0.note = noteAfter(u.row, current: $0.note) }
                            case .proxy:
                                guard let p = u.row.proxy, let r = matcher.find(p) else {
                                    // Прокси в строке нет («прокси не назначен») или он не сохранился: напрямую профиль
                                    // не оставляем — закрываем. Прежний прокси, если был, остаётся.
                                    if u.row.proxy != nil { proxyFailed.append(u.line) }
                                    store.update(ids: [u.profile]) { prof in if prof.proxyID == nil { prof.netMode = .proxy } }
                                    proxyMoved.append(u.profile)
                                    continue
                                }
                                store.update(ids: [u.profile]) { prof in
                                    prof.proxyID = r.id
                                    FingerprintGenerator.autoFit(&prof, proxy: r)
                                }
                                proxyMoved.append(u.profile)
                            }
                        }
                    }
                    if tagsTouched { try store.dropUnusedTags() }
                }
                if tagsTouched { store.notifyChange() }
            } catch {
                proxyMoved = []
                proxyFailed = []
                store.reload()
                store.notifyChange()
            }
        }
        for id in proxyMoved where changed.contains(id) { app.reapplyProfile(id) }
        return (changed, proxyFailed)
    }

    /// Слова для строк, чей прокси не сохранился.
    static func proxyFailedText(_ lines: [Int]) -> String {
        String(localized: "Прокси не сохранился (Связка ключей недоступна): строки \(lineList(lines)). Профили без прокси закрыты: в сеть они не выйдут, пока вы не назначите прокси.")
    }

    /// Вопрос перед записью. Подменяется в тестах.
    @MainActor static var confirmUpdate: (_ profiles: Int) -> Bool = { n in
        let a = NSAlert()
        a.messageText = String(localized: "Обновить профили: \(n)?")
        a.informativeText = String(localized: "Группа, теги, этап, заметка и прокси поменяются так, как показано «было → стало». Это можно вернуть кнопкой «Вернуть» или ⌘Z.")
        a.addButton(withTitle: String(localized: "Обновить"))
        a.addButton(withTitle: String(localized: "Отмена"))
        return a.runModal() == .alertFirstButtonReturn
    }
}
