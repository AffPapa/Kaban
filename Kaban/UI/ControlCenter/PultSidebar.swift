// Левое меню пульта в трёх состояниях: полное, узкая полоса значков, скрыто. Образец — левое меню вкладок окна профиля
// (`Tabs/TabSidebar.swift`): те же состояния, те же сроки наведения, та же память, но на SwiftUI-пульте.
import AppKit
import SwiftUI

/// Размеры левого меню пульта. Полоса значков и сроки — общие с меню вкладок (`TabSidebarMetrics`).
enum PultSidebarMetrics {
    /// Ширина полного меню: как было у `NavigationSplitView` до значков.
    static let fullMin: CGFloat = 200, fullIdeal: CGFloat = 255, fullMax: CGFloat = 360
    /// Ширина полного меню, которую человек выставил, потянув границу: помнится в настройках, сбрасывается с остальным видом.
    static let widthKey = "pultSidebar.width"
    @MainActor static var savedWidth: CGFloat? {
        guard let w = BrowserApp.shared.database.setting(widthKey).flatMap(Double.init), w >= fullMin, w <= fullMax else { return nil }
        return w
    }
    @MainActor static func remember(_ w: CGFloat) {
        let w = w.rounded()
        guard w >= fullMin, w <= fullMax, w != (savedWidth ?? fullIdeal) else { return }
        BrowserApp.shared.database.setSetting(widthKey, String(Int(w)))
    }
    /// Ширина всплывшего меню (поверх содержимого).
    static let peekWidth: CGFloat = fullIdeal
    /// Ручка на правой границе меню: её ловит двойной щелчок и курсор «влево-вправо».
    static let grip: CGFloat = 5
    /// Клетка значка в полосе: подложка 34 внутри 52 по ширине.
    static let cellWidth: CGFloat = 52, cellHeight: CGFloat = 38, plate: CGFloat = 34

    @MainActor static func width(_ s: TabSidebarState) -> (min: CGFloat, ideal: CGFloat, max: CGFloat) {
        s == .icons ? (TabSidebarMetrics.railWidth, TabSidebarMetrics.railWidth, TabSidebarMetrics.railWidth + 4) :   // ровно 52 системе нельзя: у неизменной ширины она убирает кнопку меню
             (fullMin, savedWidth ?? fullIdeal, fullMax)
    }
}

/// Память состояния: одна запись `pultSidebar` в настройках (как `tabSidebar` у вкладок); схема базы не меняется.
/// Нет записи — полное меню. Сбрасывается вместе с остальным видом (`LookReset.settings`).
@MainActor
enum PultSidebarMemory {
    static let key = "pultSidebar"

    static var state: TabSidebarState {
        get { BrowserApp.shared.database.setting(key).flatMap(TabSidebarState.init(rawValue:)) ?? .full }
        set { BrowserApp.shared.database.setSetting(key, newValue == .full ? nil : newValue.rawValue) }
    }

    /// Каким меню было, когда его спрятали: «показать» возвращает этот вид и после перезапуска. Пока меню на виду, записи нет.
    static let shownKey = "pultSidebarShown"
    static var shown: TabSidebarState {
        get { BrowserApp.shared.database.setting(shownKey).flatMap(TabSidebarState.init(rawValue:)).flatMap { $0 == .hidden ? nil : $0 } ?? .full }
        set { BrowserApp.shared.database.setSetting(shownKey, newValue == .full ? nil : newValue.rawValue) }
    }
}

/// Всплыло ли полное меню. Отдельный объект: наведение мыши не должно перерисовывать весь пульт.
@MainActor
final class PultPeek: ObservableObject {
    @Published fileprivate(set) var isOpen = false
}

/// Состояние левого меню пульта и всплытие по наведению. Решения — здесь, рисуют `PultSidebarColumn`, `ControlRail`, `PultPeekLayer`.
@MainActor
final class PultSidebar: SidebarPeekDriver, ObservableObject {
    static let shared = PultSidebar()

    @Published private(set) var state: TabSidebarState
    /// Последний показанный вид: к нему возвращает «показать» после «скрыть».
    private(set) var lastShown: TabSidebarState
    let peekState: PultPeek

    /// Ширина окна пульта (в проверках подменяется).
    var windowWidth: () -> CGFloat = { ControlCenter.window?.frame.width ?? .infinity }

    init() {
        let s = PultSidebarMemory.state
        state = s
        lastShown = s == .hidden ? PultSidebarMemory.shown : s
        let display = PultPeek()
        peekState = display
        super.init { display.isOpen = $0 }
        pointerProbe = { [weak self] in self?.pointerIsOver() ?? false }
    }

    var isPeeking: Bool { peekState.isOpen }

    // MARK: Смена состояния

    /// Поставить состояние и запомнить. Всплывшее меню закрывается.
    func set(_ new: TabSidebarState, remember: Bool = true) {
        resetPeek()
        peekState.isOpen = false
        state = new
        if new != .hidden { lastShown = new }
        if remember {
            PultSidebarMemory.state = new
            PultSidebarMemory.shown = new == .hidden ? lastShown : .full
        }
    }

    /// Прочитать запись заново («Вернуть вид как был» стёр её).
    func reload() {
        let s = PultSidebarMemory.state
        set(s, remember: false)
        if s == .hidden { lastShown = PultSidebarMemory.shown }
    }

    /// Название группы, тега или списка правится в строке полного меню. В значках и при скрытом меню этой строки нет:
    /// на время правки меню раскрывается, потом возвращается как было (в память не пишется).
    func renameChanged(active: Bool) {
        if active {
            guard state != .full, !peekState.isOpen, beforeRename == nil else { return }
            beforeRename = state
            set(.full, remember: false)
        } else if let was = beforeRename {
            beforeRename = nil
            if state == .full, PultSidebarMemory.state == was { set(was, remember: false) }
        }
    }
    private var beforeRename: TabSidebarState?

    /// ⇧⌘L и пункт «Вид → Скрыть левое меню»: спрятать совсем или вернуть в прежнем виде.
    func toggleHidden() { set(state == .hidden ? lastShown : .hidden) }

    /// Кнопка в строке окна: полное меню сворачивается до значков (не исчезает), значки — снова в полное;
    /// из «скрыто» возвращается прежний вид. Полностью спрятать меню — ⇧⌘L, «Вид» или правая кнопка по кнопке.
    func toggleVisible() {
        switch state {
        case .hidden: set(lastShown)
        case .full: set(.icons)
        case .icons: set(.full)
        }
    }

    /// «Значки ↔ полное»: двойной щелчок по границе и пункт меню «Вид».
    func toggleRail() {
        if peekState.isOpen { set(.full); return }
        set(state == .full ? .icons : .full)
    }

    /// Закрыть всплывшее меню сразу (выбрали раздел).
    func dismissPeek() {
        guard peekState.isOpen else { return }
        resetPeek()
        peekState.isOpen = false
    }

    // MARK: Всплытие

    /// Мышь пришла на полосу значков, на край окна при скрытом меню или на уже всплывшее меню.
    func pointerEntered() {
        guard state != .full else { return }
        entered()
    }

    func pointerExited() {
        guard state != .full else { return }
        exited()
    }

    private func pointerIsOver() -> Bool {
        guard let w = ControlCenter.window, w.isVisible else { return false }
        let p = w.convertPoint(fromScreen: NSEvent.mouseLocation)
        let area = w.contentLayoutRect
        let reach: CGFloat = peekState.isOpen ? PultSidebarMetrics.peekWidth : state == .icons ? TabSidebarMetrics.railWidth : TabSidebarMetrics.hotEdge
        return p.x >= 0 && p.x <= reach && p.y >= area.minY && p.y <= area.maxY
    }

    /// Видимость колонки для `NavigationSplitView`: скрыто — только содержимое.
    var columnVisibility: NavigationSplitViewVisibility { state == .hidden ? .detailOnly : .all }

    /// Системная кнопка меню в строке окна и сворачивание границей: кнопка сворачивает меню до значков, повторное нажатие возвращает его в прежнем виде.
    func systemChanged(_ v: NavigationSplitViewVisibility) {
        // Системная кнопка сворачивает до значков, а не прячет совсем. В узком окне (меньше 1100 точек) система сама
        // убирает колонку, и месту там не до полосы: меню прячется, как раньше (иначе поле поиска сворачивается в кнопку).
        let narrow = windowWidth() < 1100
        if v == .detailOnly, state == .full { set(narrow ? .hidden : .icons) }
        else if v == .detailOnly, state == .icons { set(narrow ? .hidden : .full) }   // та же кнопка: значки → полное
        else if v != .detailOnly, state == .hidden { set(lastShown) }
    }
}

// MARK: Колонка слева

/// Содержимое левой колонки: полное меню или полоса значков; на правой границе — ручка с двойным щелчком.
struct PultSidebarColumn: View {
    @ObservedObject var model: ControlCenterModel
    @ObservedObject var side: PultSidebar

    var body: some View {
        Group {
            // «Настроить меню…» — на месте полного меню; у значков и скрытого меню — поверх содержимого (`PultPeekLayer`).
            if model.customizing, side.state == .full { SidebarCustomizer { model.customizing = false } }
            else if side.state == .icons { ControlRail(model: model, profiles: ProfilesWindow.model) }
            else { ControlSidebar(model: model, profiles: ProfilesWindow.model) }
        }
        .overlay(alignment: .trailing) { PultSidebarGrip().frame(width: PultSidebarMetrics.grip) }
        // Ширину запоминаем, только пока границу тянут мышью: сжатие меню узким окном и сворачивание в значки — не выбор человека.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            if side.state == .full, NSEvent.pressedMouseButtons & 1 != 0 { PultSidebarMetrics.remember(w) }
        }
    }
}

/// Всплывшее над содержимым полное меню и тонкая зона у левого края при скрытом меню.
struct PultPeekLayer: View {
    @ObservedObject var model: ControlCenterModel
    let side: PultSidebar
    @ObservedObject var peek: PultPeek
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            if model.customizing, side.state != .full {
                SidebarCustomizer { model.customizing = false }
                    .frame(width: PultSidebarMetrics.peekWidth)
                    .frame(maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .overlay(alignment: .trailing) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1) }
                    .shadow(color: .black.opacity(0.25), radius: 10, x: 2, y: 0)
            } else if peek.isOpen {
                ControlSidebar(model: model, profiles: ProfilesWindow.model)
                    .frame(width: PultSidebarMetrics.peekWidth)
                    .frame(maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))   // непрозрачная подложка: сквозь стекло просвечивали строки таблицы под меню
                    // Вертикальная черта справа. Голый `Divider()` в `overlay` рисуется горизонтальным: линия по центру окна, не прокручивалась.
                    .overlay(alignment: .trailing) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1) }
                    .shadow(color: .black.opacity(0.25), radius: 10, x: 2, y: 0)
                    .onHover { $0 ? side.pointerEntered() : side.pointerExited() }
                    .onChange(of: model.sidebarSelection) { _, _ in side.dismissPeek() }
                    .transition(reduceMotion ? .opacity : .move(edge: .leading))
            } else if side.state == .hidden {
                Color.clear.frame(width: TabSidebarMetrics.hotEdge).frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onHover { $0 ? side.pointerEntered() : side.pointerExited() }
                    .accessibilityHidden(true)
            }
            // Меню скрыто совсем: счётчик «из 150» остаётся плашкой в левом нижнем углу (появляется ближе к порогу).
            if side.state == .hidden, !peek.isOpen {
                PultBudgetBadge(style: .floating)
                    .fixedSize()
                    .padding(.leading, 10).padding(.bottom, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: peek.isOpen)
    }
}

/// Ручка на правой границе меню: двойной щелчок — «полное ↔ значки». Обычное перетаскивание уходит системной границе.
struct PultSidebarGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { PultGripView() }
    func updateNSView(_ v: NSView, context: Context) {}
}

@MainActor
final class PultGripView: NSView {
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { PultSidebar.shared.toggleRail() } else { super.mouseDown(with: event) }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
    override func accessibilityLabel() -> String? { String(localized: "Граница левого меню пульта") }
    override func accessibilityPerformPress() -> Bool { PultSidebar.shared.toggleRail(); return true }
}

// MARK: Кнопки и меню

/// Три состояния списком: галочка у текущего. Для правой кнопки по полосе, по кнопке в строке окна и по строкам полосы.
struct PultSidebarStateItems: View {
    var body: some View {
        let now = PultSidebar.shared.state
        ForEach(TabSidebarState.allCases, id: \.self) { s in
            Button { PultSidebar.shared.set(s) } label: {
                if s == now { Label(s.title, systemImage: "checkmark") } else { Text(verbatim: s.title) }
            }
        }
    }
}

/// Шестерёнка в строке окна пульта: «Настройки» разделом пульта (с зажатым ⌥ — отдельным окном).
struct PultSettingsButton: View {
    var body: some View {
        Button {
            if NSEvent.modifierFlags.contains(.option) { SettingsWindow.showWindow() } else { SettingsPlace.openInPult(nil, row: nil) }
        } label: { Label("Настройки", systemImage: "gearshape") }
            .help("Настройки Kaban (⌘,). С зажатым ⌥ — отдельным окном")
    }
}

// MARK: Полоса значков

/// Одна клетка полосы: раздел, группа, этап или список.
struct PultRailItem: Identifiable, Equatable {
    let id: String
    let selection: ControlSidebarItem
    let title: String
    let symbol: String
    /// Цвет значка (группы и этапы); nil — обычный.
    let tint: NSColor?
    let count: Int
    /// К какому блоку меню относится: между блоками — черта.
    let block: String
    /// Куда можно бросить профиль (группа, этап, «Архив»).
    let drop: ProfilesModel.Section?
    /// Буква или эмодзи поверх папки группы (`PultRail.glyph`); nil — обычный значок.
    var glyph: String? = nil
}

@MainActor
enum PultRail {
    /// Клетки полосы в порядке полного меню. Правила показа те же, что у `ControlSidebar`; тегов нет, заголовков нет.
    /// `listCounts: false` — нужен только порядок клеток (⌘1…⌘9): числа своих списков не считаются, это перебор профилей.
    static func items(model: ControlCenterModel, profiles: ProfilesModel, listCounts: Bool = true) -> [PultRailItem] {
        let app = BrowserApp.shared
        let cache = ProfileListCache.shared
        let counts = SidebarCounts.current(app.profiles, running: Set(app.windows.controllers.compactMap { $0.ref.profileID }), tagMap: cache.tagMap)
        let chats = SidebarLayout.chats
        let layout = SidebarLayout.current
        func shows(_ i: SidebarLayout.Item, _ selected: Bool = false) -> Bool { layout.shows(i, selected: selected) }
        func at(_ s: ProfilesModel.Section) -> Bool { model.pane == .profiles && profiles.section == s }
        let blocks = layout.shownBlocks(profiles: PultScale.count, groups: cache.groups.count)   // «Группы» выше «Данных» с девятого профиля
        func pane(_ p: ControlPane, _ count: Int?, _ block: String) -> PultRailItem {
            let i = SidebarLayout.Item.pane(p)
            return PultRailItem(id: "pane.\(p.rawValue)", selection: .pane(p), title: layout.title(i), symbol: layout.symbol(i), tint: layout.mono ? nil : NSColor(layout.tint(i)), count: layout.noCounts ? 0 : count ?? 0, block: block, drop: nil)
        }
        var out: [PultRailItem] = []
        for b in blocks {
            let name = b.rawValue
            switch b {
            case .groups:
                var inGroup = false
                if case .group = model.renaming { inGroup = true }
                if model.pane == .profiles, case .group = profiles.section { inGroup = true }
                if !cache.groups.isEmpty, shows(.groups, inGroup) {
                    for g in cache.groups {
                        out.append(PultRailItem(id: "group.\(g.id)", selection: .profiles(.group(g.id)), title: g.name, symbol: "folder.fill",
                                                tint: ProfileColorPalette.color(g.color), count: counts.byGroup[g.id] ?? 0, block: name, drop: .group(g.id),
                                                glyph: glyph(of: g.name)))
                    }
                }
            case .lists:
                let lists = ProfileSavedLists.all
                if !lists.isEmpty, shows(.lists, model.pane == .profiles && profiles.activeList != nil) {
                    for l in lists {
                        out.append(PultRailItem(id: "list.\(l.id)", selection: .list(l.id), title: l.name, symbol: "line.3.horizontal.decrease.circle", tint: nil,
                                                count: listCounts ? ProfileSavedLists.count(l, withQuery: true) : 0, block: name, drop: nil))
                    }
                }
            case .stages:
                var selected: UUID? { if model.pane == .profiles, case .stage(let id) = profiles.section { return id }; return nil }
                let shown = app.profiles.stages.filter { (counts.byStage[$0.id] ?? 0) > 0 || $0.key == nil || $0.id == selected }
                if PultScale.showsStages(counts.active, selected: selected != nil), !shown.isEmpty, shows(.stages, selected != nil) {
                    for s in shown {
                        out.append(PultRailItem(id: "stage.\(s.id)", selection: .profiles(.stage(s.id)), title: s.title, symbol: "circle.fill",
                                                tint: ProfileColorPalette.color(s.color), count: counts.byStage[s.id] ?? 0, block: name, drop: .stage(s.id)))
                    }
                }
            case .tags: break   // теги в полосе не показываются: их видно во всплывшем меню
            default:   // группы строк; «Настройки» — отдельной клеткой внизу полосы (`ControlRail`)
                for i in layout.items(in: b, chats: chats.count) {
                    func cell(_ id: String, _ sel: ControlSidebarItem, _ n: Int, _ drop: ProfilesModel.Section? = nil) -> PultRailItem {
                        PultRailItem(id: id, selection: sel, title: layout.title(i), symbol: layout.symbol(i), tint: layout.tints[i.id] == nil || layout.mono ? nil : NSColor(layout.tint(i)),
                                     count: layout.noCounts ? 0 : n, block: name, drop: drop)
                    }
                    switch i {
                    case .pane(.today): out.append(pane(.today, ProfileReminders.shared.today.count, name))
                    case .pane(.inbox): if shows(i, model.pane == .inbox) { out.append(pane(.inbox, UnreadCenter.shared.inboxCount, name)) }
                    case .pane(let p): if shows(i, model.pane == p) { out.append(pane(p, p == .proxies ? app.proxies.proxies.count : nil, name)) }
                    case .all where shows(.all, model.pane == .profiles && model.sidebarSelection == .profiles(.all)):
                        out.append(cell("all", .profiles(.all), counts.active))
                    case .running where PultScale.showsRunning(counts.active, selected: at(.running)) && shows(.running, at(.running)):
                        out.append(cell("running", .profiles(.running), counts.running))
                    case .attention where ProfileAttention.sidebarCount != nil && shows(.attention, ProfileAttention.shared.isOn):
                        out.append(cell("attention", .attention, ProfileAttention.sidebarCount ?? 0))
                    case .archive where PultScale.showsArchive(counts.active, archived: counts.archived, selected: at(.archived)) && shows(.archive, at(.archived)):
                        out.append(cell("archive", .profiles(.archived), counts.archived, .archived))
                    default: break
                    }
                }
            }
        }
        return out
    }

    /// «Настройки»: клетка, прижатая к низу полосы; в `items` её нет.
    static var settings: PultRailItem {
        PultRailItem(id: "pane.settings", selection: .pane(.settings), title: ControlPane.settings.title, symbol: ControlPane.settings.systemImage,
                     tint: nil, count: 0, block: "settings", drop: nil)
    }

    /// Число на значке: в узкой клетке — не длиннее четырёх знаков.
    static func badge(_ n: Int) -> String { n > 999 ? "999+" : String(n) }
}

/// Узкая полоса значков (~52 пт). Выбор раздела, перетаскивание профиля на группу, этап и архив, меню правой кнопки — как в полном меню.
struct ControlRail: View {
    @ObservedObject var model: ControlCenterModel
    let profiles: ProfilesModel

    var body: some View {
        let _ = model.tick
        let items = PultRail.items(model: model, profiles: profiles)
        let selected = model.sidebarSelection
        VStack(spacing: 0) {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                    if i > 0, items[i - 1].block != it.block { Divider().padding(.horizontal, 12).padding(.vertical, 4) }
                    PultRailCell(item: it, selected: selected == it.selection) { model.sidebarSelection = it.selection }
                        .railDrop(it.drop, profiles: profiles)
                        .contextMenu { menu(it) }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        PultBudgetBadge(style: .rail).padding(.bottom, 6)   // «Открыто с запуска N из 150» — и в узкой полосе (появляется ближе к порогу)
        Divider().padding(.horizontal, 12)
        PultRailCell(item: PultRail.settings, selected: model.pane == .settings) { model.sidebarSelection = .pane(.settings) }
            .padding(.vertical, 4)
        }
        .onHover { $0 ? PultSidebar.shared.pointerEntered() : PultSidebar.shared.pointerExited() }
        .contextMenu { PultSidebarStateItems(); Divider(); Button("Настроить меню…") { model.customizing = true } }
    }

    @ViewBuilder private func menu(_ it: PultRailItem) -> some View {
        if case .pane(let p) = it.selection {
            SidebarHideItems(item: .pane(p), start: it.selection)
        } else {
            Button("Настроить меню…") { model.customizing = true }
        }
        Divider()
        PultSidebarStateItems()
    }
}

private extension View {
    @ViewBuilder func railDrop(_ target: ProfilesModel.Section?, profiles: ProfilesModel) -> some View {
        if let target { dropDestination(for: String.self) { items, _ in profiles.drop(items, on: target) } } else { self }
    }
}

/// Клетка полосы: значок на подложке, число маленьким знаком, подсказка с названием, подпись для VoiceOver.
struct PultRailCell: View {
    let item: PultRailItem
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let label = item.count > 0 ? "\(item.title), \(item.count)" : item.title
        let kind = item.badgeKind
        let capsule = item.count > 0 && kind != .total
        let total = item.count > 0 && kind == .total
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    icon.offset(y: total ? -5 : 0)
                    if total {   // «сколько всего» — мелкой подписью вторичного цвета, не пузырём: пузырь читается как «непрочитанное»
                        Text(verbatim: PultRail.badge(item.count))
                            .font(.system(size: 9, weight: .medium)).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 2)
                    }
                }
                .frame(width: PultSidebarMetrics.plate, height: PultSidebarMetrics.plate)
                .background(selected ? Color.accentColor.opacity(0.22) : hovered ? Color.primary.opacity(0.08) : .clear,
                            in: RoundedRectangle(cornerRadius: TabSidebarMetrics.railRadius))
                .frame(width: PultSidebarMetrics.cellWidth)
                if capsule {
                    Text(verbatim: PultRail.badge(item.count))
                        .font(.system(size: 9, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4).frame(minWidth: 14)
                        .background(Capsule().fill(kind == .alert ? Color.red : Color.accentColor))
                        .offset(x: -2, y: -1)
                }
            }
            .frame(width: PultSidebarMetrics.cellWidth, height: PultSidebarMetrics.cellHeight)
        }
        .buttonStyle(.hitPlain)
        .onHover { hovered = $0 }
        .help(Text(verbatim: label))
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension PultRailCell {
    /// Значок: у группы — папка цвета группы с первой буквой (или эмодзи) названия, у остальных — их значок.
    @ViewBuilder fileprivate var icon: some View {
        let tint = item.tint.map { Color(nsColor: $0) }
        if let g = item.glyph {
            let emoji = PultRail.isEmoji(g)
            ZStack {
                Image(systemName: item.symbol).font(.system(size: 22)).foregroundStyle(tint ?? Color.secondary)
                Text(verbatim: g).font(.system(size: emoji ? 11 : 10, weight: .bold))
                    .foregroundStyle(emoji ? Color.primary : Color.white)
                    .shadow(color: .black.opacity(emoji ? 0 : 0.35), radius: 0.5)
                    .offset(y: 1.5)
            }
        } else {
            Image(systemName: item.symbol)
                .font(.system(size: 16))
                .foregroundStyle(tint ?? (selected ? Color.accentColor : Color.secondary))
        }
    }
}
