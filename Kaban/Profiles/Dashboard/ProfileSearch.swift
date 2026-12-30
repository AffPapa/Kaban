import Foundation

/// Поиск профилей по словам: профиль подходит, если подходит КАЖДОЕ слово запроса.
/// Ищем в названии, заметке, статусе, тегах, группе, аккаунтах (сайт и имя сохранённого входа), прокси (название,
/// хост, страна, город, IP) и по номеру профиля («#237» или «№237»). «@shop_brand» ищется как «shop_brand».
enum ProfileSearch {
    enum Term: Equatable {
        case text(String)
        /// «#237», «№237» — только номер профиля.
        case number(Int)
    }

    /// Текст для сравнения: строчными буквами, «ё» приравнена к «е» («елочные» находит «Ёлочные игрушки» и наоборот).
    /// Так приводятся и запрос, и всё, в чём ищем.
    static func fold(_ text: String) -> String {
        let low = text.lowercased()
        return low.contains("ё") ? low.replacingOccurrences(of: "ё", with: "е") : low
    }

    /// Слова запроса для простого поиска «каждое слово должно найтись» (таблица прокси).
    static func words(_ query: String) -> [String] { fold(query).split(whereSeparator: \.isWhitespace).map(String.init) }

    static func terms(_ query: String) -> [Term] {
        fold(query).split(whereSeparator: \.isWhitespace).compactMap { raw -> Term? in
            let w = String(raw)
            if let first = w.first, first == "#" || first == "№" {
                let digits = w.dropFirst()
                if let n = Int(digits), !digits.isEmpty { return .number(n) }
                return digits.isEmpty ? nil : .text(String(digits))
            }
            // «@shop_brand» — так называют аккаунт, а сохранён он без «@».
            if w.hasPrefix("@"), w.count > 1 { return .text(String(w.dropFirst())) }
            return .text(w)
        }
    }

    /// Всё, по чему ищем профиль (кроме прокси), одной строкой в нижнем регистре.
    /// `accounts` — сайты и имена сохранённых входов профиля (`ProfileAccounts.searchText`); паролей там нет.
    static func haystack(_ p: Profile, tags: [String], groupName: String, accounts: String = "") -> String {
        let parts = [p.name, p.note, p.status, ProfileStatusPreset.display(p.status), groupName] + tags + [accounts]
        return fold(parts.filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    static func proxyText(_ px: ProxyRecord) -> String {
        fold([px.label, px.host, "\(px.host):\(px.port)", px.lastCountry, px.lastCountryCode, px.lastCity, px.project, px.lastIP,
         stateWords(px.lastStatus)]
            .joined(separator: " "))
    }

    /// Слова состояния прокси, чтобы находилось «не отвечает» и «не проверен».
    static func stateWords(_ lastStatus: String) -> String {
        switch lastStatus {
        case "ok": String(localized: "Прокси работает")
        case "fail": String(localized: "Прокси не отвечает")
        default: String(localized: "Прокси ещё не проверен")
        }
    }

    static func matches(_ terms: [Term], haystack: String, proxyText: String, number: Int?) -> Bool {
        terms.allSatisfy { t in
            switch t {
            case .number(let n): return number == n
            case .text(let w):
                if let n = Int(w), number == n { return true }
                return haystack.contains(w) || proxyText.contains(w)
            }
        }
    }

    static func rowState(_ lastStatus: String?) -> ProfileRow.ProxyState {
        switch lastStatus {
        case nil: .none
        case "ok": .ok
        case "fail": .fail
        default: .unchecked
        }
    }
}

/// Фильтр таблицы профилей по нескольким условиям сразу. Условия складываются «и»: профиль виден, только если
/// подошёл по каждому заданному. Внутри одного условия значений может быть несколько — они складываются «или»
/// («Бан или Пауза»). Незаданное условие (пустой набор, nil) ничего не отсекает.
struct ProfileQuickFilter: Equatable {
    enum Proxy: String, CaseIterable, Identifiable {
        /// `lost` — профиль ходит только через прокси, а прокси у него нет (удалён или не назначен): напрямую не идёт.
        case has, noProxy, fail, unchecked, lost
        var id: String { rawValue }
        var title: String {
            switch self {
            case .has: String(localized: "Есть прокси")
            case .noProxy: String(localized: "Без прокси")
            case .fail: String(localized: "Прокси не отвечает")
            case .unchecked: String(localized: "Прокси не проверен")
            case .lost: String(localized: "Нет прокси — ждут назначения")
            }
        }

        /// `waits` — профилю нельзя напрямую (`Profile.proxyOnly`).
        func accepts(_ state: ProfileRow.ProxyState, waits: Bool = false) -> Bool {
            switch self {
            case .has: state != .none
            case .noProxy: state == .none
            case .fail: state == .fail
            case .unchecked: state == .unchecked
            case .lost: state == .none && waits
            }
        }
    }

    /// Условие «группа»: без группы или одна из групп.
    enum Group: Hashable {
        case ungrouped
        case id(UUID)
    }

    /// Названия этапов (`ProfileStages`), пустая строка — «без этапа»; пустой набор — любой.
    var statuses: Set<String> = []
    var proxies: Set<Proxy> = []
    var groups: Set<Group> = []
    /// Названия тегов: подходит профиль хотя бы с одним из них.
    var tags: Set<String> = []
    /// Страны прокси профиля: двухбуквенные коды («DE»), как их вернула проверка прокси.
    var countries: Set<String> = []
    /// «Не открывался N дней»: последний запуск — N суток назад или раньше; ни разу не открывался — тоже подходит.
    var idleDays: Int?
    /// true — есть сохранённые аккаунты («Пароли» профиля), false — нет ни одного.
    var hasAccounts: Bool?
    /// Только профили с непрочитанным в открытых вкладках.
    var unread = false
    /// Только профили, которые требуют внимания: жёлтый или красный светофор (`ProfileHealth`). То же условие, что
    /// у списка «Требует внимания», — с ним его можно сохранить в свой список вместе с другими условиями.
    var attention = false
    /// Только закреплённые («Все закреплённые» на «Главной»).
    var pinned = false

    init(status: String? = nil, proxy: Proxy? = nil, group: Group? = nil, tag: String? = nil, country: String? = nil,
         idleDays: Int? = nil, hasAccounts: Bool? = nil, unread: Bool = false, attention: Bool = false, pinned: Bool = false) {
        self.idleDays = idleDays
        self.hasAccounts = hasAccounts
        self.unread = unread
        self.attention = attention
        self.pinned = pinned
        self.status = status
        self.proxy = proxy
        self.group = group
        self.tag = tag
        self.country = country
    }

    // Одно значение условия: прочитать (при нескольких — первое по порядку) или поставить вместо всех прежних.
    var status: String? { get { orderedStatuses.first } set { statuses = Self.only(newValue) } }
    var proxy: Proxy? { get { orderedProxies.first } set { proxies = Self.only(newValue) } }
    var group: Group? { get { orderedGroups.first } set { groups = Self.only(newValue) } }
    var tag: String? { get { tags.min() } set { tags = Self.only(newValue) } }
    var country: String? { get { countries.min() } set { countries = Self.only(newValue) } }

    private static func only<T: Hashable>(_ v: T?) -> Set<T> { v.map { [$0] } ?? [] }

    // Порядок значений — для подписи и записи: он не зависит от того, в каком порядке их отмечали.
    var orderedStatuses: [String] {
        guard statuses.count > 1 else { return Array(statuses) }
        let book = ProfileStages.book
        // Как в меню этапов, за ними незнакомые по алфавиту, «без этапа» последним.
        func place(_ s: String) -> Int {
            s.isEmpty ? Int.max : book.stage(s).flatMap { x in book.list.firstIndex { $0.id == x.id } } ?? book.list.count
        }
        return statuses.map { (place($0), $0) }.sorted { $0 < $1 }.map(\.1)
    }

    /// Названия этапов условия для подписи: два названия одного этапа — одно слово.
    private var stageNames: [String] {
        var seen = Set<String>()
        return orderedStatuses.map { $0.isEmpty ? String(localized: "без этапа") : ProfileStages.display($0) }.filter { seen.insert($0).inserted }
    }

    // Этап в условии — его название, хоть бы и прежнее: списки, сохранённые до переименования, показывают тот же этап.
    func hasStage(_ title: String) -> Bool { statuses.contains { ProfileStages.same($0, title) } }
    mutating func setStage(_ title: String, _ on: Bool) {
        statuses = statuses.filter { !ProfileStages.same($0, title) }
        if on { statuses.insert(title) }
    }
    var orderedProxies: [Proxy] { Proxy.allCases.filter(proxies.contains) }
    var orderedGroups: [Group] {
        func key(_ g: Group) -> String { if case .id(let id) = g { return id.uuidString }; return "" }
        return groups.sorted { key($0) < key($1) }
    }

    var isActive: Bool { conditionCount > 0 }

    /// Сколько условий задано (несколько значений одного условия — одно условие).
    var conditionCount: Int {
        [!statuses.isEmpty, !proxies.isEmpty, !groups.isEmpty, !tags.isEmpty, !countries.isEmpty,
         idleDays != nil, hasAccounts != nil, unread, attention, pinned].filter { $0 }.count
    }

    /// Те же условия без «требует внимания»: таблица и счётчик списка считают светофор сами, по разу на профиль
    /// (у них уже есть запись прокси профиля), и это условие проверяют отдельно.
    var withoutAttention: ProfileQuickFilter {
        var f = self
        f.attention = false
        return f
    }

    /// Подходит ли профиль. Статус, прокси, группа и давность — по самому профилю; теги, страна, аккаунты и
    /// непрочитанное — из готовых справочников в памяти (`ProfileListCache`, `ProfileFilterData`, `UnreadCenter`),
    /// в базу и в сеть проверка не ходит. Без новых условий работа та же, что до них.
    /// `now` — текущее время для условия «не открывался N дней»: проход по всем профилям берёт его один раз.
    @MainActor
    func accepts(_ p: Profile, proxyState: ProfileRow.ProxyState, now: Date? = nil) -> Bool {
        if pinned, !p.pinned { return false }
        if !statuses.isEmpty, !acceptsStatus(p.status) { return false }
        if !proxies.isEmpty, !proxies.contains(where: { $0.accepts(proxyState, waits: p.proxyOnly) }) { return false }
        if !groups.isEmpty, !groups.contains(p.groupID.map { .id($0) } ?? .ungrouped) { return false }
        if let idleDays, let opened = p.lastOpenedAt, opened > (now ?? Date()).addingTimeInterval(-Double(idleDays) * 86_400) { return false }
        if !tags.isEmpty, ProfileListCache.shared.tagMap[p.id]?.contains(where: tags.contains) != true { return false }
        if !countries.isEmpty, !countries.contains(ProfileFilterData.shared.country(ofProxy: p.proxyID)) { return false }
        if let hasAccounts, (ProfileListCache.shared.accounts[p.id] != nil) != hasAccounts { return false }
        if unread, ProfileFilterData.shared.unreadCount(p.id) == 0 { return false }
        if attention, !ProfileHealthBook.shared.health(of: p.id).needsAttention { return false }
        return true
    }

    private func acceptsStatus(_ raw: String) -> Bool {
        let own = raw.trimmingCharacters(in: .whitespaces)
        if own.isEmpty { return statuses.contains("") }
        if statuses.contains(own) { return true }
        let book = ProfileStages.book
        guard let stage = book.stage(own) else { return statuses.contains { ProfileStageBook.norm($0) == ProfileStageBook.norm(own) } }
        return statuses.contains { book.stage($0)?.id == stage.id }
    }

    /// «Бан», «Бан или Пауза», «Бан, Пауза и ещё 2» — значения одного условия.
    static func anyOf(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2, 3: names.joined(separator: " " + String(localized: "или") + " ")
        default: String(localized: "\(names[0]), \(names[1]) и ещё \(names.count - 2)")
        }
    }

    @MainActor var groupTitle: String {
        let byID = ProfileListCache.shared.groupsByID
        return Self.anyOf(orderedGroups.map { g in
            switch g {
            case .ungrouped: String(localized: "без группы")
            case .id(let id): byID[id]?.name ?? String(localized: "группа удалена")
            }
        })
    }
    var tagTitle: String { Self.anyOf(tags.sorted()) }
    @MainActor var countryTitle: String { Self.anyOf(countries.sorted().map(ProfileFilterData.countryName)) }

    /// Подпись для полоски «Показано N из M» и для названия списка по умолчанию.
    @MainActor
    var title: String {
        var parts: [String] = []
        if !statuses.isEmpty {
            parts.append(Self.anyOf(stageNames))
        }
        if !proxies.isEmpty { parts.append(Self.anyOf(orderedProxies.map { $0.title.lowercased() })) }
        if !groups.isEmpty { parts.append(groupTitle) }
        if !tags.isEmpty { parts.append(tagTitle) }
        if !countries.isEmpty { parts.append(countryTitle) }
        if let idleDays { parts.append(String(localized: "не открывался \(Self.days(idleDays))")) }
        if let hasAccounts { parts.append(hasAccounts ? String(localized: "есть аккаунты") : String(localized: "нет аккаунтов")) }
        if unread { parts.append(String(localized: "есть непрочитанное")) }
        if attention { parts.append(String(localized: "требует внимания")) }
        if pinned { parts.append(String(localized: "закреплённые")) }
        return parts.joined(separator: ", ")
    }

    // MARK: Условие, которое больше не выполнить

    /// Условие осталось, а того, на что оно указывает, нет: группу удалили, тег сняли с последнего профиля.
    enum Lost: Equatable { case group, tag }

    /// Из-за чего фильтр не покажет никого никогда: все отмеченные группы удалены или всех отмеченных тегов больше нет.
    @MainActor var lost: Lost? {
        if !groups.isEmpty, aliveGroups.isEmpty { return .group }
        if !tags.isEmpty, aliveTags.isEmpty { return .tag }
        return nil
    }

    @MainActor private var aliveGroups: Set<Group> {
        let byID = ProfileListCache.shared.groupsByID
        return groups.filter { if case .id(let id) = $0 { byID[id] != nil } else { true } }
    }
    @MainActor private var aliveTags: Set<String> { tags.intersection(ProfileListCache.shared.tags.map(\.name)) }

    /// Тот же фильтр без удалённых групп и исчезнувших тегов.
    @MainActor var withoutLost: ProfileQuickFilter {
        var f = self
        f.groups = aliveGroups
        f.tags = aliveTags
        return f
    }

    /// Тег переименовали: в условии — новое название.
    mutating func renameTag(_ old: String, to new: String) {
        if tags.remove(old) != nil { tags.insert(new) }
    }

    /// Готовые сроки для «Не открывался»: 3 дня, неделя, две недели, месяц, три месяца.
    static let idleChoices = [3, 7, 14, 30, 90]

    /// «3 дня», «неделю», «2 недели», «месяц», «3 месяца»; свой срок — «N дн.».
    static func days(_ n: Int) -> String {
        switch n {
        case 3: String(localized: "3 дня")
        case 7: String(localized: "неделю")
        case 14: String(localized: "2 недели")
        case 30: String(localized: "месяц")
        case 90: String(localized: "3 месяца")
        default: String(localized: "дней: \(n)")
        }
    }
}
