import AppKit
import SwiftUI

/// «Главная» с таблицей: сверху полоса из блоков (`HomeHeader`), ниже — та же таблица, что в разделе «Все профили»
/// (`ProfilesDashboard`, общая модель). Второй таблицы нет.
///
/// Поиск и фильтр у «Главной» свои и временные: пришёл на «Главную» — видны все профили, ушёл — «Все профили» такие,
/// какими их оставили. «Все напоминания» — часть «Главной»: вернулись из них — отбор на месте.
/// Сортировка общая: это порядок одной и той же таблицы.
@MainActor
enum HomeTable {
    /// Таблица сейчас показана на «Главной».
    private(set) static var isOn = false
    /// Таблица занимает всю «Главную» (набор «Только профили»), а не стоит блоком на странице.
    private(set) static var full = false
    /// Отбор таблицы-блока («Закреплённые»); у полной таблицы — пустой.
    private static var scope = ProfileQuickFilter()
    /// Поиск и фильтр «Всех профилей» на время «Главной».
    private(set) static var saved: (filter: ProfileQuickFilter, query: String) = (ProfileQuickFilter(), "")
    /// Отбор и раскрытый список самой «Главной», пока на ней открыты «Все напоминания».
    private static var own: (filter: ProfileQuickFilter, query: String, opened: HomeBlock?)?

    /// `returning` — таблица уходит на время: «Главная» осталась, поверх неё «Все напоминания».
    static func sync(_ on: Bool, returning: Bool, full whole: Bool = true, scope filter: ProfileQuickFilter = ProfileQuickFilter()) {
        if on {
            // Таблицу-блок сменили на полную или наоборот, поменяли «какие профили» — отбор ставится заново.
            if isOn, full != whole || scope != filter { own = nil; leave() }
            (full, scope) = (whole, filter)
            enter()
            return
        }
        let m = ProfilesWindow.model
        if !returning { own = nil } else if isOn { own = (m.quickFilter, m.query, HomeCursor.shared.opened) }
        leave()
    }

    private static func enter() {
        guard !isOn else { return }
        let m = ProfilesWindow.model
        if ProfileAttention.active { ProfileAttention.shared.leave() }
        m.leaveList()
        if m.section != .all { m.section = .all }
        // «Все закреплённые» — отбор на один раз, за «Всеми профилями» он не числится (`leavePinned`).
        let once = (m.quickFilter == ProfileQuickFilter(pinned: true) || HomeIdle.shownByHome && HomeIdle.matches(m.quickFilter)) && !m.remembersView
        HomeIdle.shownByHome = false
        saved = (once ? ProfileQuickFilter() : m.quickFilter, m.query)
        put(own?.filter ?? scope, own?.query ?? "")
        if HomeCursor.shared.opened != own?.opened { HomeCursor.shared.opened = own?.opened }
        own = nil
        isOn = true
    }

    static func leave() {
        guard isOn else { return }
        isOn = false
        full = false
        if HomeCursor.shared.opened != nil { HomeCursor.shared.opened = nil }
        put(allFilter, saved.query)
    }

    /// Фильтр «Всех профилей», пока открыта «Главная». Из записи, а не из памяти: тег или список могли переименовать отсюда же.
    static var allFilter: ProfileQuickFilter { ProfilesWindow.model.remembersView ? ProfileViewMemory.load(.all).filter : saved.filter }

    private static func put(_ filter: ProfileQuickFilter, _ query: String) {
        let m = ProfilesWindow.model
        m.recallingView = true
        if m.query != query { m.query = query }
        if m.quickFilter != filter { m.quickFilter = filter }
        m.recallingView = false
    }

    /// На «Главной» попросили группу, архив, свой список или «Требует внимания» — это уже раздел «Профили».
    static func giveWay() {
        guard isOn else { return }
        PultHistory.shared.step {
            leave()
            ControlCenter.model.pane = .profiles
        }
    }

    /// Отобрать в таблице под полосой; ещё раз — снова все.
    static func toggle(_ filter: ProfileQuickFilter) {
        let m = ProfilesWindow.model
        m.query = ""
        m.quickFilter = m.quickFilter == filter ? ProfileQuickFilter() : filter
    }

    /// Показать профиль в таблице под плитками и открыть его карточку.
    static func show(_ id: UUID) {
        ProfilesWindow.model.focus(id)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let t = ControlCenter.window.flatMap(grid), let row = t.grid?.rows.firstIndex(where: { $0.id == id }) else { return }
                t.scrollRowToVisible(row)
            }
        }
    }

    static func grid(_ w: NSWindow) -> ProfileGridTableView? {
        // Простой обход. Прежнее `subviews.lazy.compactMap(find).first` вызывало `find` для найденной ветки дважды на
        // каждом уровне (поиск начала и чтение значения) — на глубине окна пульта это миллионы вызовов и секунды (L4).
        func find(_ v: NSView) -> ProfileGridTableView? {
            if let t = v as? ProfileGridTableView { return t }
            for s in v.subviews { if let t = find(s) { return t } }
            return nil
        }
        return w.contentView.flatMap(find)
    }
}

/// Высота строк таблицы профилей — на «Главной» и во «Всех профилях» одна.
enum ProfileRowSize: String, CaseIterable, Identifiable {
    case usual, roomy
    var id: String { rawValue }
    static let key = "profiles.table.rows"

    var title: String { self == .usual ? String(localized: "Обычные") : String(localized: "Просторные") }
    @MainActor var height: CGFloat { self == .usual ? ProfilesDashboard.rowHeight : 34 }

    @MainActor static var current: ProfileRowSize {
        get { BrowserApp.shared.database.setting(key).flatMap(ProfileRowSize.init(rawValue:)) ?? .usual }
        set {
            BrowserApp.shared.database.setSetting(key, newValue == .usual ? nil : newValue.rawValue)
            ProfilesWindow.model.tick += 1
            ControlCenter.model.tick += 1
        }
    }
}

/// Что стоит плитками над таблицей: один набор за раз и не больше двух рядов — остальное место у таблицы.
@MainActor
struct HomeStrip {
    nonisolated static let tileMin: CGFloat = 154, spacing: CGFloat = 8, side: CGFloat = 14
    static let tileHeight: CGFloat = 42
    /// С такой высоты раздела плиткам отдаётся второй ряд.
    nonisolated static let tallFrom: CGFloat = 640
    /// Строк в раскрытых «Делах» и «Новом».
    static let listLimit = 3

    /// Рядом с открытой карточкой в небольшом окне плиток всё равно две в ряд: одна во всю ширину — пустая полоса.
    nonisolated static func columns(_ width: CGFloat) -> Int { max(width >= 300 ? 2 : 1, Int((width - 2 * side + spacing) / (tileMin + spacing))) }

    /// Наборы, которые есть чем заполнить. Больше одного — в заголовке переключатель.
    var tabs: [HomeBlock] = []
    var block: HomeBlock?
    var tiles: [Profile] = []
    /// Сколько в наборе не поместилось.
    var more = 0
    /// К закреплённым добавлены недавние.
    var mixed = false

    init(_ d: HomeData, layout: HomeLayout, columns: Int, tall: Bool) {
        // Профилей мало — все они и так в таблице под рукой: плитками только закреплённые.
        let pinned = d.quiet ? d.all.filter(\.pinned) : d.pinned
        let sets: [HomeBlock: (list: [Profile], total: Int)] = [
            .pinned: (pinned, d.quiet ? pinned.count : d.pinnedTotal), .open: (d.open, d.openTotal), .recent: (d.recent, d.recent.count),
        ]
        tabs = layout.blocks.filter { sets[$0]?.list.isEmpty == false && layout.shows($0, table: true) }
        if tabs.isEmpty, layout.shows(.pinned, table: true), !d.recent.isEmpty { tabs = [.recent] }   // закреплённых нет — недавние
        block = tabs.first { $0.rawValue == layout.tab } ?? tabs.first
        guard let block, let set = sets[block] else { return }
        let room = columns * (tall || columns < 3 ? 2 : 1)
        tiles = Array(set.list.prefix(room))
        more = set.total - tiles.count
        // Закреплённых пока мало — рядом недавние: закрепил первый профиль, а остальные плитки не пропали.
        if block == .pinned, tabs.count == 1, more <= 0, tiles.count < room {
            let near = d.recent.filter { p in !tiles.contains { $0.id == p.id } }.prefix(room - tiles.count)
            mixed = !near.isEmpty
            tiles += near
        }
    }

    /// Строки для клавиатуры — в том же порядке, что на экране.
    static func rows(_ strip: HomeStrip, folded: Bool, columns: Int, tasks: [UUID], news: [String], idle: [Int] = []) -> [HomeCursor.Row] {
        var out: [HomeCursor.Row] = []
        if let b = strip.block, !folded {
            out += HomeCursor.grid(strip.tiles.map { HomeSpot(block: b.rawValue, kind: .profile($0.id)) }, columns)
        }
        out += tasks.map { HomeCursor.Row(spots: [HomeSpot(block: HomeBlock.tasks.rawValue, kind: .task($0))]) }
        out += news.map { HomeCursor.Row(spots: [HomeSpot(block: HomeBlock.news.rawValue, kind: .news($0))]) }
        out += idle.map { HomeCursor.Row(spots: [HomeSpot(block: HomeBlock.stale.rawValue, kind: .idle($0))]) }
        return out
    }
}

/// Полоса «Главной» над таблицей: плитки, справа — «Требует внимания», «Дела» и «Новое» со счётчиками.
struct HomeHeader: View {
    /// Смена данных пульта (`ControlCenterModel.tick`).
    let tick: Int
    /// Таблица сейчас отобрана этой же полосой.
    let attentionOn: Bool
    @ObservedObject private var feed = HomeFeed.shared
    @ObservedObject private var cursor = HomeCursor.shared
    /// Столбцов в плитках этой полосы — по её собственной ширине. Общее число (`HomeCursor.stripColumns`) нужно
    /// стрелкам; раскладка от него не зависит, иначе две полосы разной ширины спорили бы за него без конца.
    @State private var columns: Int?
    private var reminders: ProfileReminders { .shared }
    private var inbox: InboxModel { .shared }

    private struct Facts {
        var data: HomeData, layout: HomeLayout, strip: HomeStrip
        var attention = 0, due: [ProfileReminder] = [], overdue = 0, later = 0, news: [InboxRow] = [], idle7 = 0, idle30 = 0
        var isEmpty: Bool { strip.block == nil && attention == 0 && due.isEmpty && later == 0 && news.isEmpty && idle7 == 0 }
    }

    private var facts: Facts {
        let d = HomeData.current(), layout = HomeLayout.current
        var f = Facts(data: d, layout: layout, strip: HomeStrip(d, layout: layout, columns: columns ?? cursor.stripColumns, tall: cursor.tall))
        if layout.shows(.tasks, table: true) {
            let t = reminders.today
            f.attention = ProfileHealthBook.shared.attentionCount
            f.due = t.overdue + t.today
            f.overdue = t.overdue.count
            f.later = t.later.count
        }
        if layout.shows(.news, table: true), inbox.enabled { f.news = inbox.rows }
        if !d.quiet, layout.shows(.stale, table: true) { (f.idle7, f.idle30) = (d.idle7, d.idle30) }
        return f
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            // От девяти профилей и без копии 14 дней: мягкая строка, прячется. Раскрыт список («Дела» и другие) —
            // место нужно таблице, строка вернётся, когда список свернут.
            // Последнее дело сделали — списка уже нет, хотя «раскрыто» ещё числится: строка возвращается.
            let f = facts
            if !Self.listShown(cursor.opened, due: f.due.count, idle7: f.idle7, news: f.news.count) { BackupReminderLine() }
        }
    }

    private func fit(_ width: CGFloat) {
        let n = HomeStrip.columns(width)
        if columns != n { columns = n }
        cursor.fit(width: width)
    }

    /// Нарисован ли раскрытый список (те же условия, что в `opened`): раскрытый блок мог опустеть.
    static func listShown(_ opened: HomeBlock?, due: Int, idle7: Int, news: Int) -> Bool {
        switch opened {
        case .tasks: due > 0
        case .stale: idle7 > 0
        case .news: news > 0
        default: false
        }
    }

    @ViewBuilder private var header: some View {
        let f = facts
        if !f.isEmpty {
            let at = cursor.active ? HomeCursor.place(cursor.spot, in: HomeCursor.currentRows(width: cursor.width)) : nil
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    ViewThatFits(in: .horizontal) { ForEach(0..<3) { line(f, tight: $0) } }
                        .frame(height: 28)
                    TimelineView(.periodic(from: .now, by: 60)) { time in
                        VStack(alignment: .leading, spacing: 6) {
                            if !f.layout.folded, let b = f.strip.block { tiles(f, b, time.date, at) }
                            opened(f, time.date, at)
                        }
                    }
                }
                .padding(.horizontal, HomeStrip.side).padding(.top, 6).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Ширина — целыми точками: на перерисовке она «дрожит» в последнем знаке (945.0000000000002), и мерка
                // срабатывала заново. Две полосы разной ширины (второй вид пульта) тогда по очереди переписывали общее
                // число столбцов, перерисовывая друг друга, пока AppKit не бросал исключение о проходах ограничений.
                .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { fit($0) }
                Divider()
            }
        }
    }

    // MARK: Заголовок

    /// `tight` — насколько тесно: 1 — значки без слов, 2 — ещё и без ссылок.
    private func line(_ f: Facts, tight: Int) -> some View {
        HStack(spacing: tight == 0 ? 8 : 4) {
            if let b = f.strip.block { tabs(f.strip.tabs, b, mixed: f.strip.mixed) }
            if tight < 2, f.strip.more > 0, !f.layout.folded, let b = f.strip.block, b != .recent {
                Button("Ещё \(f.strip.more)") { more(b) }.buttonStyle(.hitLink)
                    .help(b == .pinned ? "Показать в таблице все закреплённые" : "Показать все открытые профили")
            }
            Spacer(minLength: 4)
            if tight < 2, cursor.opened == .tasks, !f.due.isEmpty { Button("Все напоминания") { ControlCenter.model.showReminders() }.buttonStyle(.hitLink) }
            if tight < 2, cursor.opened == .news, !f.news.isEmpty { Button("Все входящие") { ControlCenter.show(.inbox) }.buttonStyle(.hitLink) }
            ForEach(f.layout.blocks.filter { $0 == .tasks || $0 == .news || $0 == .stale }) { b in
                switch b { case .tasks: tasks(f, tight); case .news: news(f, tight); default: idle(f, tight) }
            }
            if f.strip.block != nil {
                Button { fold(!f.layout.folded) } label: { Image(systemName: f.layout.folded ? "chevron.down" : "chevron.up") }
                    .buttonStyle(.hitBorderless)
                    .help(f.layout.folded ? "Показать плитки" : "Свернуть плитки")
                    .accessibilityLabel(f.layout.folded ? Text("Показать плитки") : Text("Свернуть плитки"))
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private func tasks(_ f: Facts, _ tight: Int) -> some View {
        if f.attention > 0 {
            HomeChip(title: String(localized: "Требует внимания"), symbol: "exclamationmark.triangle.fill", count: f.attention, tint: .orange, on: attentionOn, wordless: tight > 0) {
                HomeTable.toggle(ProfileQuickFilter(attention: true))
            }
            .help("Показать в таблице только их")
        }
        if !f.due.isEmpty || f.later > 0 {
            HomeChip(title: HomeBlock.tasks.title(quiet: false), symbol: "checklist", count: f.due.count, tint: f.overdue > 0 ? .red : .secondary,
                     on: cursor.opened == .tasks && !f.due.isEmpty, wordless: tight > 0) {
                if f.due.isEmpty { ControlCenter.model.showReminders() } else { toggle(.tasks) }
            }
            .help(f.due.isEmpty ? "На сегодня дел нет. Показать все напоминания" : "Просроченные и сегодняшние напоминания")
        }
    }

    @ViewBuilder private func news(_ f: Facts, _ tight: Int) -> some View {
        if !f.news.isEmpty {
            HomeChip(title: HomeBlock.news.title(quiet: false), symbol: "tray.and.arrow.down", count: f.news.count, tint: .accentColor,
                     on: cursor.opened == .news, wordless: tight > 0) { toggle(.news) }
                .help("Где новые сообщения")
        }
    }

    @ViewBuilder private func idle(_ f: Facts, _ tight: Int) -> some View {
        if f.idle7 > 0 {
            HomeChip(title: HomeBlock.stale.title(quiet: false), symbol: "clock.arrow.circlepath", count: f.idle7, tint: .secondary,
                     on: cursor.opened == .stale, wordless: tight > 0) { toggle(.stale) }
                .help("Профили, которые давно не запускали")
        }
    }

    @ViewBuilder private func tabs(_ all: [HomeBlock], _ now: HomeBlock, mixed: Bool) -> some View {
        if all.count == 1 {
            Text(verbatim: mixed ? String(localized: "Закреплённые и недавние") : now.title(quiet: false)).font(.headline).accessibilityAddTraits(.isHeader)
        } else {
            HStack(spacing: 10) {
                ForEach(all) { b in
                    Button { change { $0.tab = b.rawValue; $0.folded = false } } label: {
                        Text(verbatim: b.title(quiet: false)).font(.headline).foregroundStyle(b == now ? .primary : .tertiary)
                    }
                    .buttonStyle(.hitPlain)
                    .accessibilityAddTraits(b == now ? .isSelected : [])
                }
            }
        }
    }

    private func more(_ b: HomeBlock) {
        if b == .pinned { HomeTable.toggle(ProfileQuickFilter(pinned: true)) } else { ControlCenter.model.showRunning() }
    }
    private func toggle(_ b: HomeBlock) { cursor.opened = cursor.opened == b ? nil : b }
    private func fold(_ on: Bool) { change { $0.folded = on } }
    private func change(_ c: (inout HomeLayout) -> Void) { var l = HomeLayout.current; c(&l); HomeLayout.current = l }

    // MARK: Содержимое

    private func tiles(_ f: Facts, _ b: HomeBlock, _ now: Date, _ at: HomeSpot?) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: HomeStrip.spacing), count: cursor.stripColumns), alignment: .leading, spacing: HomeStrip.spacing) {
            ForEach(f.strip.tiles) {
                HomeProfileButton(profile: $0, isOpen: f.data.running.contains($0.id), tile: true, now: now, key: f.data.keys[$0.id], compact: true)
                    .homeSpot(HomeSpot(block: b.rawValue, kind: .profile($0.id)), at: at, radius: 8)
            }
        }
    }

    @ViewBuilder private func opened(_ f: Facts, _ now: Date, _ at: HomeSpot?) -> some View {
        let shown = Self.listShown(cursor.opened, due: f.due.count, idle7: f.idle7, news: f.news.count)
        if !shown {
            EmptyView()
        } else if cursor.opened == .tasks {
            HomeCard(Array(f.due.prefix(HomeStrip.listLimit))) { r in
                HomeTaskRow(reminder: r, late: f.due.prefix(f.overdue).contains { $0.id == r.id }, compact: true)
                    .homeSpot(HomeSpot(block: HomeBlock.tasks.rawValue, kind: .task(r.id)), at: at, radius: 8)
            }
        } else if cursor.opened == .stale {
            HomeIdleCard(idle7: f.idle7, idle30: f.idle30, compact: true, at: at, radius: 8)
        } else if cursor.opened == .news {
            HomeCard(Array(f.news.prefix(HomeStrip.listLimit))) {
                HomeNewsRow(row: $0, now: now, compact: true).homeSpot(HomeSpot(block: HomeBlock.news.rawValue, kind: .news($0.id)), at: at, radius: 8)
            }
        }
    }
}

/// «Настроить» в панели инструментов: полоса над таблицей бывает и пустой, а кнопка есть всегда.
struct HomeCustomizeButton: View {
    @State private var customizing = false

    var body: some View {
        Button { customizing = true } label: { Label("Настроить «Главную»", systemImage: "slider.horizontal.3") }
            .help("Настроить «Главную»")
            .popover(isPresented: $customizing, arrowEdge: .bottom) { HomeCustomizer(quiet: PultScale.isQuiet(PultScale.count)) }
    }
}

/// Счётчик в полосе «Главной»: щелчок раскрывает список под ним или отбирает строки таблицы.
struct HomeChip: View {
    let title: String
    let symbol: String
    let count: Int
    let tint: Color
    let on: Bool
    let wordless: Bool
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(tint).imageScale(.small)
                if !wordless { Text(verbatim: title) }
                if count > 0 { Text(verbatim: String(count)).monospacedDigit().foregroundStyle(wordless ? .primary : .secondary) }
            }
            .font(.callout)
            .padding(.horizontal, 9).frame(height: 24)
            .background(on ? Color.accentColor.opacity(0.2) : Color.primary.opacity(over ? 0.1 : 0.055), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.hitPlain)
        .onHover { over = $0 }
        .fixedSize()
        .accessibilityLabel(Text(verbatim: count > 0 ? "\(title), \(count)" : title))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// Строки таблицы профилей и «Главной» для вкладки настроек «Вид».
struct HomeLookRows: View {
    @ObservedObject private var model = ControlCenter.model
    @State private var customizing = false

    var body: some View {
        let _ = model.tick
        SettingRow("Строки таблицы", "Высота строк в таблице профилей — на «Главной» и во «Всех профилях».") {
            ProfileRowSizePicker().labelsHidden().fixedSize()
        }
        SettingRow("Таблица и блоки «Главной»", "Какие блоки стоят на «Главной», в каком порядке и каким видом.") {
            Button("Настроить…") { customizing = true }
                .popover(isPresented: $customizing, arrowEdge: .bottom) { HomeCustomizer(quiet: PultScale.isQuiet(PultScale.count), rowSize: false) }
        }
    }
}

struct ProfileRowSizePicker: View {
    var body: some View {
        Picker("Строки таблицы", selection: Binding(get: { ProfileRowSize.current }, set: { ProfileRowSize.current = $0 })) {
            ForEach(ProfileRowSize.allCases) { Text(verbatim: $0.title).tag($0) }
        }
    }
}
