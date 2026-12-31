import AppKit
import SwiftUI

/// Окно пульта: слева разделы, справа содержимое раздела.
/// Пульт не следит за моделью профилей: выделение и поиск перерисовывают только таблицу и карточку.
struct ControlCenterView: View {
    @ObservedObject var model: ControlCenterModel
    var nativeBar: PultBar? = nil
    @State private var locked = KabanLock.shared.isLocked
    @StateObject private var shelf = PaneShelf()
    /// Левое меню: полное, значки, скрыто (`PultSidebar`). Наведение его не перерисовывает — оно в `PultPeek`.
    @ObservedObject private var side = PultSidebar.shared

    var body: some View {
        let reuse = !locked && PaneShelf.enabled
        let width = PultSidebarMetrics.width(side.state)
        NavigationSplitView(columnVisibility: Binding(get: { side.columnVisibility }, set: { side.systemChanged($0) })) {
            PultSidebarHost(model: model, side: side)
                .navigationSplitViewColumnWidth(min: width.min, ideal: width.ideal, max: width.max)   // «Требует внимания» со счётчиком — целиком
        } detail: {
            PultSidePanelView(cc: model, nativeBar: nativeBar) {   // справа — полоса и колонка панели сайтов (KK37)
                // Отдельные ветви ViewBuilder уже разделяют состояния. У полной
                // таблицы на Главной и в Профилях намеренно общая ветвь.
                // Место «Главной» — в своём постоянном слое под разделом: приписанное к самому разделу, оно строилось бы
                // заново на каждый переход (у ветвей `switch` своя личность).
                ZStack {
                    if reuse { HomeStageHost(shelf: shelf) }
                    detail.fitsWindowHeight()
                }
                    .paneTopBar(nativeBar)
                    .toolbar {
                        if nativeBar == nil { ToolbarItem(id: "pult.history", placement: .navigation) { PultHistoryButtons() } }
                    }
            }
        }
        .transaction(value: model.pane) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .environment(\.nativePultBar, nativeBar != nil)
        .environment(\.paneShelf, reuse ? shelf : nil)
        .onChange(of: reuse) { _, _ in shelf.clear() }
        .onChange(of: model.showsFullTable) { _, full in
            // У «Главной» и «Профилей» общая таблица. Двух её владельцев оставлять нельзя.
            if full { shelf.drop(.today) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kabanLockChanged)) { _ in
            // Запас выбрасывается только на запирании и отпирании. «Скрыть все окна» при выключенном замке Kaban не
            // запирает и пульт не перерисовывает: выброшенная там страница «Главной» оставила бы своё место пустым.
            let now = KabanLock.shared.isLocked
            if now || locked || HomeLock.isLocked() { shelf.clear() }
            locked = now
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if let closing = note.object as? NSWindow, closing === ControlCenter.window { shelf.closed() }
        }
        .overlay(alignment: .leading) { PultPeekLayer(model: model, side: side, peek: side.peekState) }
    }

    @ViewBuilder private var detail: some View {
        switch model.pane {
        // «Главная» с таблицей — тот же вид: переход между ней и «Профилями» таблицу не перестраивает.
        case .profiles,
             .today where model.showsFullTable: ProfilesDashboard(model: ProfilesWindow.model, home: model.pane == .today ? model.tick : nil)
        case .proxies: ProxiesView(model: ProxiesWindow.model)
        case .cookies: CookiesView(model: CookiesWindow.model)
        case .robot: RobotView(model: RobotWindow.model, queue: RobotQueue.shared)
        case .sync: SyncPane(session: SyncSession.shared).paneTop(.sync, .none)   // искать и создавать нечего: кнопки — в самом разделе
        case .passwords: PasswordsView(model: model.passwords)
        case .library: LibraryPane(model: model)
        case .downloads: DownloadsView(model: DownloadsPanel.shared.model, embedded: true)
        case .documents: DocumentsPane(model: .shared, group: .docs)
        case .sheets: DocumentsPane(model: .shared, group: .sheets)   // тот же список, другой тип
        case .notes: NotesPane(model: .shared)
        case .mail: MailPane()
        case .tempMail: TempMailPane()
        case .inbox: InboxView(model: InboxModel.shared)
        case .today: HomePane(model: model)
        case .workChats: WorkChatsPane(model: .shared).paneTop(.workChats, .none)
        case .settings: SettingsPageView(inPult: true)   // «Настройки» разделом пульта; запасное окно — «Настройки — отдельным окном»
        case .scenarios: ScenarioPane(store: .shared, model: .shared, recorder: .shared, runner: .shared).paneTop(.scenarios, .none)
        }
    }
}

/// Постоянный корень бокового меню. Модель раздела и вид меню уже наблюдаются
/// внутри PultSidebarColumn, заново присваивать представление на каждый переход не нужно.
private struct PultSidebarHost: NSViewRepresentable {
    let model: ControlCenterModel
    let side: PultSidebar

    func makeNSView(context: Context) -> NSHostingView<PultSidebarColumn> {
        let host = NSHostingView(rootView: PultSidebarColumn(model: model, side: side))
        host.sizingOptions = []
        host.sceneBridgingOptions = []
        return host
    }

    func updateNSView(_ view: NSHostingView<PultSidebarColumn>, context: Context) {
        if view.rootView.model !== model || view.rootView.side !== side {
            view.rootView = PultSidebarColumn(model: model, side: side)
        }
    }
}

/// Сохраняем только содержимое. Поиск, команды, листы редактирования и инспектор остаются в пульте.
/// Страница «Главной» между входами остаётся в окне на постоянном месте (`HomeStage`) спрятанной (`isHidden`): спрятанному
/// виду AppKit не отдаёт щелчки, клавиши, обход Tab, перетаскивание и не показывает его VoiceOver. Kaban заперли, пульт
/// закрыли, таблицу забрали «Профили» — страница снимается с окна и выбрасывается (`clear`, `drop`).
@MainActor
final class PaneShelf: ObservableObject {
    static let key = "pult.reusePanes"
    static var enabled: Bool {
        get { BrowserApp.shared.database.setting(key) != "0" }
        set {
            BrowserApp.shared.database.setSetting(key, newValue ? nil : "0")
            ControlCenter.model.tick += 1
            SettingsLive.shared.changed()
        }
    }

    private var views: [ControlPane: NSView] = [:]
    /// Постоянное место «Главной» в окне пульта (`HomeStage`).
    weak var stage: HomeStage?
    /// Место страницы в разделе «Главная», пока он на экране: по нему `HomeStage` ставит рамку страницы.
    fileprivate weak var slot: NSView?
    fileprivate func place() { (slot as? HomeSlot)?.place() }
    func bounds(_ pane: ControlPane) -> NSRect { views[pane]?.bounds ?? .zero }
    func clear() { stage?.empty(); views.removeAll() }
    /// Пульт закрыли: запас не держим. «Главная», которая была на экране, остаётся в закрытом окне, как любой открытый
    /// раздел (иначе при повторном открытии её место было бы пустым до первой перемены данных); спрятанная — выбрасывается.
    func closed() {
        if stage?.shows == true { views = views.filter { $0.key == .today } } else { clear() }
    }
    func drop(_ pane: ControlPane) {
        if pane == .today { stage?.empty() }
        views[pane] = nil
    }

    func take<V: View>(_ pane: ControlPane, content: V) -> NSHostingView<V> {
        if let ready = views[pane] as? NSHostingView<V> {
            // У страницы собственные подписки. Пока отметка данных не изменилась,
            // повторная установка того же корня только инвалидирует её раскладку.
            if let page = content as? HomeView, let old = ready.rootView as? HomeView, old.tick == page.tick { return ready }
            ready.rootView = content
            return ready
        }
        let host = NSHostingView(rootView: content)
        host.sceneBridgingOptions = []
        host.sizingOptions = []
        host.autoresizingMask = []   // размер задаёт `KeptBody.Box`
        views[pane] = host
        return host
    }
}

private struct NativePultKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var nativePultBar: Bool {
        get { self[NativePultKey.self] }
        set { self[NativePultKey.self] = newValue }
    }
}

private struct PaneShelfKey: EnvironmentKey {
    static let defaultValue: PaneShelf? = nil
}

extension EnvironmentValues {
    var paneShelf: PaneShelf? {
        get { self[PaneShelfKey.self] }
        set { self[PaneShelfKey.self] = newValue }
    }
}

private struct KeptBody<V: View>: NSViewRepresentable {
    let shelf: PaneShelf
    let pane: ControlPane
    let content: V

    /// Сохранённая страница всегда ровно по размеру места. Растяжение «от прежнего размера» здесь не годится: страница
    /// с шириной прошлого показа, поставленная в ещё пустое место, после раскладки выходила вдвое больше окна.
    /// У «Главной» место пустое: страница живёт на постоянном месте (`HomeStage`), отсюда ей задают рамку и передают щелчки.
    final class Box: NSView, HomeSlot {
        private weak var shelf: PaneShelf?
        private weak var staged: NSView?
        /// Раздел «Главная» ушёл с экрана.
        func cancel() {
            guard staged != nil, let shelf else { return }
            staged = nil
            guard shelf.slot === self else { return }
            shelf.slot = nil
            // Таблицу забирают «Профили» (она одна на модель): страницу снимаем сразу — таблица уходит в запас.
            if ControlCenter.model.showsFullTable { shelf.drop(.today) } else { shelf.stage?.hide(for: self) }
        }
        func slot(_ host: NSView, on shelf: PaneShelf) {
            self.shelf = shelf
            staged = host
            shelf.slot = self
            place()
        }
        /// Поставить страницу на постоянное место по своей рамке. Пока у места нет окна или размера — ждём: страница
        /// с шириной прошлого показа не строится дважды.
        func place() {
            guard let stage = shelf?.stage, stage.window != nil, stage.window === window, let host = staged, !bounds.isEmpty else { return }
            stage.show(host, frame: stage.convert(bounds, from: self), for: self)
        }
        override func setFrameOrigin(_ origin: NSPoint) {
            super.setFrameOrigin(origin)
            place()
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let stage = shelf?.stage, let host = staged, host.superview === stage, !host.isHidden, let from = superview else { return super.hitTest(point) }
            return host.hitTest(stage.convert(point, from: from))
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            place()
        }
        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            place()
            if !bounds.isEmpty { subviews.first?.frame = bounds }
        }
    }

    func makeNSView(context: Context) -> NSView {
        Box(frame: shelf.bounds(pane))
    }

    func updateNSView(_ box: NSView, context: Context) {
        let host = shelf.take(pane, content: content)
        if pane == .today, let holder = box as? Box {
            holder.slot(host, on: shelf)
            return
        }
        if host.superview !== box {
            // Перенос вида отнимает у него ввод с клавиатуры: запоминаем и возвращаем (стрелки в таблице «Главной»).
            let focus = (host.window?.firstResponder as? NSView).flatMap { $0.isDescendant(of: host) ? $0 : nil }
            defer {
                if let focus { DispatchQueue.main.async { if focus.window != nil, focus.isDescendant(of: host) { focus.window?.makeFirstResponder(focus) } } }
            }
            box.subviews.first?.removeFromSuperview()
            if !box.bounds.isEmpty { host.frame = box.bounds }
            if !box.bounds.isEmpty { host.layoutSubtreeIfNeeded() }
            box.addSubview(host)
        }
    }

    static func dismantleNSView(_ box: NSView, coordinator: ()) {
        (box as? Box)?.cancel()
        box.subviews.first?.removeFromSuperview()
    }
}

/// Постоянное место «Главной» в окне пульта: страница ставится сюда один раз и между родителями не переезжает.
/// При уходе в другой раздел она остаётся в окне невидимой — SwiftUI её не разбирает и на возврате не строит заново.
@MainActor protocol HomeSlot: AnyObject { func place() }

final class HomeStage: NSView {
    fileprivate weak var shelf: PaneShelf?
    private weak var holder: NSView?
    private weak var host: NSView?
    private weak var focus: NSView?
    /// Страница стоит на месте и видна.
    var shows: Bool { holder != nil && host?.isHidden == false }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }   // щелчки приходят через место страницы (`KeptBody.Box`)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, let shelf { shelf.stage = self; shelf.place() }
    }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        shelf?.place()
    }

    func show(_ page: NSView, frame: NSRect, for box: NSView) {
        holder = box
        if host !== page { host?.removeFromSuperview(); host = page }
        if page.superview !== self { addSubview(page) }
        if page.frame != frame { page.frame = frame }
        HomeFeed.shared.shown = true
        guard page.isHidden else { return }
        page.isHidden = false
        // Клавиши возвращаются туда, где были при уходе, если за это время их не взял другой вид (левое меню, поиск).
        if let focus, focus.window === window, focus.isDescendant(of: page), window?.firstResponder === window { window?.makeFirstResponder(focus) }
        focus = nil
    }

    func hide(for box: NSView) {
        guard holder === box, let page = host else { return }
        holder = nil
        if let first = window?.firstResponder as? NSView, first.isDescendant(of: page) {
            focus = first is NSText ? nil : first
            window?.makeFirstResponder(nil)
        }
        page.isHidden = true
        HomeFeed.shared.shown = false
    }

    /// Страницу выбрасывают: Kaban заперли, пульт закрыли, таблицу отдали «Профилям».
    func empty() {
        if host?.superview === self { host?.removeFromSuperview() }
        HomeFeed.shared.shown = true
        host = nil
        holder = nil
        focus = nil
    }
}

private struct HomeStageHost: NSViewRepresentable {
    let shelf: PaneShelf
    func makeNSView(context: Context) -> HomeStage {
        let stage = HomeStage()
        stage.shelf = shelf
        shelf.stage = stage
        return stage
    }
    func updateNSView(_ stage: HomeStage, context: Context) {
        if shelf.stage !== stage { shelf.stage = stage; shelf.place() }
    }
    /// Место занимает ровно то, что дают, и своего размера не имеет. Без этого каждый расчёт размера раздела спрашивал
    /// размер у спрятанной страницы (`NSHostingView.minSize`) — вход в разделы дорожал на 13–20 мс.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HomeStage, context: Context) -> CGSize? {
        CGSize(width: min(proposal.width ?? 0, 100_000), height: min(proposal.height ?? 0, 100_000))
    }
    static func dismantleNSView(_ stage: HomeStage, coordinator: ()) {
        stage.empty()
        if let shelf = stage.shelf, shelf.stage === stage { shelf.stage = nil }
    }
}

struct PaneBody<V: View>: View {
    @Environment(\.paneShelf) private var shelf
    let pane: ControlPane
    let content: V

    init(_ pane: ControlPane, @ViewBuilder content: () -> V) {
        self.pane = pane
        self.content = content()
    }

    var body: some View {
        if let shelf, !KabanLock.shared.isLocked {
            KeptBody(shelf: shelf, pane: pane, content: content)
        } else {
            content
        }
    }
}

extension View {
    /// Содержимое не требует высоты больше окна. Без этого строка, которой при расчёте наименьшего размера досталась
    /// ширина почти ноль, вытягивается в столбик, и весь пульт уезжает за край (`WPaneFitL1Tests`).
    func fitsWindowHeight() -> some View { frame(minHeight: 0, maxHeight: .infinity, alignment: .top) }
}

/// Размер строк бокового меню: как в настройках macOS, а в низком окне — мельче, чтобы «Прокси», «Прогрев» и остальные
/// инструменты были видны без прокрутки. Высоты измерены на macOS 27.
enum SidebarFit {
    /// Верх меню, «Сеть», «Тексты», «Связь» и «Инструменты»: эти строки есть всегда.
    static let fixedRows = 2 + 3 + 3 + 2 + 5
    /// Заголовки групп («Профили», «Сеть», «Тексты», «Связь», «Инструменты») и промежутки.
    static let headers: CGFloat = 150

    /// Строки меню компактные (образец — Kaban Desk): крупный размер из настроек macOS в меню пульта не берётся.
    static func compact(_ s: SidebarRowSize) -> SidebarRowSize { s == .large ? .medium : s }

    private static func rowHeight(_ s: SidebarRowSize) -> CGFloat {
        switch s {
        case .small: 25
        case .large: 40
        default: 32
        }
    }

    /// Самый крупный размер не больше выбранного в macOS, при котором помещается `rows` строк; не помещается никакой — мелкий.
    static func size(system: SidebarRowSize, height: CGFloat, rows: Int) -> SidebarRowSize {
        let smaller: [SidebarRowSize] = system == .large ? [.large, .medium] : system == .medium ? [.medium] : []
        return smaller.first { CGFloat(rows) * rowHeight($0) + headers <= height } ?? .small
    }

    /// Размер строк меню: выбран человеком («Плотно», «Обычно», «Крупно») — он; иначе как в macOS (не крупнее среднего),
    /// а у обычного меню ещё и по высоте окна.
    static func rowSize(_ layout: SidebarLayout, system: SidebarRowSize, fitting: SidebarRowSize?) -> SidebarRowSize {
        if let d = layout.density.flatMap(SidebarLayout.Density.init(rawValue:)) { return d.size }
        return compact(layout == SidebarLayout() ? fitting ?? system : system)
    }
}

/// Боковое меню. Перерисовывается, когда меняются данные (профили, прокси, окна) или раздел, — не на каждое выделение
/// и букву поиска. В базу при отрисовке не ходит: группы и теги — из `ProfileListCache`, счётчики — из памяти.
struct ControlSidebar: View {
    @ObservedObject var model: ControlCenterModel
    /// Непрочитанное в «Почте» — число у строки раздела.
    @ObservedObject private var mailUnread = MailUnread.shared
    let profiles: ProfilesModel
    /// «Теги», как и «Этапы», по умолчанию свёрнуты: видно только их число.
    @AppStorage("controlCenter.tagsExpanded") private var tagsExpanded = false
    @AppStorage(ProfileGroupEditing.groupsExpandedKey) private var groupsExpanded = true
    /// Размер строк, выбранный в настройках macOS, и какой помещается в этом окне (`SidebarFit`).
    @Environment(\.sidebarRowSize) private var systemRowSize
    @State private var fitting: SidebarRowSize?

    var body: some View {
        let _ = model.tick
        let app = BrowserApp.shared
        let store = app.profiles
        let cache = ProfileListCache.shared
        let counts = SidebarCounts.current(store, running: Set(app.windows.controllers.compactMap { $0.ref.profileID }),
                                   tagMap: cache.tagMap)
        let tags = cache.tags
        let chats = SidebarLayout.chats
        let layout = SidebarLayout.current
        let system = systemRowSize
        let rows = SidebarFit.fixedRows + layout.items(in: .profiles, chats: chats.count).filter { showsProfileRow($0, counts) }.count
        // Список и нижняя панель — друг под другом: при маленьком окне кнопки не налезают на разделы, список прокручивается.
        VStack(spacing: 0) {
        List(selection: Binding(get: { model.sidebarSelection }, set: { if let v = $0 { model.sidebarSelection = v } })) {
            ForEach(layout.shownBlocks(profiles: PultScale.count, groups: cache.groups.count), id: \.self) { b in
                switch b {
                case .groups: if !cache.groups.isEmpty, shows(.groups, inGroup) { groupsSection(cache.groups, counts) }
                case .lists: ProfileListsSidebarSection(model: model, profiles: profiles)
                case .stages: StageSidebarSection(model: model, profiles: profiles, counts: counts)
                case .tags: if !tags.isEmpty, shows(.tags, inTag) { tagsSection(tags, counts) }
                // Группы строк: верх без заголовка, «Избранное», «Профили», «Сеть», «Тексты», «Связь», «Инструменты» и свои.
                // «Настройки» — не в списке, а прижаты к низу меню (`SidebarSettingsRow`).
                default: block(b, layout, counts)
                }
            }
        }
        .listStyle(.sidebar)
        .environment(\.sidebarRowSize, SidebarFit.rowSize(layout, system: system, fitting: fitting))
        .onGeometryChange(for: SidebarRowSize.self) { SidebarFit.size(system: system, height: $0.size.height, rows: rows) } action: { fitting = $0 }
        .contextMenu { SidebarHideItems(); Divider(); PultSidebarStateItems() }
            if SettingsMoved.isShown { SettingsMovedLine() }   // один раз тем, кто обновился с 1.0
            StoreBudgetCounter()   // «Открыто с запуска: N из 150» — появляется только ближе к порогу
            // Групп ещё нет — кнопка здесь (пустого заголовка «Группы» не бывает); есть — «+» у заголовка.
            // Пока профилей мало, нет и её: «Новая группа» остаётся в меню «+».
            if cache.groups.isEmpty, shows(.groups), PultScale.showsNewGroupButton(counts.active, groups: 0) {
                Button { ProfileGroupEditing.createAndRename() } label: { Label("Новая группа", systemImage: "folder.badge.plus") }
                    .buttonStyle(.hitBorderless(glow: false))
                    .help("Создать группу профилей и сразу ввести её название. Профили можно перетащить на группу из таблицы")
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack(spacing: 0) {
                SidebarSettingsRow(model: model)
                TabLoadButton().padding(.trailing, 10)
            }
        }
    }

    /// Стоит ли таблица на этом разделе: скрытое, но открытое через ⌘K остаётся в меню.
    private func at(_ s: ProfilesModel.Section) -> Bool { model.pane == .profiles && profiles.section == s }
    private var inGroup: Bool {
        if case .group = model.renaming { return true }   // новую группу называют прямо в меню
        if model.pane == .profiles, case .group = profiles.section { return true }
        return false
    }
    private var inTag: Bool { if model.pane == .profiles, case .tag = profiles.section { return true }; return false }
    private func shows(_ i: SidebarLayout.Item, _ selected: Bool = false) -> Bool { SidebarLayout.current.shows(i, selected: selected) }

    /// Группа строк. Верх — без заголовка (самое частое, как «Входящие» в Mail); у остальных — системный заголовок со стрелкой
    /// или тонкая черта (`SidebarLayout.rules`). Все строки скрыты — нет и заголовка; своя группа видна и пустой.
    /// Строки внутри группы переставляются мышью прямо здесь.
    @ViewBuilder private func block(_ b: SidebarLayout.Block, _ layout: SidebarLayout, _ counts: SidebarCounts) -> some View {
        let shown = layout.items(in: b).filter { showsRow($0, counts) }
        let pins = b == .pins ? layout.pins : []
        if b == .main {
            blockRows(b, shown, pins, counts)
        } else if !shown.isEmpty || !pins.isEmpty || b.isOwn {
            if layout.rules {
                // Без `Section`: у раздела без заголовка система добавила бы свой промежуток к черте, и меню растянулось бы.
                SidebarBlockRule(block: b)
                if !layout.isCollapsed(b) { blockRows(b, shown, pins, counts) }
            } else {
                Section(isExpanded: SidebarLayout.expanded(b)) { blockRows(b, shown, pins, counts) } header: { SidebarBlockHeader(block: b) }
            }
        }
    }

    @ViewBuilder private func blockRows(_ b: SidebarLayout.Block, _ shown: [SidebarLayout.Item], _ pins: [SidebarLayout.Pin], _ counts: SidebarCounts) -> some View {
        ForEach(shown) { i in
            if case .pane(let p) = i { paneRow(p, count: paneCount(p)) } else { profileRow(i, counts) }
        }
        .onMove { from, to in SidebarLayout.edit { $0.reorder(b, shown: shown, from: from, to: to) } }
        ForEach(pins) { SidebarPinRow(pin: $0) }
    }

    private func showsRow(_ i: SidebarLayout.Item, _ counts: SidebarCounts) -> Bool {
        switch i {
        case .pane(let p): shows(i, model.pane == p)   // «Главную» скрыть нельзя — `shows` это знает
        default: showsProfileRow(i, counts)
        }
    }

    /// Число справа у строки раздела: напоминания на сегодня, новое во «Входящих», прокси, непрочитанные письма.
    private func paneCount(_ p: ControlPane) -> Int? {
        switch p {
        case .today: ProfileReminders.shared.today.count
        case .inbox: UnreadCenter.shared.inboxCount
        case .proxies: BrowserApp.shared.proxies.proxies.count
        case .mail: mailUnread.count > 0 ? mailUnread.count : nil
        default: nil
        }
    }

    private func showsProfileRow(_ i: SidebarLayout.Item, _ counts: SidebarCounts) -> Bool {
        switch i {
        case .all: shows(.all, model.pane == .profiles && model.sidebarSelection == .profiles(.all))
        // Мало профилей — «Открытых» и пустого «Архива» нет (`PultScale`); выбранный раздел остаётся.
        case .running: PultScale.showsRunning(counts.active, selected: at(.running)) && shows(.running, at(.running))
        case .attention: ProfileAttention.sidebarCount != nil && shows(.attention, ProfileAttention.shared.isOn)   // есть жёлтые или красные
        case .archive: PultScale.showsArchive(counts.active, archived: counts.archived, selected: at(.archived)) && shows(.archive, at(.archived))
        default: false
        }
    }

    @ViewBuilder private func profileRow(_ i: SidebarLayout.Item, _ counts: SidebarCounts) -> some View {
        switch i {
        case .all:
            row(i, count: counts.active).tag(ControlSidebarItem.profiles(.all))
                .contextMenu { SidebarHideItems(item: i, start: .profiles(.all)) }
        case .running:
            row(i, count: counts.running).tag(ControlSidebarItem.profiles(.running))
                .contextMenu { SidebarHideItems(item: i, start: .profiles(.running)) }
        case .attention:
            row(i, count: ProfileAttention.sidebarCount).tag(ControlSidebarItem.attention)
                .contextMenu {
                    Button(WorkSetActions.openAllTitle) { WorkSet.openAndTile(ProfileAttention.profiles) }
                    Divider()
                    SidebarHideItems(item: i, start: .attention)
                }
        case .archive:
            row(i, count: counts.archived).tag(ControlSidebarItem.profiles(.archived))
                .dropDestination(for: String.self) { items, _ in profiles.drop(items, on: .archived) }
                .contextMenu { SidebarHideItems(item: i, start: .profiles(.archived)) }
        default: EmptyView()
        }
    }

    private func tagsSection(_ tags: [ProfileTag], _ counts: SidebarCounts) -> some View {
        Section(isExpanded: $tagsExpanded) {
            ForEach(tags) { t in
                tagRow(t.name, count: counts.byTag[t.name] ?? 0)
                    .tag(ControlSidebarItem.profiles(.tag(t.name)))
                    .dropDestination(for: String.self) { items, _ in profiles.drop(items, on: .tag(t.name)) }
                    .contextMenu {
                        Button(WorkSetActions.openAllTitle) { WorkSet.openAndTile(WorkSet.profiles(tagged: t.name)) }
                        Button("Переименовать") { model.renaming = .tag(t.name) }
                        LaunchStartToggle(item: .profiles(.tag(t.name)))
                    }
            }
        } header: {
            SidebarSectionHeader(item: .tags, count: tags.count, expanded: tagsExpanded).contextMenu { SidebarHideItems(item: .tags) }
        }
    }

    /// «Группы»: «+» у заголовка, порядок — мышью или в меню строки.
    @ViewBuilder private func groupsSection(_ groups: [ProfileGroup], _ counts: SidebarCounts) -> some View {
        let store = BrowserApp.shared.profiles
        Section(isExpanded: $groupsExpanded) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                groupRow(g, count: counts.byGroup[g.id] ?? 0)
                    .tag(ControlSidebarItem.profiles(.group(g.id)))
                    .dropDestination(for: String.self) { items, _ in profiles.drop(items, on: .group(g.id)) }
                    .contextMenu {
                        Button(WorkSetActions.openAllTitle) { WorkSet.openAndTile(WorkSet.profiles(inGroup: g.id)) }
                        Button("Переименовать") { model.renaming = .group(g.id) }
                        Menu("Цвет") {
                            ForEach(ProfileColor.allCases, id: \.self) { c in
                                Button(c.title) { store.setGroupColor(g.id, c) }
                            }
                        }
                        Button("Выше") { store.moveGroups(from: [i], to: i - 1) }.disabled(i == 0)
                        Button("Ниже") { store.moveGroups(from: [i], to: i + 2) }.disabled(i == groups.count - 1)
                        LaunchStartToggle(item: .profiles(.group(g.id)))
                        Divider()
                        Button("Удалить группу (профили останутся)") { profiles.deleteGroup(g.id) }
                    }
            }
            .onMove { store.moveGroups(from: $0, to: $1) }
        } header: {
            HStack(spacing: 6) {
                SidebarSectionHeader(item: .groups, count: groups.count, expanded: groupsExpanded)
                Button { ProfileGroupEditing.createAndRename() } label: { Image(systemName: "plus") }
                    .buttonStyle(.hitBorderless)
                    .help("Создать группу профилей и сразу ввести её название. Профили можно перетащить на группу из таблицы")
                    .accessibilityLabel(Text("Новая группа"))
            }
            .contextMenu { SidebarHideItems(item: .groups) }
        }
    }

    /// Группа: папка цветом группы, справа системный счётчик. При переименовании — поле прямо в строке.
    @ViewBuilder private func groupRow(_ g: ProfileGroup, count: Int) -> some View {
        Label {
            if model.renaming == .group(g.id) {
                SidebarRenameField(initial: g.name) { ProfileGroupEditing.rename(g.id, to: $0) }
            } else {
                Text(g.name).lineLimit(1)
            }
        } icon: {
            Image(systemName: "folder.fill").foregroundStyle(Color(nsColor: ProfileColorPalette.color(g.color)))
        }
        .badge(SidebarLayout.current.noCounts ? 0 : count)
    }

    @ViewBuilder private func tagRow(_ name: String, count: Int) -> some View {
        Label {
            if model.renaming == .tag(name) {
                SidebarRenameField(initial: name) { profiles.renameTag(name, to: $0) }
            } else {
                Text(name).lineLimit(1)
            }
        } icon: {
            Image(systemName: "tag")
        }
        .badge(SidebarLayout.current.noCounts ? 0 : count)
    }

    /// Строка раздела: значок, название в одну строку, справа системный счётчик (`.badge`, как в Mail; ноль не рисуется).
    /// Название, значок и цвет — свои, если человек их сменил (`SidebarLayout`). Значок заполненный и цветной; у выбранной
    /// строки и при «одноцветных значках» цвет отдаётся системе: на подсветке она сама делает значок читаемым.
    private func row(_ i: SidebarLayout.Item, count: Int?) -> some View {
        let l = SidebarLayout.current
        let picked = model.sidebarSelection == i.selection
        return SidebarLabel(item: i, title: l.title(i), symbol: l.symbol(i), tint: picked || l.mono ? nil : l.tint(i),
                            count: l.noCounts ? 0 : count ?? 0, renaming: model.renaming == .menu(i.id)).equatable()
    }

    private func paneRow(_ p: ControlPane, count: Int? = nil) -> some View {
        row(.pane(p), count: count).tag(ControlSidebarItem.pane(p))
            .contextMenu {
                SidebarHideItems(item: .pane(p), start: .pane(p))
            }
    }
}

/// На переходе меняются лишь две подсветки. Не создаём заново подписи и значки остальных строк.
private struct SidebarLabel: View, Equatable {
    let item: SidebarLayout.Item
    let title: String
    let symbol: String
    let tint: Color?
    let count: Int
    let renaming: Bool

    var body: some View {
        Label {
            if renaming {
                SidebarRenameField(initial: title) { text in SidebarLayout.edit { $0.setName(text, for: item.id, usual: item.title) } }
            } else {
                Text(title).lineLimit(1)
            }
        } icon: {
            if let tint { Image(systemName: symbol).symbolVariant(.fill).foregroundStyle(tint) }
            else { Image(systemName: symbol).symbolVariant(.fill) }
        }
        .badge(count)
    }
}

/// Синхронизатор: пока окон меньше двух — пустое состояние со значком и одной кнопкой, а не форма с выключенными кнопками.
struct SyncPane: View {
    @ObservedObject var session: SyncSession
    @State private var tick = 0

    /// Показывать пустое состояние: синхронизация не идёт и окон браузера меньше двух.
    static func showsEmptyState(windows: Int, running: Bool) -> Bool { !running && windows < 2 }

    var body: some View {
        let _ = tick
        Group {
            if Self.showsEmptyState(windows: BrowserApp.shared.windows.controllers.count, running: session.isRunning) {
                SyncEmptyView()
            } else {
                SyncView(session: session)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kabanWindowsChanged)) { _ in tick += 1 }
    }
}

/// Счётчики бокового меню за один проход по профилям в памяти.
struct SidebarCounts: Equatable {
    var active = 0
    var archived = 0
    var running = 0
    var byGroup: [UUID: Int] = [:]
    var byTag: [String: Int] = [:]
    var byStage: [UUID: Int] = [:]

    @MainActor private static var last: (store: ObjectIdentifier, version: Int, stages: [ProfileStage], running: Set<UUID>, counts: SidebarCounts)?
    /// Сколько раз счётчики пересчитаны (для проверок).
    @MainActor private(set) static var passes = 0

    /// Счётчики для меню: проход по всем профилям — только когда сменились профили, теги, этапы или открытые окна,
    /// а не на каждую смену раздела и перерисовку. Запись тегов тоже меняет `version` хранилища.
    @MainActor static func current(_ store: ProfileStore, running: Set<UUID>, tagMap: [UUID: [String]]) -> SidebarCounts {
        let id = ObjectIdentifier(store), stages = store.stages
        if let l = last, l.store == id, l.version == store.version, l.running == running, l.stages == stages { return l.counts }
        let c = SidebarCounts(profiles: store.profiles, running: running, tagMap: tagMap)
        passes += 1
        last = (id, store.version, stages, running, c)
        return c
    }

    init(profiles: [Profile], running: Set<UUID>, tagMap: [UUID: [String]]) {
        self.running = running.count
        var byStatus: [String: Int] = [:]   // сначала по строкам: этап ищется один раз на название, а не на профиль
        defer { for (s, n) in byStatus { if let id = ProfileStages.stage(s)?.id { byStage[id, default: 0] += n } } }
        for p in profiles {
            switch p.state {
            case .archived: archived += 1
            case .active:
                active += 1
                if !p.status.isEmpty { byStatus[p.status, default: 0] += 1 }
                if let g = p.groupID { byGroup[g, default: 0] += 1 }
                for t in tagMap[p.id] ?? [] { byTag[t, default: 0] += 1 }
            case .pendingDeletion: break
            }
        }
    }
}
