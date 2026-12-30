import SwiftUI

/// Свой список профилей: набор условий фильтра под именем («Клиент X», «Проблемные», «Не открывались неделю»).
/// Открывается одним щелчком в боковом меню пульта. Профили в список не «кладутся» — он каждый раз собирается
/// заново из тех, кто подходит под условия.
struct ProfileSavedList: Identifiable, Equatable {
    var id = UUID()
    var name: String
    var filter: ProfileQuickFilter
    /// Сортировка, с которой список оставили в прошлый раз.
    var sort: [KeyPathComparator<ProfileRow>] = []
    /// Текст поиска, сохранённый галочкой «Сохранить также поисковый запрос»; nil — список текста не помнит.
    var query: String?
    /// Свои столбцы таблицы (состав, порядок, ширина); nil — список показывается с общими.
    var columns: ProfileListColumns?

    /// Условия словами, вместе с текстом поиска — подсказка строки в боковом меню.
    @MainActor var title: String {
        guard let query else { return filter.title }
        return String(localized: "\(filter.title) · поиск «\(query)»")
    }
}

/// Свои списки хранятся в общих настройках программы одной записью (как память вида разделов, без своей таблицы
/// в базе): под тестами база в памяти, настоящих настроек человека тесты не трогают.
@MainActor
enum ProfileSavedLists {
    static let key = "profiles.lists"
    static let maxNameLength = 60
    nonisolated static let maxQueryLength = 200

    /// Текст поиска для записи в список: без пробелов по краям, не длиннее `maxQueryLength`; пустой — nil.
    nonisolated static func cleanQuery(_ text: String?) -> String? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return String(t.prefix(maxQueryLength))
    }

    private struct Record: Codable {
        var id: String
        var name: String
        var view: ProfileViewMemory.Stored
    }

    /// Разобранная запись: пока строка в настройках та же, заново не разбирается (боковое меню читает списки
    /// на каждую перерисовку).
    private static var cache: (raw: String?, lists: [ProfileSavedList], unread: [Any])?

    static var all: [ProfileSavedList] {
        let raw = BrowserApp.shared.database.setting(key)
        if let cache, cache.raw == raw { return cache.lists }
        let (lists, unread) = read(raw)
        cache = (raw, lists, unread)
        return lists
    }

    static func list(_ id: UUID) -> ProfileSavedList? { all.first { $0.id == id } }

    /// Запись, которую не удалось прочитать, — списков нет; список без условий или без номера пропускается.
    static func decode(_ raw: String?) -> [ProfileSavedList] { read(raw).lists }

    /// Разбор по одному списку: испорченный или записанный другой версией программы не мешает остальным.
    /// `unread` — такие записи как есть: при каждой записи списков они кладутся обратно (`write`), пока человек
    /// сам их не удалит.
    static func read(_ raw: String?) -> (lists: [ProfileSavedList], unread: [Any]) {
        guard let raw, !raw.isEmpty else { return ([], []) }
        guard let items = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [Any] else { return ([], [raw]) }
        var lists: [ProfileSavedList] = [], unread: [Any] = []
        for item in items {
            if item is [String: Any], let data = try? JSONSerialization.data(withJSONObject: item),
               let r = try? JSONDecoder().decode(Record.self, from: data), let id = UUID(uuidString: r.id) {
                let state = r.view.state
                if state.filter.isActive {
                    lists.append(ProfileSavedList(id: id, name: r.name, filter: state.filter, sort: state.sort, query: state.query, columns: state.columns))
                    continue
                }
            }
            unread.append(item)
        }
        return (lists, unread)
    }

    /// Сколько сохранённых списков прочитать не удалось.
    static var unreadCount: Int {
        _ = all
        return cache?.unread.count ?? 0
    }

    /// Удалить непрочитанные записи — только по прямому действию человека.
    static func dropUnread() {
        let lists = all
        cache?.unread = []
        write(lists)
    }

    static func encode(_ lists: [ProfileSavedList], unread: [Any] = []) -> String? {
        guard !lists.isEmpty || !unread.isEmpty else { return nil }
        let records = lists.map { Record(id: $0.id.uuidString, name: $0.name, view: .init(ProfileViewState(sort: $0.sort, filter: $0.filter, query: $0.query, columns: $0.columns))) }
        guard let data = try? JSONEncoder().encode(records) else { return nil }
        guard !unread.isEmpty, let own = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
              let whole = try? JSONSerialization.data(withJSONObject: own + unread) else { return String(data: data, encoding: .utf8) }
        return String(data: whole, encoding: .utf8)
    }

    private static func write(_ lists: [ProfileSavedList]) {
        _ = all   // непрочитанные записи — из нынешней строки настроек
        BrowserApp.shared.database.setSetting(key, encode(lists, unread: cache?.unread ?? []))
        ControlCenter.model.tick += 1   // боковое меню: списки и их счётчики
    }

    private static func cleanName(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
    }

    @discardableResult
    static func add(name: String, filter: ProfileQuickFilter, sort: [KeyPathComparator<ProfileRow>] = [], query: String? = nil,
                    columns: ProfileListColumns? = nil) -> ProfileSavedList {
        var lists = all
        let clean = cleanName(name)
        let list = ProfileSavedList(name: clean.isEmpty ? defaultName(filter, existing: lists.map(\.name)) : clean, filter: filter, sort: sort,
                                    query: cleanQuery(query), columns: columns)
        lists.append(list)
        write(lists)
        return list
    }

    /// Пустое название — прежнее остаётся.
    static func rename(_ id: UUID, to name: String) {
        var lists = all
        let clean = cleanName(name)
        guard !clean.isEmpty, let i = lists.firstIndex(where: { $0.id == id }), lists[i].name != clean else { return }
        lists[i].name = clean
        write(lists)
    }

    static func setSort(_ id: UUID, _ sort: [KeyPathComparator<ProfileRow>]) {
        var lists = all
        guard let i = lists.firstIndex(where: { $0.id == id }), lists[i].sort != sort else { return }
        lists[i].sort = sort
        write(lists)
    }

    static func setFilter(_ id: UUID, _ filter: ProfileQuickFilter) {
        var lists = all
        guard filter.isActive, let i = lists.firstIndex(where: { $0.id == id }), lists[i].filter != filter else { return }
        lists[i].filter = filter
        write(lists)
    }

    /// Заменить условия и текст поиска списка одной записью: либо оба новые, либо оба прежние (раньше — две записи,
    /// и при отказе второй список открывался с новым фильтром и старым текстом). Ответ — что теперь лежит в базе.
    @discardableResult
    static func setConditions(_ id: UUID, filter: ProfileQuickFilter, query: String?) -> Bool {
        var lists = all
        let clean = cleanQuery(query)
        guard filter.isActive, let i = lists.firstIndex(where: { $0.id == id }) else { return false }
        if lists[i].filter != filter || lists[i].query != clean {
            lists[i].filter = filter
            lists[i].query = clean
            write(lists)
        }
        guard let now = list(id) else { return false }
        return now.filter == filter && now.query == clean
    }

    /// Записать в список его столбцы (nil — своих больше нет, список показывается с общими).
    static func setColumns(_ id: UUID, _ columns: ProfileListColumns?) {
        var lists = all
        guard let i = lists.firstIndex(where: { $0.id == id }), lists[i].columns != columns else { return }
        lists[i].columns = columns
        write(lists)
    }

    /// Записать в список текст поиска (nil или пустой — список текста больше не помнит).
    static func setQuery(_ id: UUID, _ query: String?) {
        var lists = all
        let clean = cleanQuery(query)
        guard let i = lists.firstIndex(where: { $0.id == id }), lists[i].query != clean else { return }
        lists[i].query = clean
        write(lists)
    }

    /// Убрать список; возвращает его и место в боковом меню — для «Вернуть».
    @discardableResult
    static func remove(_ id: UUID) -> (list: ProfileSavedList, index: Int)? {
        var lists = all
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return nil }
        let list = lists.remove(at: i)
        write(lists)
        return (list, i)
    }

    /// Вернуть удалённый список на прежнее место.
    static func insert(_ list: ProfileSavedList, at index: Int) {
        var lists = all
        guard !lists.contains(where: { $0.id == list.id }) else { return }
        lists.insert(list, at: min(max(index, 0), lists.count))
        write(lists)
    }

    /// Название по условиям («Забанен, прокси не отвечает»); такое уже есть — «… 2», «… 3».
    static func defaultName(_ filter: ProfileQuickFilter, existing: [String]) -> String {
        let title = filter.title
        var base = title.isEmpty ? String(localized: "Список") : title.prefix(1).uppercased() + title.dropFirst()
        base = String(base.prefix(maxNameLength - 4))
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    /// Сколько профилей (не в архиве) сейчас подходит под условия списка — счётчик в боковом меню.
    ///
    /// Боковое меню перерисовывается на любую смену профилей, прокси и окон и спрашивает число у каждого списка.
    /// Проход по всем профилям делается, только когда профили или прокси действительно менялись (или вышел срок —
    /// «не открывался N дней» и «давно не проверялся» наступают со временем); иначе отдаётся посчитанное.
    /// Списки с условиями «есть непрочитанное» и «есть аккаунты» считаются каждый раз: в этих версиях того нет.
    ///
    /// `withQuery` — учесть и сохранённый текст поиска (счётчик бокового меню: столько строк список покажет при
    /// открытии). Без него — сколько подходит под условия («Показано 3 из 40» над таблицей).
    static func count(_ list: ProfileSavedList, withQuery: Bool = false) -> Int {
        let app = BrowserApp.shared
        let book = ProfileHealthBook.shared
        let now = book.now()
        let terms = withQuery ? ProfileSearch.terms(list.query ?? "") : []
        guard !terms.isEmpty else { return countByConditions(list, app: app, book: book, now: now) }
        guard isSteady(list.filter) else { return matching(list, terms: terms, now: now).count }
        // С текстом поиска — проходом, как таблица; число держится, пока профили и прокси те же.
        // Текст поиска ищет и по логинам: память аккаунтов сначала освежается, её поколение входит в ключ.
        _ = ProfileListCache.shared.accounts
        let key = CountKey(profilesStore: ObjectIdentifier(app.profiles), profiles: app.profiles.version,
                           proxiesStore: ObjectIdentifier(app.proxies), proxies: app.proxies.version,
                           opened: app.profiles.openedMarks, accounts: ProfileListCache.shared.accountsEpoch &+ ProfileListCache.shared.accountReloads)
        if let c = queryCounts[list.id], c.key == key, c.filter == list.filter, c.query == list.query,
           now >= c.at, now.timeIntervalSince(c.at) < ProfileHealthBook.recountEvery { return c.count }
        let n = matching(list, terms: terms, now: now).count
        queryCounts[list.id] = (key, now, list.filter, list.query, n)
        return n
    }

    private static var queryCounts: [UUID: (key: CountKey, at: Date, filter: ProfileQuickFilter, query: String?, count: Int)] = [:]

    /// Профили списка (не в архиве) в порядке общего списка: условия и, если заданы слова, текст поиска — тем же
    /// сравнением, что у таблицы (`ProfilesModel+Rows`).
    private static func matching(_ list: ProfileSavedList, terms: [ProfileSearch.Term], now: Date? = nil) -> [UUID] {
        let app = BrowserApp.shared, data = ProfileFilterData.shared, cache = ProfileListCache.shared, book = ProfileHealthBook.shared
        let filter = list.filter.withoutAttention
        let numbers = terms.isEmpty ? [:] : cache.numbers
        let noProxy = terms.isEmpty ? "" : String(localized: "без прокси").lowercased()
        var proxyTexts: [UUID: String] = [:]
        var out: [UUID] = []
        for p in app.profiles.profiles where p.state == .active {
            guard filter.accepts(p, proxyState: data.proxyState(p.proxyID), now: now) else { continue }
            let px = app.proxies.proxy(p.proxyID)
            if list.filter.attention, !book.stored(p, proxy: px, now: now ?? book.now()).needsAttention { continue }
            if !terms.isEmpty {
                var ptext = noProxy
                if let px {
                    if let t = proxyTexts[px.id] { ptext = t } else { ptext = ProfileSearch.proxyText(px); proxyTexts[px.id] = ptext }
                }
                guard ProfileSearch.matches(terms, haystack: cache.haystack(p), proxyText: ptext, number: numbers[p.id]) else { continue }
            }
            out.append(p.id)
        }
        return out
    }

    /// Зависят ли условия только от версий профилей и прокси. Непрочитанное, аккаунты и «требует внимания» (в нём срок
    /// оплаты прокси) меняются и без них — такое число каждый раз считается заново.
    private static func isSteady(_ f: ProfileQuickFilter) -> Bool { !f.unread && f.hasAccounts == nil && !f.attention }

    private static func countByConditions(_ list: ProfileSavedList, app: BrowserApp, book: ProfileHealthBook, now: Date) -> Int {
        let steady = isSteady(list.filter)
        let key = CountKey(profilesStore: ObjectIdentifier(app.profiles), profiles: app.profiles.version,
                           proxiesStore: ObjectIdentifier(app.proxies), proxies: app.proxies.version,
                           opened: app.profiles.openedMarks)
        if let c = counts, c.key == key, now >= c.at, now.timeIntervalSince(c.at) < ProfileHealthBook.recountEvery {
            if steady, let hit = c.byList[list.id], hit.filter == list.filter { return hit.count }
        } else {
            counts = (key, now, [:])
        }
        let data = ProfileFilterData.shared
        let filter = list.filter.withoutAttention
        var n = 0
        for p in app.profiles.profiles where p.state == .active {
            guard filter.accepts(p, proxyState: data.proxyState(p.proxyID), now: now) else { continue }
            // Условие «требует внимания»: светофор из общей памяти — тот же, что у таблицы и счётчика бокового меню.
            if list.filter.attention, !book.stored(p, proxy: app.proxies.proxy(p.proxyID), now: now).needsAttention { continue }
            n += 1
        }
        countPasses += 1
        if steady { counts?.byList[list.id] = (list.filter, n) }
        return n
    }

    private struct CountKey: Equatable {
        var profilesStore: ObjectIdentifier
        var profiles: Int
        var proxiesStore: ObjectIdentifier
        var proxies: Int
        /// Отметки «открыт» (`ProfileStore.markOpened`) версию профилей не меняют, а условие «не открывался N дней» — меняют.
        var opened = 0
        /// Поколение памяти аккаунтов: смена логина меняет, что находит сохранённый текст поиска.
        var accounts = 0
    }
    /// Посчитанные числа списков для нынешнего состояния профилей и прокси.
    private static var counts: (key: CountKey, at: Date, byList: [UUID: (filter: ProfileQuickFilter, count: Int)])?
    /// Сколько раз число списка считалось проходом по профилям (для тестов).
    private(set) static var countPasses = 0

    /// Профили списка (не в архиве) в порядке общего списка — для «Открыть все и разложить».
    /// Список с сохранённым текстом поиска — только те, кого он покажет при открытии.
    static func profiles(in list: ProfileSavedList) -> [UUID] {
        let terms = ProfileSearch.terms(list.query ?? "")
        if !terms.isEmpty { return matching(list, terms: terms) }
        let data = ProfileFilterData.shared
        return BrowserApp.shared.profiles.profiles
            .filter { $0.state == .active && list.filter.accepts($0, proxyState: data.proxyState($0.proxyID)) }
            .map(\.id)
    }

    /// Тег переименовали: условие «тег» в списках получает новое название. Возвращает поправленные списки.
    @discardableResult
    static func tagRenamed(_ old: String, to new: String) -> [UUID] {
        let ids = all.filter { $0.filter.tags.contains(old) }.map(\.id)
        renameTag(old, to: new, inLists: ids)
        return ids
    }

    static func renameTag(_ old: String, to new: String, inLists ids: [UUID]) {
        guard !ids.isEmpty else { return }
        var lists = all
        for i in lists.indices where ids.contains(lists[i].id) { lists[i].filter.renameTag(old, to: new) }
        write(lists)
    }
}

@MainActor
extension ProfilesModel {
    /// Условия, которые сейчас действуют на таблицу: фильтр плюс группа или тег раздела.
    var currentConditions: ProfileQuickFilter {
        var f = quickFilter
        switch section {
        case .group(let g): if f.groups.isEmpty || f.groups.contains(.id(g)) { f.group = .id(g) }
        case .tag(let t): if f.tag == nil { f.tag = t }
        case .stage(let s): if f.status == nil { f.status = ProfileStages.book.stage(id: s)?.title }
        default: break
        }
        // Открыт список «Требует внимания»: его условие — тоже условие («Сохранить как список» его не теряет).
        if ProfileAttention.active { f.attention = true }
        return f
    }

    /// Раздел и фильтр спорят за одно поле (раздел «тег А» и фильтр «тег Б» — нужны оба сразу), а список хранит только
    /// «любой из»: сохранённый захватил бы лишние профили.
    private var sectionLost: Bool {
        let f = quickFilter
        switch section {
        case .group(let g): return !f.groups.isEmpty && !f.groups.contains(.id(g))
        case .tag(let t): return !f.tags.isEmpty && f.tags != [t]
        case .stage(let s): return !f.statuses.isEmpty && f.statuses != Set([ProfileStages.book.stage(id: s)?.title].compactMap { $0 })
        default: return false
        }
    }

    /// Можно ли сохранить то, что сейчас на экране, как список: есть хоть одно условие, и это не «Открытые»
    /// и не «Архив» (список собирается из всех профилей вне архива).
    var canSaveList: Bool {
        // В «Требует внимания» без других условий сохранять нечего: вышла бы копия самого списка.
        if ProfileAttention.active, !quickFilter.isActive { return false }
        if sectionLost { return false }
        switch section {
        case .running, .archived: return false
        default: return currentConditions.isActive
        }
    }

    /// «Сохранить как список»: текущие условия — под именем (по умолчанию — по самим условиям), список сразу открыт,
    /// а его название в боковом меню стоит на правке (как у новой группы). Текст поиска входит в список, только
    /// когда об этом попросили (`withQuery` — галочка «Сохранить также поисковый запрос»).
    @discardableResult
    func saveCurrentAsList(name: String? = nil, withQuery: Bool = false) -> ProfileSavedList? {
        guard canSaveList else { return nil }
        // Столбцы — те, что сейчас на таблице: у списка свой «стол» (состав, порядок, ширина).
        let list = ProfileSavedLists.add(name: name ?? "", filter: currentConditions, sort: sortOrder, query: withQuery ? query : nil,
                                         columns: ProfileColumnsMemory.current(self))
        showList(list.id)
        if name == nil { ControlCenter.model.renaming = .list(list.id) }
        return list
    }

    /// Открыть свой список: раздел «Все профили» с условиями и сортировкой списка. Запомненный вид самих
    /// «Всех профилей» при этом не трогается — он вернётся, когда из списка выйдут.
    func showList(_ id: UUID) {
        guard let list = ProfileSavedLists.list(id) else { return }
        PultHistory.shared.step { enterList(id, list) }
    }

    private func enterList(_ id: UUID, _ list: ProfileSavedList) {
        HomeTable.giveWay()
        applyingList = true
        defer { applyingList = false }
        query = list.query ?? ""   // текст поиска — только если список сохранён вместе с ним
        if section != .all { section = .all }
        recallingView = true
        sortOrder = list.sort
        quickFilter = list.filter
        recallingView = false
        activeList = id
    }

    /// Выйти из списка: «Все профили» со своим запомненным видом.
    func leaveList() {
        guard activeList != nil else { return }
        activeList = nil
        if remembersView {
            recallView()
        } else {
            recallingView = true
            sortOrder = []
            quickFilter = ProfileQuickFilter()
            recallingView = false
        }
    }

    func renameList(_ id: UUID, to name: String) { ProfileSavedLists.rename(id, to: name) }

    /// Галочка «Сохранить также поисковый запрос» у открытого списка: записать текст (nil — забыть) — с «Вернуть».
    func setListQuery(_ id: UUID, _ text: String?) {
        guard let old = ProfileSavedLists.list(id) else { return }
        let new = ProfileSavedLists.cleanQuery(text)
        guard new != old.query else { return }
        ProfileSavedLists.setQuery(id, new)
        tick += 1
        let message = new == nil ? String(localized: "Список «\(old.name)» больше не помнит поисковый запрос")
                                 : String(localized: "Список «\(old.name)» запомнил поисковый запрос")
        UndoCenter.offer(message, actionName: String(localized: "изменение списка")) { [weak self] in
            ProfileSavedLists.setQuery(id, old.query)
            self?.tick += 1
        }
    }

    /// Удалить список — сразу, с «Вернуть» (сами профили список не затрагивает).
    func deleteList(_ id: UUID) {
        guard let (list, index) = ProfileSavedLists.remove(id) else { return }
        if activeList == id { leaveList() }
        UndoCenter.offer(String(localized: "Список «\(list.name)» удалён"), actionName: String(localized: "удаление списка")) {
            ProfileSavedLists.insert(list, at: index)
        }
    }

    /// Записать в список условия, которые сейчас на экране (вместо прежних), — с «Вернуть».
    func updateList(_ id: UUID) {
        guard canSaveList, let old = ProfileSavedLists.list(id) else { return }
        let conditions = currentConditions
        // Список помнил текст поиска — запоминает и нынешний (пустой — значит, текста больше нет).
        let typed = old.query == nil ? nil : ProfileSavedLists.cleanQuery(query)
        guard conditions != old.filter || typed != old.query else { return }
        // База запись не приняла — список прежний: ни «заменены», ни «Вернуть».
        guard ProfileSavedLists.setConditions(id, filter: conditions, query: typed) else {
            Toast.showError(String(localized: "Не сохранилось — попробуйте ещё раз"), details: "", in: Toast.controlCenterWindow)
            return
        }
        showList(id)
        UndoCenter.offer(String(localized: "Условия списка «\(old.name)» заменены"), actionName: String(localized: "изменение списка")) { [weak self] in
            ProfileSavedLists.setConditions(id, filter: old.filter, query: old.query)
            if self?.activeList == id { self?.showList(id) }
        }
    }
}

/// Раздел «Списки» бокового меню пульта: свои списки со счётчиками; переименование — прямо в строке.
struct ProfileListsSidebarSection: View {
    @ObservedObject var model: ControlCenterModel
    let profiles: ProfilesModel
    @AppStorage("controlCenter.listsExpanded") private var expanded = true

    var body: some View {
        let _ = model.tick
        let lists = ProfileSavedLists.all
        let unread = ProfileSavedLists.unreadCount
        if !lists.isEmpty || unread > 0, SidebarLayout.current.shows(.lists, selected: model.pane == .profiles && profiles.activeList != nil) {
            Section(isExpanded: $expanded) {
                ForEach(lists) { l in
                    Label {
                        if model.renaming == .list(l.id) {
                            SidebarRenameField(initial: l.name) { profiles.renameList(l.id, to: $0) }
                        } else {
                            Text(verbatim: l.name).lineLimit(1)
                        }
                    } icon: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    .badge(ProfileSavedLists.count(l, withQuery: true))
                    .tag(ControlSidebarItem.list(l.id))
                    .help(Text(verbatim: l.title))
                    .contextMenu {
                        Button(WorkSetActions.openAllTitle) { WorkSet.openAndTile(ProfileSavedLists.profiles(in: l)) }
                        Button("Переименовать") { model.renaming = .list(l.id) }
                        Button("Записать сюда текущий фильтр") { profiles.updateList(l.id) }
                            .disabled(!profiles.canSaveList || profiles.activeList == l.id)
                        LaunchStartToggle(item: .list(l.id))
                        Divider()
                        Button("Удалить список") { profiles.deleteList(l.id) }
                    }
                }
                if unread > 0 {
                    Label("Не прочитано списков: \(unread)", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary).lineLimit(1)
                        .help("Списки записаны другой версией Kaban или испорчены. Они хранятся как есть; удалить — в меню по правой кнопке")
                        .contextMenu { Button("Удалить непрочитанные списки") { ProfileSavedLists.dropUnread() } }
                }
            } header: {
                SidebarSectionHeader(item: .lists, count: lists.count + unread, expanded: expanded).contextMenu { SidebarHideItems(item: .lists) }
            }
        }
    }
}
