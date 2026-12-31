import SwiftUI

/// Боковое меню под себя: что скрыто и в каком порядке стоят разделы и строки. Хранится список скрытого, а порядок —
/// только изменённый, поэтому новый раздел следующей версии виден сразу и встаёт на своё обычное место.
/// Скрытое остаётся в ⌘K, а открытое оттуда — видно в меню, пока на нём стоят.
struct SidebarLayout: Codable, Equatable {
    var hidden: [String] = []
    /// Порядок разделов (`Block`); пусто — обычный.
    var blocks: [String] = []
    /// Порядок строк внутри раздела; раздела нет — обычный.
    var rows: [String: [String]] = [:]
    /// «Этапы» раскрыты, пока человек сам их не свернул: так было до 1.1. Есть в каждой записи новой сборки.
    var stagesOpen = false
    /// Свёрнутые разделы (`Block`), у которых своей памяти нет: «Профили», «Данные профилей», «Рабочее место», «Автоматизация».
    var collapsed: [String] = []
    // Настройка N9 (29.12.2026). Всё — в той же записи настроек; пустые поля означают обычный вид.
    /// Строка переставлена в другую группу: имя строки → имя группы (`Block`). «Закрепить наверху» — это группа `pins`.
    var places: [String: String] = [:]
    /// Свои группы (`Block.own1`…), которые человек создал.
    var own: [String] = []
    /// Свои названия строк (по имени строки) и групп (по `Block.nameKey`).
    var names: [String: String] = [:]
    /// Свои значки строк (имя SF Symbol) и цвета (`ProfileColor`).
    var symbols: [String: String] = [:]
    var tints: [String: String] = [:]
    /// Закреплённые наверху профили и документы.
    var pins: [Pin] = []
    /// Размер строк (`Density`); nil — как в macOS и по высоте окна (`SidebarFit`).
    var density: String?
    /// Значки одного цвета (системного), без счётчиков, вместо заголовков групп — тонкие черты (как в Kaban Desk).
    var mono = false
    var noCounts = false
    var rules = false
    /// Запись сделана, когда «Таблицы» уже были своей строкой (S13). В прежней записи поля нет: таблицы жили
    /// в «Документах», и скрытые «Документы» значат скрытые «Таблицы».
    var sheetsRow = true
    static let key = "controlCenter.sidebar"

    init(hidden: [String] = []) { self.hidden = hidden }
    /// Испорченное поле не портит остальные. В записи прежней сборки нет `stagesOpen`: меню настраивали, когда «Данные»
    /// и «Инструменты» стояли внизу, а «Этапы» были раскрыты, — у этого человека всё так и остаётся.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        hidden = (try? c.decode([String].self, forKey: .hidden)) ?? []
        blocks = (try? c.decode([String].self, forKey: .blocks)) ?? []
        rows = (try? c.decode([String: [String]].self, forKey: .rows)) ?? [:]
        let old = !c.contains(.stagesOpen)
        stagesOpen = (try? c.decode(Bool.self, forKey: .stagesOpen)) ?? old
        collapsed = (try? c.decode([String].self, forKey: .collapsed)) ?? []
        places = (try? c.decode([String: String].self, forKey: .places)) ?? [:]
        own = ((try? c.decode([String].self, forKey: .own)) ?? []).filter { o in Block.ownAll.contains { $0.rawValue == o } }
        names = (try? c.decode([String: String].self, forKey: .names)) ?? [:]
        symbols = (try? c.decode([String: String].self, forKey: .symbols)) ?? [:]
        tints = (try? c.decode([String: String].self, forKey: .tints)) ?? [:]
        pins = (try? c.decode([Pin].self, forKey: .pins)) ?? []
        density = (try? c.decode(String.self, forKey: .density)).flatMap { Density(rawValue: $0)?.rawValue }
        mono = (try? c.decode(Bool.self, forKey: .mono)) ?? false
        noCounts = (try? c.decode(Bool.self, forKey: .noCounts)) ?? false
        rules = (try? c.decode(Bool.self, forKey: .rules)) ?? false
        if old, blocks.isEmpty { blocks = Self.oldBlocks }
        let docs = ControlPane.documents.rawValue, sheets = ControlPane.sheets.rawValue
        if !c.contains(.sheetsRow), hidden.contains(docs), !hidden.contains(sheets) { hidden.append(sheets) }
    }
    /// Обычный порядок разделов до 1.1.
    static let oldBlocks = ["profiles", "groups", "lists", "stages", "tags", "data", "tools"]

    /// Группы меню сверху вниз (N9, 29.12.2026) — по задачам человека: верх без заголовка («Главная», «Входящие»), «Профили»
    /// (и их группы, списки, этапы, теги), «Сеть» (прокси, закладки, куки), «Тексты» (документы, заметки), «Связь» (почта),
    /// «Инструменты» (загрузки, пароли, автоматика). `pins` — «Избранное», всегда первой и только когда в ней что-то есть.
    /// `own1`…`own6` — свои группы человека: видны, когда созданы. Остальные переставляются целиком и сворачиваются.
    /// «Настройки» в группы не входят: строка прижата к низу меню (`SidebarSettingsRow`), скрыть и переставить её нельзя.
    /// «Telegram» в меню нет: он в панели сайтов справа, в ⌘K и в меню «Инструменты».
    enum Block: String, CaseIterable {
        case pins, main, profiles, groups, lists, stages, tags, data, desk, comm, tools, own1, own2, own3, own4, own5, own6

        /// Группы программы в обычном порядке.
        static let standard: [Block] = [.main, .profiles, .groups, .lists, .stages, .tags, .data, .desk, .comm, .tools]
        static let ownAll: [Block] = [.own1, .own2, .own3, .own4, .own5, .own6]
        var isOwn: Bool { Block.ownAll.contains(self) }
        /// Переставляется среди других групп.
        var movable: Bool { self != .main && self != .pins }
        /// Под этим именем в `names` лежит своё название группы.
        var nameKey: String { "block." + rawValue }

        /// Раздел, который скрывается одной галочкой: его строки — данные человека, а не пункты программы.
        var single: Item? {
            switch self {
            case .groups: .groups
            case .lists: .lists
            case .stages: .stages
            case .tags: .tags
            default: nil
            }
        }

        /// Сворачивается (стрелка у заголовка, правая кнопка), и это помнит `SidebarLayout.collapsed`.
        /// У групп профилей, тегов и этапов — стрелка у заголовка и память своя.
        var collapsible: Bool { self != .main && single == nil }

        /// Обычное название; своё — `SidebarLayout.title(_:)`.
        var title: String {
            switch self {
            case .main: ""
            case .pins: String(localized: "Избранное")
            case .profiles: String(localized: "Профили")
            case .data: String(localized: "Сеть")
            case .desk: String(localized: "Тексты")
            case .comm: String(localized: "Связь")
            case .tools: String(localized: "Инструменты")
            case .groups, .lists, .stages, .tags: single?.title ?? ""
            case .own1, .own2, .own3, .own4, .own5, .own6: String(localized: "Новая группа")
            }
        }

        /// Строки в обычном порядке (до перестановок человека).
        func items(chats: Int) -> [Item] {
            switch self {
            case .main: [.pane(.today), .pane(.inbox)]
            case .profiles: [.all, .running, .attention, .archive]
            case .data: SidebarLayout.data.map(Item.pane)
            case .desk: SidebarLayout.desk.map(Item.pane)
            case .comm: SidebarLayout.comm.map(Item.pane)
            case .tools: SidebarLayout.tools.map(Item.pane)
            default: []
            }
        }
    }

    /// Строки и разделы меню. Что из них нельзя скрыть — `canHide`.
    enum Item: Hashable, Identifiable {
        case pane(ControlPane)
        case all, running, attention, archive, groups, lists, stages, tags

        /// Под этим именем строка записана в настройках: случаи не переименовывать.
        var id: String { if case .pane(let p) = self { p.rawValue } else { String(describing: self) } }

        /// Название и значок.
        private var look: (title: String, symbol: String) {
            switch self {
            case .pane(let p): (p.title, p.systemImage)
            case .all: (String(localized: "Все профили"), "person.2")
            case .running: (String(localized: "Открытые"), "play.circle")
            case .attention: (String(localized: "Требует внимания"), "exclamationmark.triangle")
            case .archive: (String(localized: "Архив"), "archivebox")
            case .groups: (String(localized: "Группы"), "folder")
            case .lists: (String(localized: "Списки"), "line.3.horizontal.decrease.circle")
            case .stages: (String(localized: "Этапы"), "circle.fill")
            case .tags: (String(localized: "Теги"), "tag")
            }
        }
        var title: String { look.title }
        var symbol: String { look.symbol }

        /// Какой строке меню отвечает (для подсветки); у разделов-списков («Группы», «Этапы»…) — nil.
        var selection: ControlSidebarItem? {
            switch self {
            case .pane(let p): .pane(p)
            case .all: .profiles(.all)
            case .running: .profiles(.running)
            case .attention: .attention
            case .archive: .profiles(.archived)
            case .groups, .lists, .stages, .tags: nil
            }
        }

        /// Свой цвет значка в меню (образец — Kaban Desk): по цвету строку находят быстрее, чем по контуру.
        /// Системные цвета — сами подстраиваются под тёмную и светлую тему.
        var tint: Color {
            switch self {
            case .pane(let p):
                switch p {
                case .today: .cyan
                case .inbox: .orange
                case .profiles, .mail, .downloads: .blue
                case .proxies: .teal
                case .cookies: .brown
                case .passwords: .yellow
                case .library: .orange
                case .documents: .purple
                case .sheets: .green   // как значок таблицы в списке и на «Главной»
                case .notes: Color(red: 0.96, green: 0.66, blue: 0.13)   // жёлто-оранжевый, как у «Заметок» в Kaban Desk
                case .tempMail: .indigo
                case .robot: .pink
                case .scenarios: .mint
                case .sync: .indigo
                case .workChats: .blue
                case .settings: .secondary
                }
            case .all: .blue
            case .running: .green
            case .attention: .orange
            case .archive: .gray
            case .groups: .blue
            case .lists: .teal
            case .stages: .purple
            case .tags: .pink
            }
        }

    }

    /// «Сеть»: с чем профили выходят в сеть и что из неё приносят.
    static let data: [ControlPane] = [.proxies, .library, .cookies]
    /// «Тексты»: документы, таблицы (свой раздел с S13) и заметки.
    static let desk: [ControlPane] = [.documents, .sheets, .notes]
    /// «Связь».
    static let comm: [ControlPane] = [.mail, .tempMail]
    /// «Инструменты». Новый инструмент — строкой сюда: появится и в меню, и в «Настроить меню…».
    static let tools: [ControlPane] = [.downloads, .passwords, .robot, .scenarios, .sync]
    /// Все строки, которые можно переставлять между группами, в обычном порядке, и «дом» каждой.
    static let allRows: [Item] = Block.standard.flatMap { $0.items(chats: 0) }
    static let homes: [String: Block] = Dictionary(uniqueKeysWithValues: Block.standard.flatMap { b in b.items(chats: 0).map { ($0.id, b) } })
    /// Все разделы пульта для строки меню — в порядке бокового меню; в конце — то, чего в боковом меню нет
    /// («Telegram» живёт в панели сайтов) и «Настройки» (прижаты к низу меню).
    static let menuOrder: [ControlPane] = [.today, .inbox, .profiles] + data + desk + comm + tools + [.workChats, .settings]

    struct Chats: Equatable { var count = 0, unread = 0 }
    @MainActor static var chats: Chats { fixedChats ?? Chats(count: WorkChatStore.shared.all.count(where: \.isTelegram), unread: WorkChatsModel.shared.unread) }
    /// Подмена в тестах.
    @MainActor static var fixedChats: Chats?

    /// Разобранная запись: меню спрашивает её у каждой строки, а разбирается она заново, только когда сменилась.
    @MainActor private static var cache: (raw: String?, layout: SidebarLayout)?

    @MainActor static var current: SidebarLayout {
        get {
            let raw = BrowserApp.shared.database.setting(key)
            if let c = cache, c.raw == raw { return c.layout }
            let l: SidebarLayout = BrowserApp.shared.database.json(key) ?? SidebarLayout()
            cache = (raw, l)
            return l
        }
        set { BrowserApp.shared.database.setJSON(key, newValue == SidebarLayout() ? nil : newValue); ControlCenter.model.tick += 1 }
    }

    /// «Главную» и «Все профили» скрыть нельзя: без них к профилям не попасть. («Настройки» — вне списка, тоже всегда на месте.)
    static func canHide(_ i: Item) -> Bool {
        switch i {
        case .pane(.today), .all: false
        default: true
        }
    }

    func isCollapsed(_ b: Block) -> Bool { b.collapsible && collapsed.contains(b.rawValue) }

    mutating func set(_ b: Block, collapsed on: Bool) {
        collapsed.removeAll { $0 == b.rawValue }
        if on, b.collapsible { collapsed.append(b.rawValue) }
    }

    /// Свёрнут ли раздел — для меню правой кнопки.
    @MainActor static func expanded(_ b: Block) -> Binding<Bool> {
        Binding(get: { !current.isCollapsed(b) }, set: { open in
            var l = current
            l.set(b, collapsed: !open)
            current = l
        })
    }

    @MainActor func shows(_ i: Item, selected: Bool = false) -> Bool { selected || !hidden.contains(i.id) || !Self.canHide(i) }

    mutating func set(_ i: Item, shown: Bool) {
        hidden.removeAll { $0 == i.id }
        if !shown { hidden.append(i.id) }
    }

    // MARK: Порядок

    /// Есть ли что показать в «Избранном».
    var hasPins: Bool { !pins.isEmpty || places.values.contains(Block.pins.rawValue) }

    /// Группы, которые переставляются, в обычном порядке: группы программы, за ними свои.
    private var usualMovable: [Block] { Array(Block.standard.dropFirst()) + Block.ownAll.filter { own.contains($0.rawValue) } }

    var orderedBlocks: [Block] {
        (hasPins ? [.pins] : []) + [.main] + Self.ordered(usualMovable, by: blocks, id: \.rawValue)
    }

    /// В какой группе стоит строка: куда её переставил человек, иначе — в своей обычной. Запись о несуществующей группе не в счёт.
    func block(of i: Item) -> Block? {
        if let p = places[i.id], let b = Block(rawValue: p), b.single == nil, !b.isOwn || own.contains(p) { return b }
        return Self.homes[i.id]
    }

    /// Можно ли переставлять строку между группами (разделы-списки «Группы», «Этапы»… — сами группы).
    static func movable(_ i: Item) -> Bool { homes[i.id] != nil }

    private func usual(in b: Block) -> [Item] { Self.allRows.filter { block(of: $0) == b } }

    func items(in b: Block, chats: Int = 0) -> [Item] { Self.ordered(usual(in: b), by: rows[b.rawValue] ?? [], id: \.id) }

    /// Сначала — как расставил человек; чего в его записи нет (новое в этой версии), встаёт сразу за своим обычным соседом сверху.
    private static func ordered<T>(_ usual: [T], by saved: [String], id: (T) -> String) -> [T] {
        guard !saved.isEmpty else { return usual }
        var out: [T] = []
        for s in saved {
            if let t = usual.first(where: { id($0) == s }), !out.contains(where: { id($0) == s }) { out.append(t) }
        }
        for (i, t) in usual.enumerated() where !out.contains(where: { id($0) == id(t) }) {
            let above = usual[..<i].last.flatMap { a in out.firstIndex { id($0) == id(a) } }
            out.insert(t, at: above.map { $0 + 1 } ?? 0)
        }
        return out
    }

    private mutating func setBlocks(_ new: [Block]) {
        let ids = new.map(\.rawValue)
        blocks = new == usualMovable ? [] : ids
    }

    private mutating func setItems(_ new: [Item], in b: Block, chats: Int) { rows[b.rawValue] = new == usual(in: b) ? nil : new.map(\.id) }

    // MARK: Настройка под себя (N9)

    /// Переставить строку в группу `b`; в свою обычную — запись убирается. «Закрепить наверху» — `b == .pins`.
    mutating func place(_ i: Item, in b: Block) {
        guard Self.movable(i), b.single == nil, !b.isOwn || own.contains(b.rawValue) else { return }
        places[i.id] = Self.homes[i.id] == b ? nil : b.rawValue
    }

    /// Куда можно переставить строку: все группы строк, кроме той, где она стоит.
    func targets(for i: Item) -> [Block] {
        ([.main] + usualMovable).filter { $0.single == nil && $0 != block(of: i) }
    }

    /// Новая своя группа; свободных (их шесть) не осталось — nil.
    mutating func addGroup(_ title: String = "") -> Block? {
        guard let b = Block.ownAll.first(where: { !own.contains($0.rawValue) }) else { return nil }
        own.append(b.rawValue)
        setName(title, for: b.nameKey, usual: b.title)
        return b
    }

    /// Удалить свою группу: её строки возвращаются в свои обычные группы.
    mutating func removeGroup(_ b: Block) {
        guard b.isOwn else { return }
        own.removeAll { $0 == b.rawValue }
        places = places.filter { $0.value != b.rawValue }
        names[b.nameKey] = nil
        rows[b.rawValue] = nil
        collapsed.removeAll { $0 == b.rawValue }
        setBlocks(orderedBlocks.filter { $0.movable && $0 != b })   // порядок без неё; совпал с обычным — запись пустая
    }

    /// Своё название; пустое или обычное — запись убирается.
    mutating func setName(_ new: String, for key: String, usual: String) {
        let t = String(new.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        names[key] = t.isEmpty || t == usual ? nil : t
    }

    func title(_ i: Item) -> String { names[i.id] ?? i.title }
    func title(_ b: Block) -> String { names[b.nameKey] ?? b.title }
    func symbol(_ i: Item) -> String { symbols[i.id] ?? i.symbol }
    func tint(_ i: Item) -> Color {
        tints[i.id].flatMap(ProfileColor.init(rawValue:)).map { Color(nsColor: ProfileColorPalette.color($0)) } ?? i.tint
    }

    /// Группу `b` поставить перед группой `t` (перетаскивание заголовка в самом меню).
    mutating func moveBlock(_ b: Block, before t: Block) {
        guard b != t, b.movable else { return }
        var rest = orderedBlocks.filter(\.movable)
        rest.removeAll { $0 == b }
        rest.insert(b, at: rest.firstIndex(of: t) ?? 0)
        setBlocks(rest)
    }

    /// Перетащили строку в самом меню: `shown` — видимые строки группы, как их нарисовало меню. Скрытые остаются на своих местах.
    mutating func reorder(_ b: Block, shown: [Item], from: IndexSet, to: Int) {
        var s = shown
        s.move(fromOffsets: from, toOffset: to)
        var next = s.makeIterator()
        let full = items(in: b).map { shown.contains($0) ? (next.next() ?? $0) : $0 }
        setItems(full, in: b, chats: 0)
    }

    mutating func pin(_ p: Pin) { if !pins.contains(where: { $0.id == p.id }) { pins.append(p) } }
    mutating func unpin(_ p: Pin) { pins.removeAll { $0.id == p.id } }

    /// Закреплённый наверху профиль или документ.
    struct Pin: Codable, Hashable, Identifiable {
        enum Kind: String, Codable { case profile, doc }
        var kind: Kind
        var ref: UUID
        /// Название на случай, когда самого профиля или документа сейчас не достать (заперто, удалён).
        var title: String
        var id: String { kind.rawValue + ":" + ref.uuidString }
        var symbol: String { kind == .profile ? "person.crop.circle" : "doc.text" }
    }

    /// Размер строк меню.
    enum Density: String, CaseIterable, Identifiable {
        case small, medium, large
        var id: Self { self }
        var title: String {
            switch self {
            case .small: String(localized: "Плотно")
            case .medium: String(localized: "Обычно")
            case .large: String(localized: "Крупно")
            }
        }
        var size: SidebarRowSize {
            switch self {
            case .small: .small
            case .medium: .medium
            case .large: .large
            }
        }
    }

    /// Готовые раскладки. Раскладка заменяет всю настройку меню (отменяется плашкой «Вернуть»).
    enum Preset: String, CaseIterable, Identifiable {
        case tasks, desk, minimum
        var id: Self { self }
        var title: String {
            switch self {
            case .tasks: String(localized: "По задачам")
            case .desk: String(localized: "Как в Desk")
            case .minimum: String(localized: "Минимум")
            }
        }
        var layout: SidebarLayout {
            var l = SidebarLayout()
            switch self {
            case .tasks: break
            case .desk: l.rules = true   // цветные значки и тонкие черты вместо заголовков
            case .minimum:
                let keep: [Item] = [.pane(.today), .all, .pane(.proxies), .pane(.library), .pane(.documents), .pane(.sheets), .pane(.mail)]
                l.hidden = (SidebarLayout.allRows + [.groups, .lists, .stages, .tags]).filter { !keep.contains($0) && SidebarLayout.canHide($0) }.map(\.id)
                l.rules = true
                l.mono = true
                l.density = Density.small.rawValue
            }
            return l
        }
    }

    /// Значки на выбор для строки меню.
    static let symbolChoices = ["star", "heart", "bolt", "flag", "bookmark", "globe", "briefcase", "cart", "creditcard", "gamecontroller",
                                "paperplane", "bell", "shield", "wrench.and.screwdriver", "tray.full", "folder"]

    /// Одна правка меню: прочитать, изменить, записать (если изменилось).
    @MainActor static func edit(_ change: (inout SidebarLayout) -> Void) {
        let old = current
        var l = old
        change(&l)
        if l != old { current = l }
    }

    /// Новая своя группа (и строка сразу в неё) — с полем названия на месте.
    @MainActor static func newGroup(with item: Item? = nil) {
        var l = current
        guard let b = l.addGroup() else { AppFocus.beep(); return }
        if let item { l.place(item, in: b) }
        current = l
        ControlCenter.model.renaming = .menu(b.nameKey)
    }

    /// Заголовок группы тащат мышью: в буфере перетаскивания — это слово и имя группы.
    static let dragPrefix = "kaban-menu-block:"
    @MainActor static func dropBlock(_ items: [String], before t: Block) -> Bool {
        guard let raw = items.first(where: { $0.hasPrefix(dragPrefix) })?.dropFirst(dragPrefix.count), let b = Block(rawValue: String(raw)), b != t else { return false }
        edit { $0.moveBlock(b, before: t) }
        return true
    }

    /// Строка листа «Настроить меню»: заголовок раздела или пункт под ним.
    enum Line: Hashable, Identifiable {
        case block(Block)
        case item(Item, Block)
        var id: Self { self }
        /// Что прячет галочка этой строки.
        var item: Item? {
            switch self {
            case .block(let b): b.single
            case .item(let i, _): i
            }
        }
        /// В какой группе стоит строка листа.
        var owner: Block {
            switch self {
            case .block(let b): b
            case .item(_, let b): b
            }
        }
    }

    func lines(chats: Int) -> [Line] {
        // У верха меню заголовка нет; но когда над ним стоит «Избранное», верх подписан — иначе его строки сливаются с избранным.
        orderedBlocks.flatMap { b in (b == .main && !hasPins ? [] : [Line.block(b)]) + items(in: b, chats: chats).map { .item($0, b) } }
    }

    /// Перетащили строку листа на место `offset` (как считает `onMove`). Группа едет целиком и чужую не разрывает.
    /// Пункт, брошенный среди строк другой группы, переходит в неё; в разделы-списки («Группы», «Этапы»…) не входит —
    /// там он остаётся в своей группе и встаёт у ближайшего края.
    mutating func move(_ line: Line, to offset: Int, chats: Int) {
        let all = lines(chats: chats)
        switch line {
        case .block(let b):
            guard b.movable else { return }
            var rest = orderedBlocks.filter(\.movable)
            rest.removeAll { $0 == b }
            let at = rest.filter { (all.firstIndex(of: .block($0)) ?? 0) < offset }.count
            rest.insert(b, at: at)
            setBlocks(rest)
        case .item(let i, let b):
            let target = offset > 0 && !all.isEmpty ? all[min(offset, all.count) - 1].owner : (orderedBlocks.first ?? .main)
            if target != b, target.single == nil, Self.movable(i) {
                var dst = items(in: target, chats: chats)
                let first = dst.first.flatMap { all.firstIndex(of: .item($0, target)) } ?? offset
                place(i, in: target)
                dst.insert(i, at: min(max(offset - first, 0), dst.count))
                setItems(dst, in: target, chats: chats)
                return
            }
            var list = items(in: b, chats: chats)
            guard let from = list.firstIndex(of: i), let first = all.firstIndex(of: .item(list[0], b)) else { return }
            list.move(fromOffsets: [from], toOffset: min(max(offset - first, 0), list.count))
            setItems(list, in: b, chats: chats)
        }
    }

    /// «Выше» и «Ниже»: место соседа. `nil` — двигать некуда.
    func stepped(_ line: Line, by step: Int, chats: Int) -> SidebarLayout? {
        var new = self
        switch line {
        case .block(let b):
            var list = orderedBlocks.filter(\.movable)
            guard let i = list.firstIndex(of: b), list.indices.contains(i + step) else { return nil }
            list.swapAt(i, i + step)
            new.setBlocks(list)
        case .item(let it, let b):
            var list = items(in: b, chats: chats)
            guard let i = list.firstIndex(of: it), list.indices.contains(i + step) else { return nil }
            list.swapAt(i, i + step)
            new.setItems(list, in: b, chats: chats)
        }
        return new
    }

    @MainActor static func hide(_ i: Item) {
        var l = current
        l.set(i, shown: false)
        current = l
        UndoCenter.offer(String(localized: "«\(i.title)» скрыт из меню"), actionName: String(localized: "скрытие из меню"), profiles: []) {
            var l = current
            l.set(i, shown: true)
            current = l
        }
    }
}

/// Правая кнопка на строке или заголовке бокового меню: «Открывать при запуске», «Закрепить наверху», «Переместить в группу»,
/// «Переименовать», «Значок», «Цвет», «Скрыть» и «Настроить меню…».
struct SidebarHideItems: View {
    var item: SidebarLayout.Item?
    /// Что откроется при запуске, если выбрать эту строку; у заголовков — ничего.
    var start: ControlSidebarItem?

    var body: some View {
        let l = SidebarLayout.current
        if let start { LaunchStartToggle(item: start) }
        if let item, SidebarLayout.movable(item) {
            let pinned = l.block(of: item) == .pins
            Button(pinned ? "Открепить" : "Закрепить наверху") {
                SidebarLayout.edit { $0.place(item, in: pinned ? (SidebarLayout.homes[item.id] ?? .main) : .pins) }
            }
            Menu("Переместить в группу") {
                ForEach(l.targets(for: item), id: \.self) { b in
                    Button(b == .main ? String(localized: "Верх меню") : l.title(b)) { SidebarLayout.edit { $0.place(item, in: b) } }
                }
                Divider()
                Button("Новая группа…") { SidebarLayout.newGroup(with: item) }.disabled(l.own.count >= SidebarLayout.Block.ownAll.count)
            }
            Button("Переименовать") { ControlCenter.model.renaming = .menu(item.id) }
            Menu("Значок") {
                ForEach(SidebarLayout.symbolChoices, id: \.self) { name in
                    Button { SidebarLayout.edit { $0.symbols[item.id] = name } } label: { Image(systemName: name) }
                        .accessibilityLabel(Text(verbatim: name))
                }
                Divider()
                Button("Обычный значок") { SidebarLayout.edit { $0.symbols[item.id] = nil } }.disabled(l.symbols[item.id] == nil)
            }
            Menu("Цвет") {
                ForEach(ProfileColor.allCases, id: \.self) { c in
                    Button(c.title) { SidebarLayout.edit { $0.tints[item.id] = c.rawValue } }
                }
                Divider()
                Button("Обычный цвет") { SidebarLayout.edit { $0.tints[item.id] = nil } }.disabled(l.tints[item.id] == nil)
            }
        }
        if let item, SidebarLayout.canHide(item) { Button("Скрыть из меню") { SidebarLayout.hide(item) } }
        if item != nil { Divider() }
        Button("Настроить меню…") { ControlCenter.model.customizing = true }
    }
}

/// Правая кнопка на заголовке (или черте) группы: свернуть, переименовать, передвинуть, удалить свою, создать новую.
struct SidebarBlockItems: View {
    let block: SidebarLayout.Block

    var body: some View {
        let l = SidebarLayout.current
        let open = !l.isCollapsed(block)
        Button(open ? "Свернуть группу" : "Раскрыть группу") { SidebarLayout.edit { $0.set(block, collapsed: open) } }
        Button("Переименовать") {
            SidebarLayout.edit { $0.set(block, collapsed: false) }
            ControlCenter.model.renaming = .menu(block.nameKey)
        }
        if block.movable {
            Button("Выше") { if let n = l.stepped(.block(block), by: -1, chats: 0) { SidebarLayout.current = n } }.disabled(l.stepped(.block(block), by: -1, chats: 0) == nil)
            Button("Ниже") { if let n = l.stepped(.block(block), by: 1, chats: 0) { SidebarLayout.current = n } }.disabled(l.stepped(.block(block), by: 1, chats: 0) == nil)
        }
        if block.isOwn { Button("Удалить группу (пункты вернутся на места)") { SidebarLayout.edit { $0.removeGroup(block) } } }
        Divider()
        Button("Новая группа") { SidebarLayout.newGroup() }.disabled(l.own.count >= SidebarLayout.Block.ownAll.count)
        Button("Настроить меню…") { ControlCenter.model.customizing = true }
    }
}

/// Заголовок группы меню — системный, со стрелкой сворачивания (её рисует `Section`). Правая кнопка — действия группы;
/// заголовок можно перетащить на другой заголовок: группа встанет перед ним. Название правится на месте.
struct SidebarBlockHeader: View {
    let block: SidebarLayout.Block

    var body: some View {
        let l = SidebarLayout.current
        Group {
            if ControlCenter.model.renaming == .menu(block.nameKey) {
                SidebarRenameField(initial: l.title(block)) { t in SidebarLayout.edit { $0.setName(t, for: block.nameKey, usual: block.title) } }
            } else {
                Text(verbatim: l.title(block)).lineLimit(1)
            }
        }
        .contextMenu { SidebarBlockItems(block: block) }
        .draggable(SidebarLayout.dragPrefix + block.rawValue)
        .dropDestination(for: String.self) { items, _ in SidebarLayout.dropBlock(items, before: block) }
    }
}

extension SidebarLayout.Pin {
    /// Нынешнее название профиля или документа; не достать — то, что было при закреплении.
    @MainActor var liveTitle: String {
        switch kind {
        case .profile: BrowserApp.shared.profiles.profiles.first { $0.id == ref }?.name ?? title
        case .doc: DocStore.shared.card(ref)?.title ?? title
        }
    }

    @MainActor func open() {
        switch kind {
        case .profile:
            guard BrowserApp.shared.profiles.profiles.contains(where: { $0.id == ref && $0.state == .active }) else { AppFocus.beep(); return }
            _ = WorkSet.openAndTile([ref])
        case .doc:
            DocumentsModel.shared.reveal(ref)
        }
    }
}

/// Строка закреплённого профиля или документа в «Избранном»: щелчок открывает; правая кнопка — «Открепить».
struct SidebarPinRow: View {
    let pin: SidebarLayout.Pin

    var body: some View {
        Button { pin.open() } label: {
            Label { Text(verbatim: pin.liveTitle).lineLimit(1) } icon: { Image(systemName: pin.symbol) }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.hitPlain)
        .selectionDisabled()
        .help(pin.kind == .profile ? "Открыть профиль" : "Открыть документ")
        .contextMenu {
            Button("Открепить") { SidebarLayout.edit { $0.unpin(pin) } }
            Divider()
            Button("Настроить меню…") { ControlCenter.model.customizing = true }
        }
    }
}

/// Заголовок сворачиваемого раздела: у свёрнутого — число строк, чтобы он не выглядел пустым.
struct SidebarSectionHeader: View {
    let item: SidebarLayout.Item
    let count: Int
    let expanded: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: item.title)
            if !expanded { Text(verbatim: String(count)).foregroundStyle(.tertiary).monospacedDigit() }
        }
    }
}

/// Режим «Настроить меню…»: на месте самого меню. У строки ручка (тянуть мышью) и глазок (скрыть или вернуть),
/// раздел едет целиком. Без мыши: стрелки выбирают строку, пробел — глазок, ⌥⌘↑ и ⌥⌘↓ — выше и ниже;
/// у VoiceOver те же действия названы «Выше», «Ниже», «Скрыть из меню» / «Показать в меню».
struct SidebarCustomizer: View {
    let onClose: () -> Void
    /// Порядок и глазки читаются из настроек: их меняет и «Вернуть» на плашке.
    @ObservedObject private var model = ControlCenter.model
    @State private var selected: SidebarLayout.Line?

    var body: some View {
        let _ = model.tick
        let chats = SidebarLayout.chats.count
        let layout = SidebarLayout.current
        let lines = layout.lines(chats: chats)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Настройка меню").font(.headline)
                    Spacer(minLength: 4)
                    lookMenu(layout)
                }
                Text("Тяните за ручку — и в другую группу тоже. Глазок скрывает пункт; скрытое есть в ⌘K.")
                    .font(.caption).foregroundStyle(.secondary).summaryLineText()
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            List(selection: $selected) {
                ForEach(lines) { line in
                    row(line, layout).tag(line)
                        .contextMenu {
                            Button("Выше") { step(line, -1) }.disabled(layout.stepped(line, by: -1, chats: chats) == nil)
                            Button("Ниже") { step(line, 1) }.disabled(layout.stepped(line, by: 1, chats: chats) == nil)
                            if let i = line.item, SidebarLayout.canHide(i) {
                                Divider()
                                Button(Self.eyeTitle(shown: layout.shows(i))) { shown(i).wrappedValue.toggle() }
                            }
                            Divider()
                            switch line {
                            case .block(let b): if b.single == nil, b != .main { SidebarBlockItems(block: b) }
                            case .item(let i, _): SidebarHideItems(item: i)
                            }
                        }
                        .accessibilityAction(named: Text("Выше")) { step(line, -1) }
                        .accessibilityAction(named: Text("Ниже")) { step(line, 1) }
                }
                .onMove { from, to in
                    guard let i = from.first, lines.indices.contains(i) else { return }
                    var l = SidebarLayout.current
                    l.move(lines[i], to: to, chats: chats)
                    SidebarLayout.current = l
                    selected = lines[i]
                }
            }
            .listStyle(.sidebar)
            .environment(\.sidebarRowSize, .small)   // в режиме настройки видно как можно больше строк разом
            .onKeyPress(.space) {
                guard let i = selected?.item, SidebarLayout.canHide(i) else { return .ignored }
                shown(i).wrappedValue.toggle()
                return .handled
            }
            Divider()
            // «Настройки» в режиме настройки — на своём месте внизу, с замком: показать, что строка никуда не делась.
            HStack(spacing: 8) {
                Label { Text(verbatim: ControlPane.settings.title) } icon: { Image(systemName: ControlPane.settings.systemImage) }
                Spacer(minLength: 8)
                Image(systemName: "lock").foregroundStyle(.tertiary).help("«Настройки» всегда внизу меню").accessibilityLabel(Text("«Настройки» всегда внизу меню"))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18).padding(.vertical, 7)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ControlGroup {
                        moveButton("Выше", "chevron.up", -1, .upArrow)
                        moveButton("Ниже", "chevron.down", 1, .downArrow)
                    }
                    .fixedSize()
                    Spacer(minLength: 8)
                    Button("Готово", action: onClose).keyboardShortcut(.defaultAction)
                }
                Button("Вернуть как было") { reset() }.disabled(layout == SidebarLayout())
                    .buttonStyle(.hitLink)
                    .help("Показать всё скрытое, вернуть обычные группы, порядок, названия, значки и раскрыть группы")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .onExitCommand(perform: onClose)
    }

    /// «Вид меню»: готовые раскладки, размер строк, значки, счётчики, заголовки, новая группа, закрепить профиль или документ.
    private func lookMenu(_ layout: SidebarLayout) -> some View {
        Menu {
            Section("Раскладка") {
                ForEach(SidebarLayout.Preset.allCases) { p in Button(p.title) { apply(p) }.disabled(layout == p.layout) }
            }
            Picker("Размер строк", selection: Binding(get: { SidebarLayout.current.density }, set: { v in SidebarLayout.edit { $0.density = v } })) {
                Text("По высоте окна").tag(String?.none)
                ForEach(SidebarLayout.Density.allCases) { d in Text(verbatim: d.title).tag(String?.some(d.rawValue)) }
            }
            Toggle("Цветные значки", isOn: flag(\.mono))
            Toggle("Счётчики справа", isOn: flag(\.noCounts))
            Toggle("Заголовки групп", isOn: flag(\.rules))
            Divider()
            Button("Новая группа") { SidebarLayout.newGroup() }.disabled(layout.own.count >= SidebarLayout.Block.ownAll.count)
            Menu("Закрепить профиль") {
                ForEach(Self.pinnable(BrowserApp.shared.profiles.profiles)) { p in
                    Button(p.name) { SidebarLayout.edit { $0.pin(.init(kind: .profile, ref: p.id, title: p.name)) } }
                }
            }
            Menu("Закрепить документ") {
                ForEach(Array(DocStore.shared.list().prefix(Self.pinChoices))) { d in
                    Button(d.title) { SidebarLayout.edit { $0.pin(.init(kind: .doc, ref: d.id, title: d.title)) } }
                }
            }
        } label: {
            Label("Вид меню", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Раскладки, размер строк, значки, счётчики, свои группы, избранное")
        .accessibilityLabel(Text("Вид меню"))
    }

    /// Сколько профилей и документов предлагать в «Закрепить…»: длинный список в меню не листают — остальное есть в ⌘K.
    static let pinChoices = 30
    /// Профили для «Закрепить профиль»: действующие, закреплённые в таблице — первыми, дальше по имени.
    static func pinnable(_ all: [Profile]) -> [Profile] {
        Array(all.filter { $0.state == .active }
            .sorted { ($0.pinned ? 0 : 1, $0.name.lowercased()) < ($1.pinned ? 0 : 1, $1.name.lowercased()) }
            .prefix(pinChoices))
    }

    /// Выключатель «наоборот»: в записи лежит «без цвета», «без счётчиков», «без заголовков».
    private func flag(_ key: WritableKeyPath<SidebarLayout, Bool>) -> Binding<Bool> {
        Binding(get: { !SidebarLayout.current[keyPath: key] }, set: { on in SidebarLayout.edit { $0[keyPath: key] = !on } })
    }

    private func apply(_ p: SidebarLayout.Preset) {
        let old = SidebarLayout.current
        SidebarLayout.current = p.layout
        UndoCenter.offer(String(localized: "Раскладка меню: \(p.title)"), actionName: String(localized: "смена раскладки меню"), profiles: []) { SidebarLayout.current = old }
    }

    static func eyeTitle(shown: Bool) -> String { shown ? String(localized: "Скрыть из меню") : String(localized: "Показать в меню") }

    @ViewBuilder private func row(_ line: SidebarLayout.Line, _ layout: SidebarLayout) -> some View {
        let item = line.item
        let visible = item.map { layout.shows($0) } ?? true
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
            switch line {
            case .block(let b):
                if model.renaming == .menu(b.nameKey) {
                    SidebarRenameField(initial: layout.title(b)) { t in SidebarLayout.edit { $0.setName(t, for: b.nameKey, usual: b.title) } }
                } else {
                    Text(verbatim: b == .main ? String(localized: "Верх меню") : layout.title(b)).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                }
            case .item(let i, _):
                Label {
                    if model.renaming == .menu(i.id) {
                        SidebarRenameField(initial: layout.title(i)) { t in SidebarLayout.edit { $0.setName(t, for: i.id, usual: i.title) } }
                    } else {
                        Text(verbatim: layout.title(i)).lineLimit(1)
                    }
                } icon: {
                    if layout.mono { Image(systemName: layout.symbol(i)).symbolVariant(.fill) }
                    else { Image(systemName: layout.symbol(i)).symbolVariant(.fill).foregroundStyle(layout.tint(i)) }
                }
                .padding(.leading, 6)
            }
            Spacer(minLength: 6)
            if let item { eye(item, visible) }
        }
        .opacity(visible ? 1 : 0.45)
        .frame(minHeight: 22)
    }

    /// Глазок: у «Главной» и «Всех профилей» вместо него замок.
    @ViewBuilder private func eye(_ i: SidebarLayout.Item, _ visible: Bool) -> some View {
        if SidebarLayout.canHide(i) {
            let title = Self.eyeTitle(shown: visible)
            Button { shown(i).wrappedValue.toggle() } label: { Image(systemName: visible ? "eye" : "eye.slash").imageScale(.small) }
                .buttonStyle(.hitBorderless)
                .help(Text(verbatim: title))
                .accessibilityLabel(Text(verbatim: "\(title): \(i.title)"))
        } else {
            Image(systemName: "lock").font(.caption).foregroundStyle(.tertiary)
                .help("Этот пункт в меню всегда: без него к профилям не попасть")
                .accessibilityLabel(Text("Этот пункт в меню всегда: без него к профилям не попасть"))
        }
    }

    private func shown(_ i: SidebarLayout.Item) -> Binding<Bool> {
        Binding(get: { SidebarLayout.current.shows(i) }, set: { on in
            var l = SidebarLayout.current
            l.set(i, shown: on)
            SidebarLayout.current = l
        })
    }

    private func step(_ line: SidebarLayout.Line, _ by: Int) {
        guard let l = SidebarLayout.current.stepped(line, by: by, chats: SidebarLayout.chats.count) else { return }
        SidebarLayout.current = l
        selected = line
    }

    /// Порядок с клавиатуры (⌥⌘↑ и ⌥⌘↓) — как в окне «Этапы».
    private func moveButton(_ title: LocalizedStringKey, _ image: String, _ by: Int, _ key: KeyEquivalent) -> some View {
        Button { if let selected { step(selected, by) } } label: { Label(title, systemImage: image).labelStyle(.iconOnly) }
            .keyboardShortcut(key, modifiers: [.command, .option])
            .disabled(selected.flatMap { SidebarLayout.current.stepped($0, by: by, chats: SidebarLayout.chats.count) } == nil)
            .help("Щёлкните по строке и передвиньте её (⌥⌘↑, ⌥⌘↓) или перетащите мышью")
    }

    private func reset() {
        let old = SidebarLayout.current
        SidebarLayout.current = SidebarLayout()
        UndoCenter.offer(String(localized: "Боковое меню — как было"), actionName: String(localized: "возврат обычного меню"), profiles: []) { SidebarLayout.current = old }
    }
}

/// «Настройки» — последняя строка меню, прижата к низу: не прокручивается, не скрывается и не переставляется.
struct SidebarSettingsRow: View {
    @ObservedObject var model: ControlCenterModel
    @State private var hovered = false

    var body: some View {
        let on = model.pane == .settings
        Button { model.sidebarSelection = .pane(.settings) } label: {
            Label { Text(verbatim: ControlPane.settings.title).lineLimit(1) } icon: { Image(systemName: ControlPane.settings.systemImage).foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(on ? Color.primary.opacity(0.12) : hovered ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.hitPlain)
        .onHover { hovered = $0 }
        .help("Настройки Kaban (⌘,)")
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu { Button("Настроить меню…") { model.customizing = true } }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

/// Тонкая черта между группами меню вместо заголовков (вид «Как в Desk»); правой кнопкой — действия группы.
struct SidebarBlockRule: View {
    let block: SidebarLayout.Block
    var body: some View {
        let l = SidebarLayout.current
        let open = !l.isCollapsed(block)
        let renaming = ControlCenter.model.renaming == .menu(block.nameKey)
        HStack(spacing: 6) {
            if renaming {
                SidebarRenameField(initial: l.title(block)) { t in SidebarLayout.edit { $0.setName(t, for: block.nameKey, usual: block.title) } }
            } else if !open || block.isOwn || block == .pins {   // у свёрнутой и у своей группы черта подписана: иначе непонятно, что это
                Text(verbatim: l.title(block)).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                if !open { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary).accessibilityHidden(true) }
            }
            VStack { Divider() }
        }
        .frame(minHeight: open && !renaming && !block.isOwn && block != .pins ? 5 : 16)
        .contentShape(Rectangle())
        .onTapGesture { if !open { SidebarLayout.edit { $0.set(block, collapsed: false) } } }
        .contextMenu { SidebarBlockItems(block: block) }
        .selectionDisabled()
        .accessibilityLabel(Text(verbatim: l.title(block)))
        .accessibilityAction(named: Text(open ? "Свернуть группу" : "Раскрыть группу")) { SidebarLayout.edit { $0.set(block, collapsed: open) } }
    }
}
