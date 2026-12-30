// Строки таблицы профилей: сбор из базы и сортировка.
import AppKit
import SwiftUI

/// Строка таблицы профилей: всё, что нужно ячейкам и сортировке, посчитано заранее (без запросов в базу из ячеек).
struct ProfileRow: Identifiable, Equatable {
    enum ProxyState: Equatable { case none, ok, fail, unchecked }

    let profile: Profile
    let proxyName: String
    var proxyFlag: String
    var proxyState: ProxyState
    var proxyError: String
    let groupName: String
    let groupColor: ProfileColor?
    let tags: [String]
    /// Постоянный номер профиля (столбец «№», поиск «#237»).
    var number: Int = 0
    /// Столбец «Аккаунты»: первый сохранённый вход профиля («instagram.com · shop_brand»); пусто — входов нет.
    var accountFirst = ""
    /// Сколько у профиля ещё аккаунтов, кроме первого («+2»).
    var accountsMore = 0
    /// Все аккаунты столбиком — подсказка ячейки.
    var accountsHelp = ""
    /// Строка столбца целиком (для сортировки): «instagram.com · shop_brand +2».
    var accounts: String { accountsMore > 0 ? "\(accountFirst) +\(accountsMore)" : accountFirst }
    /// Светофор здоровья: прокси и устройство по уже известным итогам проверок (`ProfileHealth`).
    var health = ProfileHealth.ok

    var id: UUID { profile.id }
    var name: String { profile.name }
    var pinned: Bool { profile.pinned }
    /// Статус как показан в таблице (готовое значение — на языке интерфейса).
    var status: String { ProfileStatusPreset.display(profile.status) }
    /// Столбец «Теги» одной строкой и заметка — для сортировки.
    var tagsText: String { tags.joined(separator: ", ") }
    var note: String { profile.note }
    var lastOpened: Date { profile.lastOpenedAt ?? .distantPast }
}

extension ProfilesModel {
    // MARK: Строки таблицы

    /// Строки текущего раздела с поиском, фильтрами и сортировкой. Считаются заново только когда поменялись данные,
    /// поиск, раздел, фильтр или сортировка — ячейки и полоса действий берут готовое. В базу не ходит:
    /// группы, теги, номера и аккаунты — из `ProfileListCache`.
    var rows: [ProfileRow] {
        let store = BrowserApp.shared.profiles
        let open = section == .running ? openIDs : []
        let same = rowsVersion == store.version && open == rowsOpen
        // Готовые строки стареют и сами по себе: «прокси проверен давно», «не открывался неделю» зависят от часов,
        // а не от данных. Без этого боковое меню уже считало профиль проблемным, а таблица — ещё нет.
        let clock = ProfileHealthBook.shared.now()
        let aged = rowsProxies.map { clock < $0.at || clock.timeIntervalSince($0.at) >= ProfileHealthBook.recountEvery } ?? false
        if rowsDirty, rowsResultsOnly, same, patchRows() {
            rowsDirty = false
        } else if rowsDirty || !same || aged {
            let proxies = BrowserApp.shared.proxies
            rowsProxies = (ObjectIdentifier(proxies), proxies.version, ProfileHealthBook.shared.now())
            rowsByProxy = nil
            cachedRows = buildRows()
            rowsBuilt += 1
            cachedVisible = Set(cachedRows.map(\.id))
            selectedVisibleCache = nil
            rowsDirty = false
            rowsVersion = store.version
            rowsOpen = open
        }
        return cachedRows
    }

    /// id видимых строк (после поиска и фильтров).
    var visibleIDs: Set<UUID> { _ = rows; return cachedVisible }

    func invalidateRows() { rowsDirty = true; rowsResultsOnly = false }

    /// Пришёл итог проверки прокси. Строки, устаревшие по другой причине, так и ждут полного пересчёта.
    func proxyResultArrived() {
        if !rowsDirty { rowsDirty = true; rowsResultsOnly = true }
    }

    /// Итоги проверки прокси: поправить готовые строки только у профилей этих прокси — на 5000 профилей полный
    /// пересчёт стоит около 10 мс на перерисовку. false — нужен полный пересчёт: у прокси менялось не только
    /// состояние, либо от состояния зависит, какие строки показаны (поиск, отбор по прокси и стране, «Требует
    /// внимания») или в каком порядке (незнакомый столбец сортировки, сменилось имя прокси).
    private func patchRows() -> Bool {
        let proxies = BrowserApp.shared.proxies
        let book = ProfileHealthBook.shared
        let now = book.now()
        guard let built = rowsProxies, built.store == ObjectIdentifier(proxies), let checked = proxies.checkedOnly(since: built.version),
              now >= built.at, now.timeIntervalSince(built.at) < ProfileHealthBook.recountEvery,
              ProfileSearch.terms(query).isEmpty, quickFilter.proxies.isEmpty, quickFilter.countries.isEmpty, !quickFilter.attention,
              !(section == .all && ProfileAttention.shared.isOn),
              sortOrder.allSatisfy({ ProfileViewMemory.column($0.keyPath) != nil }) else { return false }
        if rowsByProxy == nil {
            var places: [UUID: [Int]] = [:]
            for (i, r) in cachedRows.enumerated() { if let x = r.profile.proxyID { places[x, default: []].append(i) } }
            rowsByProxy = places
        }
        var changed = false
        for x in checked {
            guard let places = rowsByProxy?[x], let px = proxies.proxy(x) else { continue }
            let flag = px.flag, state = ProfileSearch.rowState(px.lastStatus)
            for i in places {
                let old = cachedRows[i]
                guard old.proxyName == px.display else { return false }
                let health = book.stored(old.profile, proxy: px, now: now)
                if old.proxyFlag == flag, old.proxyState == state, old.proxyError == px.lastError, old.health == health { continue }
                cachedRows[i].proxyFlag = flag
                cachedRows[i].proxyState = state
                cachedRows[i].proxyError = px.lastError
                cachedRows[i].health = health
                changed = true
            }
        }
        rowsProxies?.version = proxies.version
        if changed { rowsBuilt += 1 }   // таблица по этому номеру узнаёт, что строки сменились
        rowsPatched += 1
        return true
    }

    private func buildRows() -> [ProfileRow] {
        let app = BrowserApp.shared
        let cache = ProfileListCache.shared
        let tagMap = cache.tagMap
        let groups = cache.groupsByID
        let numbers = cache.numbers
        let accounts = cache.accounts
        let pxByID = Dictionary(app.proxies.proxies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let terms = ProfileSearch.terms(query)
        var proxyTexts: [UUID: String] = [:]
        // Флаг страны собирается из букв кода: один раз на страну, а не на каждую строку (на 5000 строк — 2 мс).
        var flags: [String: String] = [:]
        // Перевод ищется один раз на пересчёт, а не на каждый профиль.
        let noProxyText = terms.isEmpty ? "" : String(localized: "без прокси").lowercased()
        let open = section == .running ? openIDs : []
        // Список «Требует внимания» (`ProfileAttention`) — поверх «Всех профилей»: только жёлтые и красные.
        // То же условие бывает в фильтре и в своём списке (`ProfileQuickFilter.attention`) — светофор считается один раз.
        let attention = (section == .all && ProfileAttention.shared.isOn) || quickFilter.attention
        let filter = quickFilter.withoutAttention
        let book = ProfileHealthBook.shared
        let now = book.now()
        var list: [ProfileRow] = []
        for p in app.profiles.profiles {
            switch section {
            case .archived: guard p.state == .archived else { continue }
            case .running: guard p.state == .active, open.contains(p.id) else { continue }
            case .group(let g): guard p.state == .active, p.groupID == g else { continue }
            case .tag(let t): guard p.state == .active, tagMap[p.id]?.contains(t) == true else { continue }
            case .stage(let s): guard p.state == .active, app.profiles.stageBook.stage(p.status)?.id == s else { continue }
            case .all: guard p.state == .active else { continue }
            }
            let px = p.proxyID.flatMap { pxByID[$0] }
            let state = ProfileSearch.rowState(px?.lastStatus)
            guard filter.accepts(p, proxyState: state, now: now) else { continue }
            // Светофор — из общей памяти (`ProfileHealthBook.stored`): счётчик «Требует внимания» в боковом меню
            // берёт то же самое и правила второй раз не считает.
            var health: ProfileHealth?
            if attention {
                let h = book.stored(p, proxy: px, now: now)
                guard h.needsAttention else { continue }
                health = h
            }
            if !terms.isEmpty {
                var ptext = noProxyText
                if let px {
                    if let t = proxyTexts[px.id] { ptext = t } else { ptext = ProfileSearch.proxyText(px); proxyTexts[px.id] = ptext }
                }
                guard ProfileSearch.matches(terms, haystack: cache.haystack(p), proxyText: ptext, number: numbers[p.id]) else { continue }
            }
            let g = p.groupID.flatMap { groups[$0] }
            var flag = ""
            if let px {
                if let f = flags[px.lastCountryCode] { flag = f } else { flag = px.flag; flags[px.lastCountryCode] = flag }
            }
            var row = ProfileRow(profile: p, proxyName: px?.display ?? "", proxyFlag: flag, proxyState: state,
                                 proxyError: px?.lastError ?? "", groupName: g?.name ?? "", groupColor: g?.color,
                                 tags: tagMap[p.id] ?? [], number: numbers[p.id] ?? 0)
            if let a = accounts[p.id] { row.accountFirst = a.first; row.accountsMore = a.more; row.accountsHelp = a.help }
            row.health = health ?? book.stored(p, proxy: px, now: now)
            list.append(row)
        }
        if !sortOrder.isEmpty {
            // Ключи считаются один раз (`ProfileRowSort`); незнакомый столбец — прежним способом.
            if let sorted = ProfileRowSort.sorted(list, by: sortOrder) { list = sorted } else { list.sort(using: sortOrder) }
        } else if attention {
            // Сначала красные: то, что не сможет работать, чинят первым. Внутри цвета порядок прежний.
            list = list.filter { $0.health.level == .bad } + list.filter { $0.health.level != .bad }
        }
        return ProfileRowSort.pinnedFirst(list)
    }

    /// Включён поиск или фильтр — над таблицей «Показано N из M». Группа, тег, этап и свой список — это место, а не
    /// отбор: их имя стоит в заголовке окна, а условия своего списка фильтром не считаются.
    var isFiltered: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty || (quickFilter.isActive && activeList == nil)
    }

    /// Сколько профилей в разделе без поиска и фильтра (для «Показано N из M»).
    var unfilteredCount: Int {
        let s = BrowserApp.shared.profiles
        if let list = activeList.flatMap(ProfileSavedLists.list) { return ProfileSavedLists.count(list) }
        func counts() -> SidebarCounts { .current(s, running: openIDs, tagMap: ProfileListCache.shared.tagMap) }
        switch section {
        case .group(let g): return counts().byGroup[g] ?? 0
        case .tag(let t): return counts().byTag[t] ?? 0
        case .stage(let id): return counts().byStage[id] ?? 0
        case .archived: return s.archived.count
        case .running: let open = openIDs; return s.active.filter { open.contains($0.id) }.count
        case .all where ProfileAttention.shared.isOn: return ProfileHealthBook.shared.attentionCount
        default: return s.activeCount
        }
    }

    /// «Сбросить» над таблицей: убрать поиск и фильтр, раздел (группа, список…) остаётся.
    func clearFilter() {
        query = ""
        if activeList == nil { quickFilter = ProfileQuickFilter() }
    }

    /// Имя того, что показывает таблица, — заголовок окна, как у папки в Finder. nil — просто «Профили».
    var placeTitle: String? {
        if ProfileAttention.active { return SidebarLayout.Item.attention.title }
        if let list = activeList.flatMap(ProfileSavedLists.list) { return list.name }
        switch section {
        case .all: return nil
        case .running: return SidebarLayout.Item.running.title
        case .archived: return SidebarLayout.Item.archive.title
        case .group(let id): return ProfileListCache.shared.groups.first { $0.id == id }?.name
        case .tag(let name): return name
        case .stage(let id): return BrowserApp.shared.profiles.stageBook.stage(id: id)?.title
        }
    }

    /// Убрать поиск и фильтры и вернуться ко всем профилям (архив остаётся архивом).
    func resetFilter() {
        query = ""
        quickFilter = ProfileQuickFilter()
        ProfileAttention.shared.leave()   // список «Требует внимания» — тоже сужение
        switch section { case .group, .tag, .stage: section = .all; default: break }
        quickFilter = ProfileQuickFilter()   // у «Всех профилей» мог быть свой запомненный фильтр — он тоже сброшен
    }

    /// Выделение для таблицы: только видимые строки. Профиль, скрытый поиском, остаётся выделенным в модели
    /// (его карточка не пропадает), но таблица не держит выделение, которого нет среди её строк.
    var tableSelection: Set<UUID> {
        get {
            let visible = visibleIDs
            return selection.filter { visible.contains($0) }
        }
        set {
            guard newValue != tableSelection else { return }
            selection = newValue
        }
    }

    /// Профили, у которых сейчас есть окна.
    var openIDs: Set<UUID> { Set(BrowserApp.shared.windows.controllers.compactMap { $0.ref.profileID }) }
    func isOpen(_ id: UUID) -> Bool { BrowserApp.shared.windows.controllers.contains { $0.ref.profileID == id } }
    /// Сколько окон у каждого открытого профиля.
    var windowCounts: [UUID: Int] {
        BrowserApp.shared.windows.controllers.reduce(into: [:]) { acc, wc in if let id = wc.ref.profileID { acc[id, default: 0] += 1 } }
    }

    var selected: [UUID] { Array(selection) }

    /// Выделенные профили, которые видны в текущем разделе, в порядке строк таблицы (для массовых действий).
    var selectedVisible: [UUID] {
        let rows = rows   // сначала строки: если они устарели, пересчёт сбросит и готовый список
        if let ready = selectedVisibleCache { return ready }
        let ids = selection.isEmpty ? [] : rows.compactMap { selection.contains($0.id) ? $0.id : nil }
        selectedVisibleCache = ids
        return ids
    }

    /// Профиль карточки: ровно один выделенный.
    var inspected: Profile? {
        guard selection.count == 1, let id = selection.first, let p = BrowserApp.shared.profiles.profile(id), p.state != .pendingDeletion else { return nil }
        return p
    }

    /// Выделить профиль и показать его карточку.
    func focus(_ id: UUID) {
        guard let p = BrowserApp.shared.profiles.profile(id) else { return }
        selection = [id]
        guard selection == [id] else { return }   // пользователь выбрал «Отмена» в вопросе о правках
        if p.state == .archived { section = .archived }
        else if !visibleIDs.contains(id) { query = ""; section = .all }
        // Раздел мог вернуть свой запомненный фильтр, и он прячет профиль — показать важнее.
        if !visibleIDs.contains(id) { query = ""; quickFilter = ProfileQuickFilter() }
        inspectorShown = true
    }

    /// Показать только что созданные профили и выделить их: если поиск, быстрый фильтр, группа или тег
    /// прячут хоть один — сбросить их (раздел «Открытые» и «Архив» — тоже на «Все»).
    func reveal(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        if section == .running || section == .archived { section = .all }
        let visible = visibleIDs
        if !ids.allSatisfy(visible.contains) { resetFilter() }
        selection = Set(ids)
    }

    /// Двойной щелчок по строке: в архиве — карточка, иначе — окно профиля.
    func primaryAction(_ ids: [UUID]) {
        if section == .archived {
            if let id = ids.first { focus(id) }
        } else {
            openAsking(ids)   // Ввод при большом выделении — тоже с вопросом
        }
    }

    /// Группа, выбранная в боковом меню (для быстрого создания).
    var currentGroup: UUID? { if case .group(let g) = section { return g }; return nil }
}

/// Сортировка строк таблицы профилей по ключам, посчитанным один раз.
///
/// `list.sort(using:)` на каждое сравнение заново достаёт значение по пути к полю — на 5000 профилей до 0,8 с.
/// Поэтому на каждый столбец сортировки строится числовой ключ:
/// - число и дата — само значение;
/// - текст — место значения среди разных значений столбца. Разные значения упорядочиваются сравнением строк
///   `localizedStandardCompare` — тот же порядок, что у сравнивателя таблицы, но в 8–9 раз быстрее, и сравниваются
///   только разные значения (у группы — единицы), а не все строки. Совпадение со сравнивателем таблицы сверяется
///   на выборке соседних значений; не совпало — сортировка идёт прежним способом.
/// Пустые значения (нет прокси, группы, статуса, аккаунтов, ни разу не открыт) стоят в конце при любом направлении.
/// Равные строки остаются в прежнем порядке.
enum ProfileRowSort {
    private struct Level {
        var key: [Double]
        var empty: [Bool]
        var forward: Bool
    }

    /// Сколько соседних пар значений сверяется со сравнивателем таблицы.
    static let checkedPairs = 64

    /// Строки по порядку `order`. nil — в порядке есть незнакомый столбец или сравниватель (сортировать прежним способом).
    static func sorted(_ rows: [ProfileRow], by order: [KeyPathComparator<ProfileRow>]) -> [ProfileRow]? {
        var levels: [Level] = []
        for c in order {
            guard let l = level(rows, c) else { return nil }
            levels.append(l)
        }
        guard rows.count > 1 else { return rows }
        var index = Array(rows.indices)
        if levels.count == 1 {
            let l = levels[0]
            let key = l.key, empty = l.empty, forward = l.forward
            index.sort { a, b in
                let ea = empty[a], eb = empty[b]
                if ea != eb { return eb }   // пустое — после непустого при любом направлении
                if !ea {
                    let ka = key[a], kb = key[b]
                    if ka != kb { return forward ? ka < kb : ka > kb }
                }
                return a < b   // равные — в прежнем порядке
            }
        } else {
            index.sort { a, b in
                for l in levels {
                    let ea = l.empty[a], eb = l.empty[b]
                    if ea != eb { return eb }
                    if ea { continue }
                    let ka = l.key[a], kb = l.key[b]
                    if ka != kb { return l.forward ? ka < kb : ka > kb }
                }
                return a < b
            }
        }
        return index.map { rows[$0] }
    }

    /// Закреплённые — вперёд, порядок внутри обеих частей прежний.
    static func pinnedFirst(_ rows: [ProfileRow]) -> [ProfileRow] {
        guard rows.contains(where: \.pinned) else { return rows }
        var head: [ProfileRow] = [], tail: [ProfileRow] = []
        tail.reserveCapacity(rows.count)
        for r in rows { if r.pinned { head.append(r) } else { tail.append(r) } }
        return head + tail
    }

    private static func level(_ rows: [ProfileRow], _ c: KeyPathComparator<ProfileRow>) -> Level? {
        let forward = c.order == .forward
        let path = c.keyPath
        if path == \ProfileRow.number {
            return Level(key: rows.map { Double($0.number) }, empty: [Bool](repeating: false, count: rows.count), forward: forward)
        }
        if path == \ProfileRow.lastOpened {
            let never = Date.distantPast
            return Level(key: rows.map { $0.lastOpened.timeIntervalSinceReferenceDate }, empty: rows.map { $0.lastOpened == never }, forward: forward)
        }
        // Текст. `stored` — что лежит в строке, `shown` — что показано в столбце и по чему идёт порядок.
        // У статуса это разное: показанное название (с переводом) считается один раз на каждую разную запись.
        let stored: (ProfileRow) -> String
        var shown: (String) -> String = { $0 }
        if path == \ProfileRow.name { stored = { $0.profile.name } }
        else if path == \ProfileRow.proxyName { stored = { $0.proxyName } }
        else if path == \ProfileRow.groupName { stored = { $0.groupName } }
        else if path == \ProfileRow.tagsText { stored = { $0.tagsText } }
        else if path == \ProfileRow.note { stored = { $0.profile.note } }
        else if path == \ProfileRow.accounts { stored = { $0.accounts } }
        else if path == \ProfileRow.status { stored = { $0.profile.status }; shown = { ProfileStatusPreset.display($0) } }
        else { return nil }

        // Разные значения — в порядке первого появления (уже упорядоченный столбец упорядочивается за один проход).
        var slot: [String: Int] = [:]   // значение → его номер среди разных
        var texts: [String] = []        // показанный текст разного значения
        var firstRow: [Int] = []        // первая строка с этим значением
        var slots: [Int] = []
        slots.reserveCapacity(rows.count)
        for (i, r) in rows.enumerated() {
            let v = stored(r)
            if let k = slot[v] { slots.append(k); continue }
            slot[v] = texts.count
            slots.append(texts.count)
            texts.append(shown(v))
            firstRow.append(i)
        }
        let order = texts.indices.sorted { texts[$0].localizedStandardCompare(texts[$1]) == .orderedAscending }
        // Место значения; значения, которые сравнение считает равными, получают одно место.
        var rank = [Double](repeating: 0, count: texts.count)
        var n = 0.0
        for (k, d) in order.enumerated() {
            if k > 0, texts[order[k - 1]].localizedStandardCompare(texts[d]) != .orderedSame { n += 1 }
            rank[d] = n
        }
        // Сверка со сравнивателем таблицы на выборке соседних значений: порядок должен быть тем же.
        if order.count > 1 {
            var asc = c
            asc.order = .forward
            let step = max(1, (order.count - 1) / checkedPairs)
            var k = 1
            while k < order.count {
                let a = order[k - 1], b = order[k]
                let expected: ComparisonResult = rank[a] == rank[b] ? .orderedSame : .orderedAscending
                if asc.compare(rows[firstRow[a]], rows[firstRow[b]]) != expected { return nil }
                k += step
            }
        }
        let blank = texts.map { $0.isEmpty || $0.allSatisfy(\.isWhitespace) }
        return Level(key: slots.map { rank[$0] }, empty: slots.map { blank[$0] }, forward: forward)
    }
}
