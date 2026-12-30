import SwiftUI

/// «Главная»: закреплённые и недавние профили, дела и новое. Щелчок открывает профиль или выводит его окно вперёд,
/// правая кнопка — то же меню, что у строки таблицы. Пустых блоков нет.
struct HomePane: View {
    @ObservedObject var model: ControlCenterModel

    @Environment(\.nativePultBar) private var nativeBar
    @State private var locked = HomeLock.isLocked()

    var body: some View {
        Group {
            if locked {
                HomeLockedView().paneTop(.today, .none)
            } else if model.remindersShown {
                TodayPane(reminders: .shared, back: nativeBar ? nil : { PultHistory.shared.leaveReminders() })
                    .paneTop(.today, nativeBar ? PaneTop(items: [.button(String(localized: "Главная"), symbol: "chevron.left",
                                                          help: String(localized: "Вернуться на «Главную»")) { PultHistory.shared.leaveReminders() }]) : .none)
            } else {
                HomeView.section(tick: model.tick)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kabanLockChanged)) { _ in locked = HomeLock.isLocked() }
    }
}

struct HomeView: View {
    /// Смена данных пульта (`ControlCenterModel.tick`): по ней «Главная» и перерисовывается.
    let tick: Int
    @ObservedObject private var reminders = ProfileReminders.shared
    @ObservedObject private var inbox = InboxModel.shared
    @ObservedObject private var cursor = HomeCursor.shared
    @ObservedObject private var docs = DocStore.shared
    @ObservedObject private var mail = HomeMail.shared
    @ObservedObject private var notes = NoteStore.shared
    @State private var customizing = false
    /// Размер раздела: от ширины — поля и число плиток в ряду, от высоты — таблица «по высоте окна».
    /// Начинает с размера прошлого показа: иначе страница при каждом входе строилась дважды — под размер «на глаз»
    /// и сразу заново под настоящий (замер H7: лишние 60–90 мс работы после первого кадра).
    @State private var outer = HomeView.lastOuter
    private static var lastOuter = CGSize(width: 900, height: 700)

    var body: some View { page }

    /// Кнопки и инспектор принадлежат окну. Между входами остаётся только страница.
    static func section(tick: Int) -> some View {
        PaneBody(.today) { HomeView(tick: tick) }
            .modifier(HomeProfileCard(on: HomeLayout.current.tableBlock))
            .paneTop(.today, Self.top)
    }

    static var top: PaneTop {
        PaneTop(items: [
            .button(String(localized: "Найти"), symbol: "magnifyingglass", help: String(localized: "Найти профиль, вкладку или команду (⌘K)")) { QuickOpen.toggle() },
            .button(String(localized: "Новый профиль"), symbol: "plus", help: String(localized: "Новый профиль (⌘N)")) { ControlCenterMenus.newProfile() },
        ])
    }

    /// Всё, что нужно блоку для рисунка.
    private struct Ctx {
        var d: HomeData, layout: HomeLayout, now: Date, at: HomeSpot?
        /// Блоки, которые сейчас стоят на странице, сверху вниз.
        var visible: [HomeBlock]
        var viewport: CGFloat
        /// Сколько места над блоками занято плашкой о копии и рядом плиток — таблице профилей достаётся остальное.
        var above: CGFloat = 0
    }

    private var page: some View {
        let d = HomeData.current(), layout = HomeLayout.current
        let side = HomeGrid.side(outer.width), width = HomeGrid.content(outer.width)
        let t = reminders.today
        let visible = HomeCursor.visible(d, layout: layout, tasks: ProfileHealthBook.shared.attentionCount > 0 || !t.overdue.isEmpty || !t.today.isEmpty || !t.later.isEmpty,
                                         news: inbox.enabled && !inbox.rows.isEmpty)
        let at = cursor.active ? HomeCursor.place(cursor.spot, in: HomeCursor.currentRows(width: width)) : nil
        let actions = layout.tileActions
        let above = Self.above(actions: actions.count, width: width)
        // Раз в минуту «когда» пересчитывается само.
        return TimelineView(.periodic(from: .now, by: 60)) { time in
            let c = Ctx(d: d, layout: layout, now: time.date, at: at, visible: visible, viewport: outer.height, above: above)
            ScrollViewReader { page in ScrollView {
                VStack(alignment: .leading, spacing: HomeGrid.blockGap) {
                    HomeTitle(now: time.date, narrow: width < 480) { customizing = true }
                    FirstStepsLine(model: ProfilesWindow.model, profiles: PultScale.count, card: true)
                    BackupReminderLine(card: true)
                    if !actions.isEmpty {
                        LazyVGrid(columns: HomeGrid.columns(HomeGrid.tiles(width)), alignment: .leading, spacing: HomeGrid.spacing) {
                            ForEach(actions) { a in
                                HomeActionTile(action: a).homeSpot(HomeSpot(block: HomeSpot.actions, kind: .action(a.rawValue)), at: at, radius: 13)
                                    .contextMenu {
                                        Button("Убрать плитку") { var l = HomeLayout.current; l.set(a, shown: false); HomeLayout.current = l }
                                        Button("Настроить «Главную»…") { customizing = true }
                                    }
                            }
                        }
                    }
                    ForEach(layout.rows(visible, width: width), id: \.self) { row in
                        if row.count == 2 {
                            let w = HomeLayout.halfWidth(width)
                            // Половины гибкие, а не заданной ширины: иначе страница не дала бы окну сузиться.
                            HStack(alignment: .top, spacing: HomeGrid.blockGap) {
                                ForEach(row) { block($0, c, w).frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading) }
                            }
                        } else if let b = row.first {
                            block(b, c, width)
                        }
                    }
                    HomeNext(model: ProfilesWindow.model, profiles: PultScale.count)
                }
                .padding(.horizontal, side).padding(.top, 18).padding(.bottom, 20)
                .frame(maxWidth: HomeGrid.maxWidth + 2 * side, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: cursor.spot) { _, s in if let s { page.scrollTo(s) } }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { s in
            outer = s
            Self.lastOuter = s
            cursor.width = HomeGrid.content(s.width)
        }
        .onAppear { mail.wake() }
        .sheet(isPresented: $customizing) { HomeCustomizer(quiet: d.quiet, sheet: true) }
    }

    /// Высота плашки о копии базы и ряда плиток вместе с промежутками — если они сейчас стоят на странице.
    static func above(actions: Int, width: CGFloat) -> CGFloat {
        let b = BackupCenter.shared
        let line: CGFloat = BackupReminder.shows(profiles: PultScale.count, lastCopy: b.lastCopyAt, hiddenAt: b.reminderHiddenAt, now: b.now()) ? 26 + HomeGrid.blockGap : 0
        guard actions > 0 else { return line }
        let rows = CGFloat((actions + HomeGrid.tiles(width) - 1) / HomeGrid.tiles(width))
        return line + rows * HomeProfileButton.cardHeight + (rows - 1) * HomeGrid.spacing + HomeGrid.blockGap
    }

    // MARK: Блоки

    private func menu(_ b: HomeBlock, _ c: Ctx) -> HomeBlockMenu { HomeBlockMenu(block: b, layout: c.layout, among: c.visible) { customizing = true } }

    @ViewBuilder private func block(_ b: HomeBlock, _ c: Ctx, _ width: CGFloat) -> some View {
        let d = c.d, layout = c.layout, now = c.now, at = c.at
        let title = b.title(quiet: d.quiet, table: false), look = layout.look(b)
        switch b {
        case .pinned:
            HomeBlockView(block: b, title: title, count: d.active, tint: b.tint, help: String(localized: "Все профили"), open: { b.openSection() }, menu: menu(b, c)) {
                if look == .table, d.active == 0 {
                    // Профилей нет совсем — пустую таблицу не рисуем (H4): одна строка «создать», как у карточек.
                    HomeEmptyLine(title: String(localized: "Создать первый профиль")) { ControlCenterMenus.newProfile() }
                } else if look == .table {
                    HomeTableBlock(rows: layout.tableRowCount, viewport: c.viewport, above: c.above)
                        .homeSpot(HomeSpot(block: b.rawValue, kind: .table), at: at, radius: 12)
                } else {
                    let list = d.cards(layout.limit(b))
                    if list.isEmpty {
                        HomeEmptyLine(title: String(localized: "Создать первый профиль")) { ControlCenterMenus.newProfile() }
                    } else if look == .list {
                        HomeCard(list) { HomeProfileButton(profile: $0, isOpen: d.running.contains($0.id), tile: false, now: now, key: d.keys[$0.id])
                            .homeSpot(HomeSpot(block: b.rawValue, kind: .profile($0.id)), at: at, radius: 8) }
                    } else {
                        LazyVGrid(columns: HomeGrid.columns(HomeGrid.tiles(width)), alignment: .leading, spacing: HomeGrid.spacing) {
                            ForEach(list) { HomeProfileButton(profile: $0, isOpen: d.running.contains($0.id), tile: true, now: now, key: d.keys[$0.id])
                                .homeSpot(HomeSpot(block: b.rawValue, kind: .profile($0.id)), at: at, radius: 12) }
                        }
                    }
                }
            }
        case .tasks:
            if look == .folded {
                let t = reminders.today, attention = ProfileHealthBook.shared.attentionCount
                HomeFoldLine(block: b, title: title, count: attention + t.overdue.count + t.today.count,
                             detail: attention > 0 ? String(localized: "требует внимания: \(attention)") : "", menu: menu(b, c))
                    .homeSpot(HomeSpot(block: b.rawValue, kind: .fold), at: at, radius: 12)
            } else {
                tasks(title, layout.limit(b), c)
            }
        case .docs, .sheets:
            let group: DocGroup = b == .sheets ? .sheets : .docs
            let list = HomeFiles.latest(group, limit: layout.limit(b))
            if list.isEmpty {
                HomeQuietLine(block: b, title: title, hint: group == .sheets ? String(localized: "Создать первую таблицу") : String(localized: "Создать первый документ"), menu: menu(b, c)) {
                    HomeFiles.create(group == .sheets ? .sheet : .text)
                }
            } else {
            HomeBlockView(block: b, title: title, count: HomeFiles.count(group), tint: b.tint,
                          help: group == .sheets ? String(localized: "Все таблицы") : String(localized: "Все документы"), open: { b.openSection() }, menu: menu(b, c)) {
                if look == .list {
                    HomeCard(list) { HomeFileRow(card: $0).homeSpot(HomeSpot(block: b.rawValue, kind: .doc($0.id)), at: at, radius: 10) }
                } else {
                    LazyVGrid(columns: HomeGrid.columns(HomeGrid.files(width)), alignment: .leading, spacing: HomeGrid.spacing) {
                        ForEach(list) { card in
                            Group { if look == .preview { HomeFilePreview(card: card) } else { HomeFileCard(card: card) } }
                                .homeSpot(HomeSpot(block: b.rawValue, kind: .doc(card.id)), at: at, radius: 13)
                        }
                    }
                }
            }
            }
        case .notes:
            let list = HomeNotes.recent(layout.limit(b))
            if list.isEmpty {
                HomeQuietLine(block: b, title: title, hint: String(localized: "Создать первую заметку"), menu: menu(b, c)) { NotesHome.new() }
            } else {
            HomeBlockView(block: b, title: title, tint: b.tint, help: String(localized: "Все заметки"), open: { b.openSection() }, menu: menu(b, c)) {
                if look == .list {
                    HomeCard(list) { HomeNoteRow(card: $0, now: now).homeSpot(HomeSpot(block: b.rawValue, kind: .note($0.id)), at: at, radius: 10) }
                } else {
                    LazyVGrid(columns: HomeGrid.columns(HomeGrid.files(width)), alignment: .leading, spacing: HomeGrid.spacing) {
                        ForEach(list) { HomeNoteCard(card: $0, now: now).homeSpot(HomeSpot(block: b.rawValue, kind: .note($0.id)), at: at, radius: 13) }
                    }
                }
            }
            }
        case .mail:
            if mail.boxes == 0 {
                HomeQuietLine(block: b, title: title, hint: String(localized: "Добавить почтовый ящик"), menu: menu(b, c)) { ControlCenter.show(.mail) }
            } else {
            HomeBlockView(block: b, title: title, tint: b.tint, help: String(localized: "Открыть раздел «Почта»"), open: { b.openSection() }, menu: menu(b, c)) {
                if look == .summary {
                    HomeMailSummary(boxes: mail.perBox, unread: mail.unread).homeSpot(HomeSpot(block: b.rawValue, kind: .fold), at: at, radius: 12)
                } else if mail.latest.isEmpty {
                    Text("Писем пока нет").foregroundStyle(.secondary)
                } else {
                    if mail.unread > 0 { Text("Новых писем: \(mail.unread)").font(.callout).foregroundStyle(.secondary) }
                    HomeCard(Array(mail.latest.prefix(layout.limit(b)))) { HomeMailRow(header: $0, now: now).homeSpot(HomeSpot(block: b.rawValue, kind: .mail($0.key)), at: at, radius: 10) }
                }
            }
            }
        case .stale:
            if look == .folded {
                HomeFoldLine(block: b, title: title, count: d.idle7, detail: d.idle30 > 0 ? String(localized: "из них месяц и больше: \(d.idle30)") : "", menu: menu(b, c))
                    .homeSpot(HomeSpot(block: b.rawValue, kind: .fold), at: at, radius: 12)
            } else {
                HomeBlockView(block: b, title: title, tint: b.tint, help: String(localized: "Показать в таблице профили, которые не открывали неделю"), open: { b.openSection() }, menu: menu(b, c)) {
                    HomeIdleCard(idle7: d.idle7, idle30: d.idle30, at: at)
                }
            }
        case .news:
            if look == .folded {
                HomeFoldLine(block: b, title: title, count: inbox.rows.count, menu: menu(b, c))
                    .homeSpot(HomeSpot(block: b.rawValue, kind: .fold), at: at, radius: 12)
            } else {
                HomeBlockView(block: b, title: title, count: inbox.rows.count, tint: b.tint, help: String(localized: "Все входящие"), open: { b.openSection() }, menu: menu(b, c)) {
                    HomeCard(Array(inbox.rows.prefix(layout.limit(b)))) { HomeNewsRow(row: $0, now: now).homeSpot(HomeSpot(block: b.rawValue, kind: .news($0.id)), at: at, radius: 10) }
                }
            }
        case .open, .recent: EmptyView()   // на странице блоков они внутри «Профилей»
        }
    }

    /// «Дела»: сначала то, что сломалось, потом просроченное и сегодняшнее по сроку. Остались только будущие — одна строка.
    @ViewBuilder private func tasks(_ title: String, _ limit: Int, _ c: Ctx) -> some View {
        let t = reminders.today, due = t.overdue + t.today, at = c.at
        let attention = ProfileHealthBook.shared.attentionCount
        HomeBlockView(block: .tasks, title: title, count: attention + due.count, tint: HomeBlock.tasks.tint, help: String(localized: "Все напоминания"),
                      open: { HomeBlock.tasks.openSection() }, menu: menu(.tasks, c)) {
            VStack(spacing: 0) {
                if attention > 0 {
                    Button { ControlCenter.model.sidebarSelection = .attention } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).frame(width: 24)
                            Text("Требует внимания")
                            Spacer(minLength: 8)
                            Text(verbatim: String(attention)).foregroundStyle(.secondary).monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .homeRow()
                    }
                    .buttonStyle(.hitPlain)
                    .homeSpot(HomeSpot(block: HomeBlock.tasks.rawValue, kind: .attention), at: at, radius: 10)
                    if !due.isEmpty { Divider().padding(.leading, 46) }
                }
                ForEach(Array(due.prefix(limit).enumerated()), id: \.element.id) { i, r in
                    if i > 0 { Divider().padding(.leading, 46) }
                    HomeTaskRow(reminder: r, late: i < t.overdue.count)
                        .homeSpot(HomeSpot(block: HomeBlock.tasks.rawValue, kind: .task(r.id)), at: at, radius: 10)
                }
                if attention == 0, due.isEmpty {
                    Text("На сегодня дел нет").foregroundStyle(.secondary).homeRow()
                }
            }
            .homeCard()
        }
    }
}

/// На странице без открытой карточки не создаём разделитель. При первом показе
/// сама страница с таблицей остаётся в PaneShelf и переезжает целиком.
private struct HomeProfileCard: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.modifier(ProfileCardColumn(model: ProfilesWindow.model, deferred: true)) } else { content }
    }
}

/// Строки одного блока на общей подложке.
struct HomeCard<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let row: (Item) -> Row
    init(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) { self.items = items; self.row = row }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                if i > 0 { Divider().padding(.leading, 46) }
                row(item)
            }
        }
        .homeCard()
    }
}

private struct HomeRowLook: ViewModifier {
    let compact: Bool
    @State private var over = false
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, compact ? 8 : 12).padding(.vertical, compact ? 2 : 8)
            .frame(maxWidth: .infinity, minHeight: compact ? 29 : 40, alignment: .leading)
            .background(Color.primary.opacity(over ? 0.05 : 0))
            .contentShape(Rectangle())
            .onHover { over = $0 }
    }
}

extension View {
    func homeRow(compact: Bool = false) -> some View { modifier(HomeRowLook(compact: compact)) }
    /// Подложка списка строк — та же плашка, что у плиток и карточек.
    func homeCard() -> some View { modifier(DocPlate(radius: 12)) }
}

/// Профиль на «Главной»: плиткой (закреплённые) или строкой (открытые и недавние).
struct HomeProfileButton: View {
    let profile: Profile
    let isOpen: Bool
    let tile: Bool
    let now: Date
    /// Номер клавиши ⌥⌘1…9 в меню «Профили».
    var key: Int?
    /// Невысокая плитка над таблицей.
    var compact = false
    @State private var over = false

    /// Высота карточек страницы блоков: плитки действий, профили и документы стоят одной сеткой.
    static let cardHeight: CGFloat = 60
    /// Карточка страницы блоков — на плашке с рамкой; плитка над таблицей — прежняя.
    private var card: Bool { tile && !compact }

    var body: some View {
        Button { ProfilesWindow.model.openAsking([profile.id]) } label: {
            HStack(spacing: compact ? 8 : 10) {
                badge
                if tile {
                    VStack(alignment: .leading, spacing: compact ? 0 : 2) { name; detail }
                    Spacer(minLength: 0)
                } else {
                    name
                    Spacer(minLength: 8)
                    detail.layoutPriority(1)   // в строке — только «когда»: длинное имя уступает, а не выталкивает его за край
                }
            }
            .padding(.horizontal, tile && !compact ? 12 : 8).padding(.vertical, compact ? 0 : tile ? 11 : 5)
            .frame(maxWidth: .infinity, minHeight: compact ? HomeStrip.tileHeight : tile ? Self.cardHeight : 38, alignment: .leading)
            .background(Color.primary.opacity(card ? 0 : over ? 0.09 : tile ? 0.045 : 0), in: RoundedRectangle(cornerRadius: compact ? 8 : tile ? 10 : 7, style: .continuous))
            .modifier(HomePlate(on: card, over: over))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hitPlain)
        .onHover { over = $0 }
        .help(Text(verbatim: profile.name + "\n") + Text(isOpen ? "Показать окно профиля" : "Открыть профиль") + Text(verbatim: key.map { " (⌥⌘\($0))" } ?? ""))
        .contextMenu { HomeProfileMenu(profile: profile, isOpen: isOpen) }
        .accessibilityElement(children: .combine)
    }

    private var badge: some View {
        let color = Color(nsColor: ProfileColorPalette.color(profile.color)), side: CGFloat = tile && !compact ? 36 : 28
        return RoundedRectangle(cornerRadius: side / 4, style: .continuous).fill(color.opacity(0.2))
            .frame(width: side, height: side)
            .overlay { Text(verbatim: profile.icon).font(.system(size: side * 0.52)) }
            .overlay(alignment: .bottomTrailing) {
                if isOpen {
                    Circle().fill(.green).frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5)).offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }

    private var name: some View { Text(verbatim: profile.name).fontWeight(.medium).lineLimit(1) }
    private var detail: some View {
        Text(verbatim: Self.detail(profile, isOpen: isOpen, group: tile && !compact ? profile.groupID.flatMap { ProfileListCache.shared.groupsByID[$0]?.name } : nil, now: now))
            .font(compact ? .caption : .callout).foregroundStyle(.secondary).lineLimit(1)
    }

    /// «Клиенты · 2 ч назад», «Сейчас открыт»; не открывали — только группа или «Ещё не открывали».
    static func detail(_ p: Profile, isOpen: Bool, group: String?, now: Date) -> String {
        let when = isOpen ? String(localized: "Сейчас открыт") : p.lastOpenedAt.map { HomeWhen.text($0, now: now) }
        return group.map { g in when.map { "\(g) · \($0)" } ?? g } ?? when ?? String(localized: "Ещё не открывали")
    }
}

@MainActor
enum HomeWhen {
    private static let format: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        f.dateTimeStyle = .named
        f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "ru")   // язык программы, а не системы
        return f
    }()
    static func text(_ d: Date, now: Date) -> String {
        now.timeIntervalSince(d) < 60 ? String(localized: "только что") : format.localizedString(for: d, relativeTo: now)
    }
}

/// Меню профиля на «Главной» — меню строки таблицы; правка идёт в карточке, поэтому ведёт в «Профили».
struct HomeProfileMenu: View {
    let profile: Profile
    let isOpen: Bool

    var body: some View {
        let entries = ProfileRowMenu.entries(count: 1, archived: false, anyOpen: isOpen, allPinned: profile.pinned)
        ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
            switch e {
            case .showCard: Button("Показать карточку") { if HomeTable.isOn { HomeTable.show(profile.id) } else { ControlCenter.show(.profiles(select: profile.id)) } }
            // Заметка правится в строке таблицы — отсюда её правят в карточке.
            case .more(let items): ProfileRowMenuItem(entry: .more(items.filter { $0 != .note }), ids: [profile.id], model: ProfilesWindow.model)
            default: ProfileRowMenuItem(entry: e, ids: [profile.id], model: ProfilesWindow.model)
            }
        }
    }
}

/// Плашка карточки профиля: рамка и фон как у плиток действий, под указателем чуть темнее.
struct HomePlate: ViewModifier {
    let on: Bool
    let over: Bool
    func body(content: Content) -> some View {
        if on {
            content.modifier(DocPlate(radius: 12, pressed: over))
        } else {
            content
        }
    }
}

/// Дело: кружок — «Сделано», строка — открыть профиль.
struct HomeTaskRow: View {
    let reminder: ProfileReminder
    let late: Bool
    var compact = false

    var body: some View {
        let p = BrowserApp.shared.profiles.profile(reminder.profileID)
        HStack(spacing: 10) {
            IconButton("Сделано", "circle") { ReminderActions.done(reminder.id) }.frame(width: 24)
            Button { ReminderActions.open(reminder.profileID) } label: {
                HStack(spacing: 8) {
                    Text(verbatim: "\(p?.icon ?? "") \(p?.name ?? "")").fontWeight(.medium)
                    Text(verbatim: reminder.text).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    // Просроченному важен день, сегодняшнему — час.
                    Text(reminder.due, format: late ? .dateTime.day().month() : .dateTime.hour().minute())
                        .foregroundStyle(late ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).layoutPriority(1)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.hitPlain)
            .help("Открыть окно профиля")
        }
        .homeRow(compact: compact)
        .contextMenu { ReminderMenuItems(reminder: reminder, showsProfile: true) }
    }
}

struct HomeNewsRow: View {
    let row: InboxRow
    let now: Date
    var compact = false

    var body: some View {
        Button { InboxModel.shared.open(row) } label: {
            HStack(spacing: 10) {
                ProfileIconTile(icon: row.profileIcon, color: row.color, side: 24)
                Text(verbatim: row.profileName).fontWeight(.medium)
                Text(verbatim: row.host).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(verbatim: row.countText).font(.callout.monospacedDigit())
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                Text(verbatim: HomeWhen.text(row.since, now: now)).foregroundStyle(.secondary).frame(minWidth: 84, alignment: .trailing)
            }
            .lineLimit(1)
            .homeRow(compact: compact)
        }
        .buttonStyle(.hitPlain)
        .help("Открыть окно профиля на этой вкладке")
        .accessibilityElement(children: .combine)
    }
}

/// «Настроить»: готовые наборы, какие блоки показывать, их порядок, вид, ширина и сколько карточек в каждом; плитки действий;
/// «Вернуть как было». Блок тянут мышью за строку. Без мыши: стрелки выбирают строку, пробел — показать или скрыть,
/// ⌥⌘↑ и ⌥⌘↓ — выше и ниже; у VoiceOver те же действия названы «Выше» и «Ниже».
struct HomeCustomizer: View {
    let quiet: Bool
    /// В настройках высота строк стоит рядом, второй раз её не показываем.
    var rowSize = true
    /// Листом на «Главной» (с «Готово»), а не окошком у кнопки.
    var sheet = false
    @State private var layout = HomeLayout.current
    @State private var picked: HomeBlock?
    @State private var pickedTile: HomeAction?
    /// Что в списке: блоки или плитки действий.
    @State private var tiles = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let used = HomeBlock.used(quiet: quiet, table: layout.table)
        let blocks = layout.blocks.filter(used.contains)
        let onTiles = tiles && !layout.table
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if sheet { Text("Настройка «Главной»").sheetTitle() } else { Text("Блоки «Главной»").font(.headline) }
                Text(layout.table ? "Галочка — показывать блок над таблицей. Строку можно перетащить." : "Галочка — показывать блок; рядом — вид, ширина и сколько показывать. Строку можно перетащить.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Picker("Готовый набор", selection: Binding(get: { HomePreset.allCases.first { $0.layout == layout } }, set: { p in if let p { set(p.layout) } })) {
                ForEach(HomePreset.allCases) { Text(verbatim: $0.short).tag(Optional($0)) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .help("Готовые наборы: профили карточками, таблица профилей со списками или одна таблица профилей")
            if !layout.table {
                Picker("Что настроить", selection: $tiles) {
                    Text("Блоки").tag(false)
                    Text("Плитки действий").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if onTiles {
                Toggle("Показывать ряд плиток под шапкой", isOn: Binding(get: { layout.tileRow == true }, set: { on in change { $0.setTileRow(on) } }))
                tileList.disabled(layout.tileRow != true)
            } else { blockList(blocks, used) }
            Text(onTiles ? "Обычно плиток нет: всё создаётся кнопкой «+» наверху страницы. Включённые плитки встают рядом под шапкой."
                 : layout.table && !quiet ? "Пустой блок не показывается. Пока закреплённых мало, рядом с ними стоят недавние." : "Блок, которому нечего показать, не занимает места или стоит одной строкой. Вид блока меняется и на самой странице — кнопкой «…» в его заголовке.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if rowSize, layout.table || layout.tableBlock { ProfileRowSizePicker().pickerStyle(.segmented) }
            HStack(spacing: 8) {
                ControlGroup {
                    moveButton("Выше", "chevron.up", -1, .upArrow, blocks, used, onTiles)
                    moveButton("Ниже", "chevron.down", 1, .downArrow, blocks, used, onTiles)
                }
                .fixedSize()
                Button("Вернуть как было") { set(HomeLayout()); picked = nil; pickedTile = nil }
                    .disabled(layout == HomeLayout())
                    .help("Показать все блоки в обычном порядке и обычным видом: профили таблицей по высоте окна")
                Spacer(minLength: 8)
                if sheet { Button("Готово") { dismiss() }.keyboardShortcut(.defaultAction) }
            }
        }
        .padding(16)
        .frame(width: layout.table ? (sheet ? 440 : 380) : 640)
        .onExitCommand { if sheet { dismiss() } }
    }

    static let rowHeight: CGFloat = 28

    private func blockList(_ blocks: [HomeBlock], _ used: [HomeBlock]) -> some View {
        List(selection: $picked) {
            ForEach(blocks) { b in
                row(b, used).tag(b)
                    .accessibilityAction(named: Text("Выше")) { step(b, -1, used) }
                    .accessibilityAction(named: Text("Ниже")) { step(b, 1, used) }
            }
            .onMove { from, to in
                guard let i = from.first, blocks.indices.contains(i) else { return }
                change { $0.move(blocks[i], to: to, among: used) }
                picked = blocks[i]
            }
        }
        .listStyle(.bordered).alternatingRowBackgrounds(.disabled)
        .environment(\.defaultMinListRowHeight, Self.rowHeight)
        .frame(height: CGFloat(blocks.count) * (Self.rowHeight + 4) + 12)
        .onKeyPress(.space) {
            guard let b = picked else { return .ignored }
            change { $0.set(b, shown: !$0.shows(b, table: $0.table), table: $0.table) }
            return .handled
        }
    }

    private var tileList: some View {
        let all = layout.allActions
        return List(selection: $pickedTile) {
            ForEach(all) { a in
                HStack(spacing: 6) {
                    Toggle(isOn: Binding(get: { layout.actions.contains(a) }, set: { on in change { $0.set(a, shown: on) } })) {
                        Label { Text(verbatim: a.title) } icon: { Image(systemName: a.symbol).foregroundStyle(a.tint).frame(width: 20) }
                    }
                    Spacer(minLength: 12)
                    Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).help("Перетащите, чтобы поменять порядок").accessibilityHidden(true)
                }
                .tag(a)
            }
            .onMove { from, to in
                var next = all
                next.move(fromOffsets: from, toOffset: to)
                let shown = layout.actions
                change { $0.setActions(next.filter(shown.contains)) }
            }
        }
        .listStyle(.bordered).alternatingRowBackgrounds(.disabled)
        .environment(\.defaultMinListRowHeight, Self.rowHeight)
        .frame(height: CGFloat(all.count) * (Self.rowHeight + 4) + 12)
        .onKeyPress(.space) {
            guard let a = pickedTile else { return .ignored }
            change { $0.set(a, shown: !$0.actions.contains(a)) }
            return .handled
        }
    }

    private func row(_ b: HomeBlock, _ used: [HomeBlock]) -> some View {
        let shown = layout.shows(b, table: layout.table)
        return HStack(spacing: 6) {
            Toggle(isOn: Binding(get: { shown }, set: { on in change { $0.set(b, shown: on, table: $0.table) } })) {
                Label { Text(verbatim: b.title(quiet: quiet, table: layout.table)).lineLimit(1) } icon: { Image(systemName: b.symbol).foregroundStyle(b.tint).frame(width: 20) }
            }
            Spacer(minLength: 8)
            if !layout.table {
                let look = layout.look(b), wholeTable = b == .pinned && look == .table
                if b.looks.count > 1 {
                    Picker("Вид блока", selection: Binding(get: { look }, set: { l in change { $0.setLook(b, l) } })) {
                        ForEach(b.looks) { Text(verbatim: $0.title(b)).tag($0) }
                    }
                    .labelsHidden().controlSize(.small).fixedSize().frame(width: 190, alignment: .trailing)
                    .help("Вид блока").disabled(!shown)
                }
                Toggle(isOn: Binding(get: { layout.isHalf(b) }, set: { on in change { $0.setHalf(b, on) } })) {
                    Label("В половину ширины", systemImage: "rectangle.split.2x1").labelStyle(.iconOnly)
                }
                .toggleStyle(.button).controlSize(.small)
                .help("В половину ширины: два таких блока подряд встают рядом в широком окне")
                .disabled(!shown || wholeTable)
                if wholeTable {
                    Picker("Высота таблицы", selection: Binding(get: { layout.tableRowCount }, set: { n in change { $0.setTableRows(n) } })) {
                        ForEach(HomeLayout.tableRowsChoices, id: \.self) { Text(verbatim: HomeBlockMenu.rowsTitle($0)).tag($0) }
                    }
                    .labelsHidden().controlSize(.small).fixedSize().frame(width: 64 + 46, alignment: .trailing)
                    .help("Высота таблицы профилей").disabled(!shown)
                } else if let l = b.limit {
                    Text(verbatim: String(layout.limit(b))).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing).accessibilityHidden(true)
                    Stepper(value: Binding(get: { layout.limit(b) }, set: { n in change { $0.setLimit(b, n) } }), in: l.range) { EmptyView() }
                    .labelsHidden()
                    .help("Сколько карточек показывать в блоке")
                    .accessibilityLabel(Text("Сколько карточек показывать в блоке"))
                    .disabled(!shown || look == .folded || look == .summary)
                    .frame(width: 38)
                } else {
                    Color.clear.frame(width: 64 + 46, height: 1)
                }
            }
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).help("Перетащите, чтобы поменять порядок").accessibilityHidden(true)
        }
    }

    private func moveButton(_ title: LocalizedStringKey, _ symbol: String, _ by: Int, _ key: KeyEquivalent, _ blocks: [HomeBlock], _ used: [HomeBlock], _ onTiles: Bool) -> some View {
        let all = layout.allActions
        let can = onTiles ? pickedTile.flatMap(all.firstIndex(of:)).map { all.indices.contains($0 + by) } : picked.flatMap(blocks.firstIndex(of:)).map { blocks.indices.contains($0 + by) }
        return Button {
            if onTiles { if let a = pickedTile, let i = all.firstIndex(of: a), all.indices.contains(i + by) {
                var next = all
                next.swapAt(i, i + by)
                let shown = layout.actions
                change { $0.setActions(next.filter(shown.contains)) }
            } } else if let b = picked { step(b, by, used) }
        } label: { Label(title, systemImage: symbol) }
            .keyboardShortcut(key, modifiers: [.option, .command])
            .disabled(can != true)
            .help(by < 0 ? "Поднять выбранный блок (⌥⌘↑)" : "Опустить выбранный блок (⌥⌘↓)")
    }

    private func step(_ b: HomeBlock, _ by: Int, _ used: [HomeBlock]) { change { $0.move(b, by: by, among: used) }; picked = b }
    private func change(_ c: (inout HomeLayout) -> Void) { c(&layout); HomeLayout.current = layout }
    private func set(_ l: HomeLayout) { layout = l; HomeLayout.current = l }
}
