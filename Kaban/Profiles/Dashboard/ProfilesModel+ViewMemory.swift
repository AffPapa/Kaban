import Foundation

/// Вид таблицы профилей в одном разделе пульта: сортировка и быстрый фильтр. Текст поиска в вид раздела не входит;
/// его помнит только свой список, сохранённый с галочкой «Сохранить также поисковый запрос».
struct ProfileViewState: Equatable {
    var sort: [KeyPathComparator<ProfileRow>] = []
    var filter = ProfileQuickFilter()
    /// Текст поиска своего списка; nil — список его не помнит (и у раздела его нет никогда).
    var query: String?
    /// Столбцы своего списка; nil — своих нет, список показывается с общими (у раздела их нет никогда).
    var columns: ProfileListColumns?

    var isDefault: Bool { sort.isEmpty && !filter.isActive }
}

/// Сортировка и фильтр запоминаются между запусками — отдельно для каждого раздела пульта (все, запущенные, архив,
/// группа, тег). Хранится в общих настройках программы (таблица `settings` базы; под тестами база в памяти,
/// настоящие настройки человека тесты не трогают). Вид «как с завода» не хранится вовсе — запись удаляется.
@MainActor
enum ProfileViewMemory {
    static let keyPrefix = "profiles.view."

    static func key(_ section: ProfilesModel.Section) -> String {
        switch section {
        case .all: keyPrefix + "all"
        case .running: keyPrefix + "running"
        case .archived: keyPrefix + "archived"
        case .group(let id): keyPrefix + "group." + id.uuidString
        case .tag(let name): keyPrefix + "tag." + name
        case .stage(let id): keyPrefix + "stage." + id.uuidString
        }
    }

    /// Сравнение текстовых столбцов — ровно то, которое создаёт сама таблица для столбца `value: \.name`
    /// (`String.StandardComparator`). Запись `.localizedStandard` без типа даёт `String.Comparator`: строки он ставит
    /// в том же порядке, но таблица не узнаёт в нём свой столбец — стрелки в заголовке нет, первый щелчок впустую.
    nonisolated static let text = String.StandardComparator.localizedStandard

    /// Столбцы с сортировкой: имя в записи и готовый порядок. Строки сравниваются так же, как это делает сама
    /// таблица (`text`), — тогда стрелка в заголовке столбца стоит на месте и после перезапуска.
    static func comparator(_ column: String, _ order: SortOrder) -> KeyPathComparator<ProfileRow>? {
        switch column {
        case "number": KeyPathComparator(\ProfileRow.number, order: order)
        case "name": KeyPathComparator(\ProfileRow.name, comparator: Self.text, order: order)
        case "accounts": KeyPathComparator(\ProfileRow.accounts, comparator: Self.text, order: order)
        case "proxy": KeyPathComparator(\ProfileRow.proxyName, comparator: Self.text, order: order)
        case "group": KeyPathComparator(\ProfileRow.groupName, comparator: Self.text, order: order)
        case "tags": KeyPathComparator(\ProfileRow.tagsText, comparator: Self.text, order: order)
        case "note": KeyPathComparator(\ProfileRow.note, comparator: Self.text, order: order)
        case "status": KeyPathComparator(\ProfileRow.status, comparator: Self.text, order: order)
        case "lastOpened": KeyPathComparator(\ProfileRow.lastOpened, order: order)
        default: nil
        }
    }

    static func column(_ keyPath: PartialKeyPath<ProfileRow>) -> String? {
        switch keyPath {
        case \ProfileRow.number: "number"
        case \ProfileRow.name: "name"
        case \ProfileRow.accounts: "accounts"
        case \ProfileRow.proxyName: "proxy"
        case \ProfileRow.groupName: "group"
        case \ProfileRow.tagsText: "tags"
        case \ProfileRow.note: "note"
        case \ProfileRow.status: "status"
        case \ProfileRow.lastOpened: "lastOpened"
        default: nil
        }
    }

    /// Запись вида: сортировка и условия фильтра. Та же запись лежит внутри своего списка (`ProfileSavedLists`).
    /// Новые условия — необязательные поля: запись прошлых версий читается как раньше.
    struct Stored: Codable, Equatable {
        /// «name» — по возрастанию, «-name» — по убыванию.
        var sort: [String] = []
        var status: String?
        var proxy: String?
        /// «none» — без группы, иначе номер группы.
        var group: String?
        var tag: String?
        var country: String?
        var idleDays: Int?
        var accounts: Bool?
        var unread: Bool?
        var attention: Bool?
        var pinned: Bool?
        /// Несколько значений одного условия («Бан или Пауза»). Пишутся, только когда их больше одного; в одиночном
        /// поле при этом лежит первое — прошлая версия программы прочитает хотя бы его.
        var statuses: [String]?
        var proxies: [String]?
        var groups: [String]?
        var tags: [String]?
        var countries: [String]?
        /// Текст поиска — только у своего списка с галочкой «Сохранить также поисковый запрос». Поля нет — список
        /// (в том числе записанный прошлой версией) текста не помнит.
        var query: String?
        /// Столбцы своего списка: состав, порядок, ширина. Поля нет — список показывается с общими столбцами.
        var columns: ProfileListColumns?

        @MainActor
        init(_ state: ProfileViewState) {
            query = state.query
            columns = state.columns
            sort = state.sort.compactMap { c in ProfileViewMemory.column(c.keyPath).map { c.order == .forward ? $0 : "-" + $0 } }
            let f = state.filter
            status = f.status
            proxy = f.proxy?.rawValue
            group = f.group.map(Self.text)
            tag = f.tag
            country = f.country
            idleDays = f.idleDays
            accounts = f.hasAccounts
            unread = f.unread ? true : nil
            attention = f.attention ? true : nil
            pinned = f.pinned ? true : nil
            statuses = Self.many(f.orderedStatuses)
            proxies = Self.many(f.orderedProxies.map(\.rawValue))
            groups = Self.many(f.orderedGroups.map(Self.text))
            tags = Self.many(f.tags.sorted())
            countries = Self.many(f.countries.sorted())
        }

        private static func many(_ values: [String]) -> [String]? { values.count > 1 ? values : nil }
        private static func text(_ g: ProfileQuickFilter.Group) -> String { if case .id(let id) = g { id.uuidString } else { "none" } }

        /// Тег переименовали: true — запись его упоминала и теперь держит новое название.
        mutating func renameTag(_ old: String, to new: String) -> Bool {
            var all = Set(tags ?? tag.map { [$0] } ?? [])
            guard all.remove(old) != nil else { return false }
            all.insert(new)
            tag = all.min()
            tags = Self.many(all.sorted())
            return true
        }

        /// Столбец, которого больше нет, и незнакомое значение условия пропускаются — остальное читается.
        @MainActor
        var state: ProfileViewState {
            let sort = sort.compactMap { s -> KeyPathComparator<ProfileRow>? in
                s.hasPrefix("-") ? ProfileViewMemory.comparator(String(s.dropFirst()), .reverse) : ProfileViewMemory.comparator(s, .forward)
            }
            var f = ProfileQuickFilter()
            f.statuses = Set(statuses ?? status.map { [$0] } ?? [])
            f.proxies = Set((proxies ?? proxy.map { [$0] } ?? []).compactMap(ProfileQuickFilter.Proxy.init(rawValue:)))
            f.groups = Set((groups ?? group.map { [$0] } ?? []).compactMap { $0 == "none" ? .ungrouped : UUID(uuidString: $0).map { .id($0) } })
            f.tags = Set(tags ?? tag.map { [$0] } ?? []).subtracting([""])
            f.countries = Set((countries ?? country.map { [$0] } ?? []).map { $0.uppercased() }).subtracting([""])
            f.idleDays = idleDays.flatMap { $0 > 0 ? $0 : nil }
            f.hasAccounts = accounts
            f.unread = unread ?? false
            f.attention = attention ?? false
            f.pinned = pinned ?? false
            return ProfileViewState(sort: sort, filter: f, query: ProfileSavedLists.cleanQuery(query), columns: columns)
        }
    }

    static func encode(_ state: ProfileViewState) -> String? {
        guard !state.isDefault else { return nil }
        return (try? JSONEncoder().encode(Stored(state))).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Запись, которую не удалось прочитать (или столбец, которого больше нет), — просто вид по умолчанию.
    static func decode(_ text: String?) -> ProfileViewState {
        guard let text, let stored = try? JSONDecoder().decode(Stored.self, from: Data(text.utf8)) else { return ProfileViewState() }
        return stored.state
    }

    static func load(_ section: ProfilesModel.Section) -> ProfileViewState {
        decode(BrowserApp.shared.database.setting(key(section)))
    }

    static func save(_ state: ProfileViewState, for section: ProfilesModel.Section) {
        BrowserApp.shared.database.setSetting(key(section), encode(state))
    }

    // MARK: Лишние записи

    /// Для какого состояния групп и тегов лишние записи уже убраны (чтобы не перебирать настройки на каждую правку профиля).
    private static var pruned: (store: ObjectIdentifier, lists: Int)?

    /// Группу удалили, тег переименовали или сняли с последнего профиля — запись вида такого раздела больше никому
    /// не нужна и убирается. Перебор настроек идёт, только когда список групп или тегов действительно менялся.
    static func prune() {
        let app = BrowserApp.shared
        let store = app.profiles
        let now = (store: ObjectIdentifier(store), lists: store.listsVersion)
        if let pruned, pruned == now { return }
        pruned = now
        let groupPrefix = keyPrefix + "group.", tagPrefix = keyPrefix + "tag."
        let keys = app.database.settingKeys(prefix: keyPrefix).filter { $0.hasPrefix(groupPrefix) || $0.hasPrefix(tagPrefix) }
        guard !keys.isEmpty else { return }
        let cache = ProfileListCache.shared
        let groups = Set(cache.groups.map { $0.id.uuidString })
        let tags = Set(cache.tags.map(\.name))
        for k in keys {
            let alive = k.hasPrefix(groupPrefix) ? groups.contains(String(k.dropFirst(groupPrefix.count))) : tags.contains(String(k.dropFirst(tagPrefix.count)))
            if !alive { app.database.setSetting(k, nil) }
        }
    }

    /// Запись вида раздела тега как она лежит в настройках (снимается до переименования тега: после него запись
    /// старого названия уже убрана как лишняя).
    static func tagRecord(_ name: String) -> String? { BrowserApp.shared.database.setting(key(.tag(name))) }

    /// Тег переименовали: вид раздела переезжает под новое название (если у нового своего вида ещё нет),
    /// под старым названием записи не остаётся.
    static func moveTagRecord(_ record: String?, from old: String, to new: String) {
        let db = BrowserApp.shared.database
        guard old != new else { return }
        if let record, db.setting(key(.tag(new))) == nil { db.setSetting(key(.tag(new)), record) }
        db.setSetting(key(.tag(old)), nil)
    }
}

extension ProfilesModel {
    /// Раздел сменился (или пульт только что создан): вернуть сортировку и фильтр, какими их оставили в этом разделе.
    /// Свой список — не раздел: смена раздела из него выходит (кроме случая, когда раздел меняет сам показ списка).
    func recallView() {
        if !applyingList, activeList != nil { activeList = nil }
        guard remembersView else { return }
        let state = ProfileViewMemory.load(section)
        recallingView = true
        defer { recallingView = false }
        if sortOrder != state.sort { sortOrder = state.sort }
        if quickFilter != state.filter { quickFilter = state.filter }
    }

    /// Человек (или программа, показывая новый профиль) сменил сортировку или фильтр — запомнить для этого раздела.
    /// Пока открыт свой список: сортировка запоминается в самом списке; условия поменяли руками — это уже не список,
    /// а обычный фильтр «Всех профилей» (сам список остаётся каким был).
    func rememberView() {
        // «Требует внимания» — как свой список: сортировку помнит сам (`ProfileAttention`), за «Всеми профилями» она не числится.
        guard !recallingView else { return }
        if ProfileAttention.active { ProfileAttention.shared.rememberSort(); return }
        if let id = activeList {
            if let list = ProfileSavedLists.list(id), list.filter == quickFilter {
                ProfileSavedLists.setSort(id, sortOrder)
                return
            }
            activeList = nil
        }
        guard remembersView else { return }
        // На «Главной» фильтр временный: за «Всеми профилями» остаётся их собственный.
        ProfileViewMemory.save(ProfileViewState(sort: sortOrder, filter: HomeTable.isOn ? HomeTable.allFilter : quickFilter), for: section)
    }

    /// Профили менялись: убрать записи вида разделов, которых больше нет (удалённая группа, исчезнувший тег).
    func pruneViewMemory() { ProfileViewMemory.prune() }
}

/// Запоминать ли сортировку простых таблиц (прокси, куки, пароли). Под XCTest выключено, пока тест сам не включит,
/// — как `ProfilesModel.remembersViewAtStart`: проверки не зависят от того, что оставила предыдущая.
@MainActor
enum TableSortMemory {
    static var atStart = NSClassFromString("XCTestCase") == nil
}

/// Сортировка простой таблицы пульта (прокси, куки, пароли): какие столбцы сортируются, как порядок записан
/// в настройках базы («name,-expires») и сам порядок строк. Только показ: данные таблицы не меняются.
@MainActor
struct TableSort<Row> {
    typealias Order = [KeyPathComparator<Row>]

    struct Column {
        /// Имя столбца в записи.
        let name: String
        let keyPath: PartialKeyPath<Row>
        /// Сравнение ровно того вида, который создаёт сама таблица для этого столбца, — тогда таблица узнаёт
        /// в нём свой столбец и стрелка в заголовке стоит и после перезапуска (см. `ProfileViewMemory.text`).
        let make: (SortOrder) -> KeyPathComparator<Row>
        /// Значения нет (не проверяли, не задано): такие строки стоят в конце и по возрастанию, и по убыванию —
        /// наверху всегда то, что есть с чем сравнивать.
        var isEmpty: ((Row) -> Bool)?

        static func text(_ name: String, _ keyPath: any KeyPath<Row, String> & Sendable, emptyLast: Bool = false) -> Column {
            Column(name: name, keyPath: keyPath, make: { KeyPathComparator(keyPath, comparator: ProfileViewMemory.text, order: $0) },
                   isEmpty: emptyLast ? { $0[keyPath: keyPath].isEmpty } : nil)
        }

        static func value<V: Comparable>(_ name: String, _ keyPath: any KeyPath<Row, V> & Sendable, isEmpty: ((Row) -> Bool)? = nil) -> Column {
            Column(name: name, keyPath: keyPath, make: { KeyPathComparator(keyPath, order: $0) }, isEmpty: isEmpty)
        }
    }

    /// Ключ в настройках базы.
    let settingKey: String
    let columns: [Column]

    func comparator(_ name: String, _ order: SortOrder) -> KeyPathComparator<Row>? { columns.first { $0.name == name }?.make(order) }

    /// «latency,-name»: столбцы по порядку ключей, минус — по убыванию. Пустая сортировка — записи нет.
    func encode(_ order: Order) -> String? {
        let parts = names(order).map { $0.ascending ? $0.name : "-" + $0.name }
        return parts.isEmpty ? nil : parts.joined(separator: ",")
    }

    /// Столбцы сортировки по порядку ключей.
    func names(_ order: Order) -> [(name: String, ascending: Bool)] {
        order.compactMap { c in columns.first { $0.keyPath == c.keyPath }.map { ($0.name, c.order == .forward) } }
    }

    /// Незнакомые имена столбцов пропускаются (запись другой версии не ломает остальное).
    func decode(_ text: String?) -> Order {
        (text ?? "").split(separator: ",").compactMap { part in
            part.hasPrefix("-") ? comparator(String(part.dropFirst()), .reverse) : comparator(String(part), .forward)
        }
    }

    func remember(_ order: Order) { BrowserApp.shared.database.setSetting(settingKey, encode(order)) }
    func recalled() -> Order { decode(BrowserApp.shared.database.setting(settingKey)) }

    /// Строки по ключам сортировки. Равные по всем ключам остаются в прежнем порядке. `special` — сравнение столбца,
    /// значение которого не лежит в самой строке (число профилей на прокси); nil — сравнивать как обычно.
    func sorted(_ all: [Row], by order: Order, special: ((KeyPathComparator<Row>, Row, Row) -> ComparisonResult?)? = nil) -> [Row] {
        guard !order.isEmpty, all.count > 1 else { return all }
        let keys = order.map { c in (comparator: c, isEmpty: columns.first { $0.keyPath == c.keyPath }?.isEmpty) }
        return all.enumerated().sorted { a, b in
            for key in keys {
                if let isEmpty = key.isEmpty {
                    let ea = isEmpty(a.element), eb = isEmpty(b.element)
                    if ea != eb { return eb }   // пустое — после непустого, куда бы ни смотрела стрелка
                    if ea { continue }
                }
                let r = special?(key.comparator, a.element, b.element) ?? key.comparator.compare(a.element, b.element)
                if r != .orderedSame { return r == .orderedAscending }
            }
            return a.offset < b.offset
        }.map(\.element)
    }
}
