// Данные «Главной»: какие блоки показывать, их порядок и содержимое.
import Foundation

/// Блоки «Главной» сверху вниз. Порядок и видимость меняет человек («Настроить» наверху страницы).
///
/// У «Главной» два вида. Обычный (`HomeView`) — страница блоков по образцу Kaban Desk: «Профили», «Дела», «Документы»,
/// «Таблицы», «Почта», «Новое», «Давно не открывали». Вид с таблицей (`HomeTable`, включается в «Настроить») — полоса
/// плиток над таблицей всех профилей: там «Закреплённые», «Открыты сейчас» и «Недавние» — отдельные наборы.
enum HomeBlock: String, CaseIterable, Codable, Identifiable {
    /// Страница блоков — «Профили»: закреплённые, открытые и недавние одной сеткой. Над таблицей — «Закреплённые».
    case pinned
    case tasks
    /// Последние документы и таблицы раздела «Документы», письма раздела «Почта» — только на странице блоков.
    case docs, sheets
    /// Последние общие заметки раздела «Заметки» (`NotesHome.recent`).
    case notes
    case mail
    case news, open, recent
    /// «Давно не открывали»: сколько профилей не запускали 7 и 30 дней (`HomeIdle`). При малом числе профилей блока нет.
    case stale
    var id: String { rawValue }

    /// Название над таблицей. `quiet` — профилей мало.
    func title(quiet: Bool) -> String {
        switch self {
        case .pinned: quiet ? String(localized: "Профили") : String(localized: "Закреплённые")
        case .tasks: String(localized: "Дела")
        case .docs: String(localized: "Документы")
        case .sheets: String(localized: "Таблицы")
        case .notes: String(localized: "Заметки")
        case .mail: String(localized: "Почта")
        case .news: String(localized: "Новое")
        case .open: String(localized: "Открыты сейчас")
        case .recent: String(localized: "Недавние")
        case .stale: String(localized: "Давно не открывали")
        }
    }

    /// Название на странице блоков и в «Настроить». `table` — вид с таблицей.
    func title(quiet: Bool, table: Bool) -> String { title(quiet: quiet || !table) }

    /// Значок блока в заголовке — те же, что у разделов в левом меню.
    var symbol: String {
        switch self {
        case .pinned: "person.2.fill"
        case .tasks: "checklist"
        case .docs: "doc.text.fill"
        case .sheets: "tablecells.fill"
        case .notes: "note.text"
        case .mail: "envelope.fill"
        case .news: "tray.and.arrow.down.fill"
        case .open: "macwindow"
        case .recent: "clock"
        case .stale: "clock.arrow.circlepath"
        }
    }

    /// Какие блоки бывают над таблицей: при малом числе профилей «Открыты сейчас» и «Недавние» уже внутри «Профилей».
    static func used(quiet: Bool) -> [HomeBlock] { quiet ? [.pinned, .tasks, .news] : [.pinned, .tasks, .news, .open, .recent, .stale] }   // `.stale` — только не «тихий» пульт (`PultScale.showsIdle`)

    /// Блоки страницы без таблицы: открытые и недавние стоят в «Профилях», «Давно не открывали» — только от девяти профилей.
    static func page(quiet: Bool) -> [HomeBlock] { [.pinned, .tasks, .docs, .sheets, .notes, .mail, .news] + (quiet ? [] : [.stale]) }

    static func used(quiet: Bool, table: Bool) -> [HomeBlock] { table ? used(quiet: quiet) : page(quiet: quiet) }

    /// Сколько карточек или строк в блоке: обычное число и пределы для «Настроить». nil — у блока счёта нет.
    var limit: (usual: Int, range: ClosedRange<Int>)? {
        switch self {
        case .pinned: (8, 2...24)
        case .tasks: (5, 1...10)
        case .docs, .sheets: (3, 1...12)
        case .notes: (3, 1...12)
        case .mail, .news: (3, 1...8)
        case .open, .recent, .stale: nil
        }
    }
}

/// Вид блока страницы: у каждого блока свой, выбирается в заголовке блока («…») и в «Настроить».
enum HomeLook: String, CaseIterable, Identifiable {
    case cards, preview, list, table, summary, folded
    var id: String { rawValue }

    /// Название в меню. «Список» у дел и нового — «Строки», у почты — «Список писем».
    func title(_ b: HomeBlock) -> String {
        switch self {
        case .cards: String(localized: "Карточки")
        case .preview: String(localized: "Карточки с предпросмотром")
        case .list: b == .mail ? String(localized: "Список писем") : [.tasks, .news, .stale].contains(b) ? String(localized: "Строки") : String(localized: "Список")
        case .table: String(localized: "Таблица")
        case .summary: String(localized: "Сводка по ящикам")
        case .folded: String(localized: "Одной строкой")
        }
    }
    var symbol: String {
        switch self {
        case .cards: "square.grid.2x2"
        case .preview: "rectangle.grid.2x2"
        case .list: "list.bullet"
        case .table: "tablecells"
        case .summary: "tray.2"
        case .folded: "minus"
        }
    }
}

extension HomeBlock {
    /// Какие виды бывают у блока; первый — обычный.
    var looks: [HomeLook] {
        switch self {
        case .pinned: [.table, .cards, .list]   // обычно — таблица (H4); карточки и список — в «…» блока и в «Настроить»
        case .docs, .sheets: [.cards, .preview, .list]
        case .notes: [.cards, .list]
        case .mail: [.list, .summary]
        case .tasks, .news: [.list, .folded]
        case .stale: [.folded, .list]   // обычно — одной строкой: два числа целого блока не стоят
        case .open, .recent: []
        }
    }

    /// «Открыть» у блока: его раздел.
    @MainActor func openSection() {
        switch self {
        case .pinned, .open, .recent: ControlCenter.model.sidebarSelection = .profiles(.all)
        case .tasks: ControlCenter.model.showReminders()
        case .docs: HomeFiles.show(.docs)
        case .sheets: HomeFiles.show(.sheets)
        case .notes: ControlCenter.show(.notes)
        case .mail: ControlCenter.show(.mail)
        case .news: ControlCenter.show(.inbox)
        case .stale: HomeIdle.open(days: 7)
        }
    }
}

/// Готовые наборы «Главной» — одним нажатием в «Настроить».
enum HomePreset: String, CaseIterable, Identifiable {
    /// Страница карточек, как у образца Kaban Desk, — обычный вид.
    case desk
    /// Таблица профилей блоком (она и так обычный вид), документы, таблицы и заметки списками по два в ряд.
    case workbench
    /// Только таблица всех профилей с полосой плиток над ней (прежняя «Главная» с таблицей).
    case profiles
    var id: String { rawValue }

    /// Короткое название для переключателя в «Настроить».
    var short: String {
        switch self {
        case .desk: String(localized: "Как в Desk")
        case .workbench: String(localized: "Рабочий стол")
        case .profiles: String(localized: "Только профили")
        }
    }

    var layout: HomeLayout {
        switch self {
        case .desk:
            var l = HomeLayout()   // профили карточками: обычная страница с H4 — с таблицей
            l.setLook(.pinned, .cards)
            return l
        case .profiles: return HomeLayout(table: true)
        case .workbench:
            var l = HomeLayout(order: [HomeBlock.pinned, .docs, .sheets, .notes, .mail, .tasks, .news, .stale, .open, .recent].map(\.rawValue))
            for b in [HomeBlock.docs, .sheets, .notes] { l.setLook(b, .list) }
            for b in [HomeBlock.docs, .sheets, .notes, .mail] { l.setHalf(b, true) }
            return l
        }
    }
}

/// Порядок и видимость блоков — в `settings`. Запись терпит мусор: чужое пропускается, недостающее встаёт на своё место.
struct HomeLayout: Codable, Equatable {
    var order: [String] = HomeBlock.allCases.map(\.rawValue)
    var hidden: [String] = []
    /// Вместо страницы блоков — полная таблица профилей с полосой плиток над ней. Обычный вид — страница блоков.
    var table = false
    /// Над таблицей «Открыты сейчас» и «Недавние» повторяют её строки, поэтому включаются отдельно.
    var above: [String] = []
    /// Плитки над таблицей свёрнуты.
    var folded = false
    /// Какой набор плиток выбран над таблицей, если их несколько.
    var tab: String?
    /// Сколько карточек в блоке страницы, если человек менял (`HomeBlock.limit`).
    var limits: [String: Int] = [:]
    /// Вид блока, если он не обычный (`HomeBlock.looks`).
    var looks: [String: String] = [:]
    /// Блоки в половину ширины: два таких подряд встают рядом в широком окне. Обычно — документы с таблицами и заметки с почтой.
    var half: [String] = HomeLayout.halfUsual
    static let halfUsual = [HomeBlock.docs, .sheets, .notes, .mail].map(\.rawValue)
    /// Плитки действий по порядку; nil — обычные (`HomeAction.usual`). Ряд плиток стоит на странице, только если включён (`tileRow`).
    var tiles: [String]?
    /// Ряд плиток действий под шапкой включён. Обычно его нет: создание — в кнопке «+» шапки (`HomeCreateMenu`).
    /// В записях прежних сборок поля нет — плитки в них не показываются.
    var tileRow: Bool?
    /// Высота таблицы профилей в блоке, строк; 0 — по высоте окна; nil — обычная (`tableRowsUsual`).
    var tableRows: Int?
    /// Какие профили в таблице-блоке: nil — все, «pinned» — закреплённые.
    var scope: String?
    /// Номер вида записи. С H4 (2) обычный вид блока «Профили» — таблица; в записи без номера «вид не назван» значило
    /// карточки — они и остаются (`init(from:)`): у кого страница настроена руками, она не меняется.
    private(set) var ver = HomeLayout.verNow
    static let verNow = 2
    static let key = "home.blocks"

    /// «Таблица на „Главной“» пишется под новым именем: в записях прежних сборок таблица была включена всегда, а обычный
    /// вид теперь — страница блоков; порядок и видимость блоков из прежней записи остаются.
    enum CodingKeys: String, CodingKey { case order, hidden, table = "grid", above, folded, tab, limits, looks, half, tiles, tileRow, tableRows, scope, ver }

    init(order: [String] = HomeBlock.allCases.map(\.rawValue), hidden: [String] = [], table: Bool = false) {
        (self.order, self.hidden, self.table) = (order, hidden, table)
    }
    /// Запись прежней сборки читается: порядок блоков человека не теряется.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(order: try c.decodeIfPresent([String].self, forKey: .order) ?? HomeBlock.allCases.map(\.rawValue),
                  hidden: try c.decodeIfPresent([String].self, forKey: .hidden) ?? [],
                  table: try c.decodeIfPresent(Bool.self, forKey: .table) ?? false)
        above = try c.decodeIfPresent([String].self, forKey: .above) ?? []
        folded = try c.decodeIfPresent(Bool.self, forKey: .folded) ?? false
        tab = try c.decodeIfPresent(String.self, forKey: .tab)
        limits = ((try? c.decodeIfPresent([String: Int].self, forKey: .limits)) ?? nil) ?? [:]
        looks = ((try? c.decodeIfPresent([String: String].self, forKey: .looks)) ?? nil) ?? [:]
        half = ((try? c.decodeIfPresent([String].self, forKey: .half)) ?? nil) ?? Self.halfUsual
        tiles = (try? c.decodeIfPresent([String].self, forKey: .tiles)) ?? nil
        tileRow = (try? c.decodeIfPresent(Bool.self, forKey: .tileRow)) ?? nil
        tableRows = (try? c.decodeIfPresent(Int.self, forKey: .tableRows)) ?? nil
        scope = (try? c.decodeIfPresent(String.self, forKey: .scope)) ?? nil
        // Запись до H4: профили стояли карточками, если вид не назван, — так и оставляем; названная «таблица» теперь обычная.
        let old = (((try? c.decodeIfPresent(Int.self, forKey: .ver)) ?? nil) ?? 1) < Self.verNow
        let first = HomeBlock.pinned.looks.first?.rawValue, id = HomeBlock.pinned.rawValue
        if old, looks[id] == nil { looks[id] = HomeLook.cards.rawValue }
        if looks[id] == first { looks[id] = nil }
    }

    @MainActor static var current: HomeLayout {
        get { BrowserApp.shared.database.json(key) ?? HomeLayout() }
        set { BrowserApp.shared.database.setJSON(key, newValue == HomeLayout() ? nil : newValue); ControlCenter.model.syncHome(); ControlCenter.model.tick += 1 }
    }

    var blocks: [HomeBlock] {
        var out: [HomeBlock] = []
        for b in order.compactMap(HomeBlock.init(rawValue:)) where !out.contains(b) { out.append(b) }
        for (i, b) in HomeBlock.allCases.enumerated() where !out.contains(b) { out.insert(b, at: min(i, out.count)) }
        return out
    }
    func shows(_ b: HomeBlock) -> Bool { !hidden.contains(b.rawValue) }
    /// `table` — для «Главной» с таблицей.
    func shows(_ b: HomeBlock, table: Bool) -> Bool { table && Self.repeatsTable(b) ? above.contains(b.rawValue) : shows(b) }
    private static func repeatsTable(_ b: HomeBlock) -> Bool { b == .open || b == .recent }

    /// Сколько карточек показывать в блоке: выбранное человеком в пределах блока, иначе обычное.
    func limit(_ b: HomeBlock) -> Int {
        guard let l = b.limit else { return 0 }
        return limits[b.rawValue].map { min(max($0, l.range.lowerBound), l.range.upperBound) } ?? l.usual
    }

    mutating func setLimit(_ b: HomeBlock, _ n: Int) {
        guard let l = b.limit else { return }
        let n = min(max(n, l.range.lowerBound), l.range.upperBound)
        limits[b.rawValue] = n == l.usual ? nil : n
    }

    // MARK: Вид, ширина, плитки, таблица-блок

    func look(_ b: HomeBlock) -> HomeLook {
        looks[b.rawValue].flatMap(HomeLook.init(rawValue:)).flatMap { b.looks.contains($0) ? $0 : nil } ?? b.looks.first ?? .cards
    }
    mutating func setLook(_ b: HomeBlock, _ l: HomeLook) {
        guard b.looks.contains(l) else { return }
        looks[b.rawValue] = l == b.looks.first ? nil : l.rawValue
    }

    /// Блок в половину ширины. Таблица профилей — всегда во всю ширину.
    func isHalf(_ b: HomeBlock) -> Bool { half.contains(b.rawValue) && !(b == .pinned && look(b) == .table) }
    mutating func setHalf(_ b: HomeBlock, _ on: Bool) {
        half.removeAll { $0 == b.rawValue }
        if on { half.append(b.rawValue) }
    }

    /// Таблица профилей стоит блоком на странице (а не вместо неё).
    var tableBlock: Bool { !table && shows(.pinned) && look(.pinned) == .table }
    /// Обычно таблица тянется вниз сама (0): по содержимому, но не выше окна.
    static let tableRowsUsual = 0, tableRowsChoices = [0, 8, 15, 30]
    var tableRowCount: Int { tableRows.flatMap { Self.tableRowsChoices.contains($0) ? $0 : nil } ?? Self.tableRowsUsual }
    mutating func setTableRows(_ n: Int) { tableRows = n == Self.tableRowsUsual ? nil : n }
    var pinnedOnly: Bool { scope == "pinned" }

    /// С такой ширины содержимого два блока «в половину» встают рядом.
    static let pairFrom: CGFloat = 900

    /// Ряды страницы: блок во всю ширину или пара блоков «в половину».
    func rows(_ visible: [HomeBlock], width: CGFloat) -> [[HomeBlock]] {
        var out: [[HomeBlock]] = [], i = 0
        while i < visible.count {
            if width >= Self.pairFrom, i + 1 < visible.count, isHalf(visible[i]), isHalf(visible[i + 1]) {
                out.append([visible[i], visible[i + 1]]); i += 2
            } else { out.append([visible[i]]); i += 1 }
        }
        return out
    }
    /// Ширина блока в паре.
    static func halfWidth(_ width: CGFloat) -> CGFloat { ((width - HomeGrid.blockGap) / 2).rounded(.down) }

    /// Плитки, которые стоят на странице: пусто, пока ряд не включён.
    var tileActions: [HomeAction] { tileRow == true ? actions : [] }
    mutating func setTileRow(_ on: Bool) { tileRow = on ? true : nil }

    /// Плитки действий по порядку.
    var actions: [HomeAction] {
        guard let tiles else { return HomeAction.usual }
        var out: [HomeAction] = []
        for a in tiles.compactMap(HomeAction.init(rawValue:)) where !out.contains(a) { out.append(a) }
        return out
    }
    mutating func setActions(_ a: [HomeAction]) { tiles = a == HomeAction.usual ? nil : a.map(\.rawValue) }
    mutating func set(_ a: HomeAction, shown: Bool) {
        var now = actions
        now.removeAll { $0 == a }
        if shown { now.append(a) }
        setActions(now)
    }
    /// Все плитки для «Настроить»: показанные по порядку, за ними скрытые.
    var allActions: [HomeAction] { actions + HomeAction.allCases.filter { !actions.contains($0) } }

    mutating func set(_ b: HomeBlock, shown: Bool, table: Bool) {
        guard table, Self.repeatsTable(b) else { set(b, shown: shown); return }
        above.removeAll { $0 == b.rawValue }
        if shown { above.append(b.rawValue) }
    }

    mutating func set(_ b: HomeBlock, shown: Bool) {
        hidden.removeAll { $0 == b.rawValue }
        if !shown { hidden.append(b.rawValue) }
    }

    /// Сдвинуть блок на место соседа среди тех, что видны в списке (`used`).
    mutating func move(_ b: HomeBlock, by step: Int, among used: [HomeBlock]) {
        var all = blocks
        let seen = all.filter(used.contains)
        guard let at = seen.firstIndex(of: b), seen.indices.contains(at + step),
              let i = all.firstIndex(of: b), let j = all.firstIndex(of: seen[at + step]) else { return }
        all.swapAt(i, j)
        order = all.map(\.rawValue)
    }

    /// Перетащили блок в списке «Настроить»: `to` — место среди видимых в списке (`used`), как его даёт `onMove`.
    /// Блоки другого вида «Главной» остаются на своих местах.
    mutating func move(_ b: HomeBlock, to: Int, among used: [HomeBlock]) {
        var all = blocks
        var seen = all.filter(used.contains)
        guard let from = seen.firstIndex(of: b) else { return }
        seen.remove(at: from)
        seen.insert(b, at: min(max(to > from ? to - 1 : to, 0), seen.count))
        var next = seen.makeIterator()
        for i in all.indices where used.contains(all[i]) { if let n = next.next() { all[i] = n } }
        order = all.map(\.rawValue)
    }
}

/// Профили для «Главной»: один проход по списку в памяти, и только когда сменились профили, открытые окна
/// или «последнее открытие», — не на каждую перерисовку.
struct HomeData {
    static let pinnedLimit = 12, openLimit = 6, recentLimit = 8

    var quiet = false
    var active = 0
    /// Мало профилей — все: закреплённые, открытые, недавние, остальные.
    var all: [Profile] = []
    var pinned: [Profile] = [], pinnedTotal = 0
    var open: [Profile] = [], openTotal = 0
    var recent: [Profile] = []
    /// Не запускали неделю и больше / месяц и больше (месяц входит в неделю). Считаются в том же проходе по профилям.
    var idle7 = 0, idle30 = 0
    /// Ближайший миг, когда ещё один профиль перейдёт порог 7 или 30 суток: с него посчитанные числа устарели
    /// (таблица после щелчка отбирает по текущему времени — число на «Главной» обязано с ней совпасть).
    var idleTurn: Date?
    /// «Профили» страницы блоков: закреплённые, за ними открытые и недавние, без повторов; ничего этого нет — недавно
    /// созданные. Мало профилей — все.
    func cards(_ limit: Int) -> [Profile] {
        if quiet { return Array(all.prefix(limit)) }
        var out: [Profile] = [], seen: Set<UUID> = []
        for p in pinned + open + recent where out.count < limit && seen.insert(p.id).inserted { out.append(p) }
        return out.isEmpty ? Array(fresh.prefix(limit)) : out
    }
    /// Недавно созданные — только когда закреплённых, открытых и недавних нет.
    var fresh: [Profile] = []
    var running: Set<UUID> = []
    /// Профили с клавишами ⌥⌘1…9 — как в меню «Профили».
    var keys: [UUID: Int] = [:]

    /// `windows` — профили открытых окон, верхнее окно первым (профиль может повторяться).
    init(profiles: [Profile], windows: [UUID], quiet: Bool, now: Date = Date()) {
        self.quiet = quiet
        running = Set(windows)
        keys = ProfilesMenuDelegate.keys(profiles)
        var openByID: [UUID: Profile] = [:]
        for p in profiles where p.state == .active {
            active += 1
            if HomeIdle.isIdle(p, days: 7, now: now) { idle7 += 1; if HomeIdle.isIdle(p, days: 30, now: now) { idle30 += 1 } }
            if let opened = p.lastOpenedAt {
                for days in [7, 30] {   // пороги `HomeIdle.days`
                    let turn = opened.addingTimeInterval(Double(days) * 86_400)
                    if turn > now, idleTurn.map({ turn < $0 }) ?? true { idleTurn = turn }
                }
            }
            if quiet { all.append(p); continue }
            let isOpen = running.contains(p.id)
            if isOpen { openByID[p.id] = p }
            if p.pinned {
                pinnedTotal += 1
                if pinned.count < Self.pinnedLimit { pinned.append(p) }
            } else if !isOpen, p.lastOpenedAt != nil {
                Self.keepTop(&recent, p, Self.recentLimit) { $0.lastOpenedAt ?? .distantPast }
            }
        }
        if quiet {
            let place = Dictionary(windows.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
            func rank(_ p: Profile) -> (Int, Int, Double) {
                (p.pinned ? 0 : 1, place[p.id] ?? .max, -(p.lastOpenedAt?.timeIntervalSince1970 ?? 0))
            }
            all = all.enumerated().sorted { a, b in
                let x = rank(a.element), y = rank(b.element)
                return x == y ? a.offset < b.offset : x < y
            }.map(\.element)
            return
        }
        openTotal = openByID.count
        for id in windows where open.count < Self.openLimit {
            if let p = openByID.removeValue(forKey: id) { open.append(p) }
        }
        if pinned.isEmpty, open.isEmpty, recent.isEmpty {
            for p in profiles where p.state == .active { Self.keepTop(&fresh, p, Self.recentLimit) { $0.createdAt } }
        }
    }

    /// Держать в `list` не больше `limit` самых свежих, свежие — первыми: без сортировки тысяч профилей.
    private static func keepTop(_ list: inout [Profile], _ p: Profile, _ limit: Int, by date: (Profile) -> Date) {
        let d = date(p)
        if list.count == limit, let last = list.last, date(last) >= d { return }
        list.insert(p, at: list.firstIndex { date($0) < d } ?? list.count)
        if list.count > limit { list.removeLast() }
    }

    /// `hour` — давность растёт сама: раз в час счёт обновляется и без правок профилей.
    private struct Key: Equatable { var store: ObjectIdentifier, version: Int, marks: Int, windows: [UUID], quiet: Bool, hour: Int }
    @MainActor private static var last: (key: Key, data: HomeData)?
    /// Сколько раз профили перебраны (для проверок).
    @MainActor private(set) static var passes = 0

    /// Подмена в тестах: в общей базе прогона лежат профили чужих проверок.
    @MainActor static var fixedProfiles: [Profile]? { didSet { last = nil } }
    @MainActor static var fixedWindows: [UUID]?
    /// Подменённые часы (проверки перехода порога внутри одного часа).
    @MainActor static var fixedNow: Date?

    @MainActor static func current() -> HomeData {
        let app = BrowserApp.shared, store = app.profiles
        let windows = fixedWindows ?? app.windows.controllers.reversed().compactMap(\.ref.profileID)
        let key = Key(store: ObjectIdentifier(store), version: store.version, marks: store.openedMarks, windows: windows, quiet: PultScale.isQuiet(PultScale.count),
                  hour: Int((fixedNow ?? Date()).timeIntervalSince1970 / 3600))
        let now = fixedNow ?? Date()
        if let last, last.key == key, last.data.idleTurn.map({ now < $0 }) ?? true { return last.data }
        let d = HomeData(profiles: fixedProfiles ?? store.profiles, windows: windows, quiet: key.quiet, now: now)
        passes += 1
        last = (key, d)
        return d
    }
}

extension ControlCenterModel {
    /// «Все закреплённые»: «Все профили» с одним условием. Прежний фильтр раздела не забывается и вернётся при уходе.
    func showPinned() {
        sidebarSelection = .profiles(.all)
        let m = ProfilesWindow.model
        m.recallingView = true
        m.query = ""
        m.quickFilter = ProfileQuickFilter(pinned: true)
        m.recallingView = false
    }

    /// «Показать все» и «Ещё N» у открытых на «Главной»: «Открытые» целиком — без поиска и без фильтра, оставленных
    /// там раньше (иначе вместо обещанных профилей — часть или пусто). Свой фильтр раздела не забывается.
    func showRunning() {
        sidebarSelection = .profiles(.running)
        let m = ProfilesWindow.model
        m.recallingView = true
        if !m.query.isEmpty { m.query = "" }
        if m.quickFilter.isActive { m.quickFilter = ProfileQuickFilter() }
        m.recallingView = false
    }

    /// Человек пошёл в «Профили» сам — отбора закреплённых больше нет.
    func leavePinned() {
        leaveIdle()
        let m = ProfilesWindow.model
        guard m.activeList == nil, m.quickFilter == ProfileQuickFilter(pinned: true) else { return }
        m.recallingView = true
        m.quickFilter = ProfileQuickFilter()
        m.recallingView = false
        m.recallView()
    }
}
