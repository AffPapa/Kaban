// Вид раздела «Профили»: таблица, полосы над ней, карточка справа, панель окна.
import AppKit
import SwiftUI

/// Хранение видимости и ширины столбцов таблицы профилей между запусками.
enum ProfilesTableColumns {
    static let key = "profiles.table.columns.v1"

    static func decode(_ data: Data) -> TableColumnCustomization<ProfileRow> {
        (try? JSONDecoder().decode(TableColumnCustomization<ProfileRow>.self, from: data)) ?? TableColumnCustomization()
    }

    static func encode(_ c: TableColumnCustomization<ProfileRow>) -> Data { (try? JSONEncoder().encode(c)) ?? Data() }

    /// Столбцы, скрытые по умолчанию (включаются в меню заголовка таблицы): номер ищется через «#5» и виден в карточке.
    static let hiddenByDefault: Set<String> = ["number", "note", "lastOpened"]

    /// Столбцы, которые человек включил сам, пока они были спрятаны «потому что пусто» (`PultScale.autoHidden`):
    /// такой столбец больше не прячется никогда. Имена через запятую.
    static let pinnedKey = "profiles.table.columns.pinned.v1"

    static func pinned(_ raw: String) -> Set<String> { Set(raw.split(separator: ",").map(String.init)) }

    /// Столбцы, которые сейчас прячутся сами: в столбце пусто, человек его видимость не менял.
    @MainActor
    static func autoHidden(_ c: TableColumnCustomization<ProfileRow>, pinned: Set<String>) -> [String] {
        PultScale.autoHidden(data: PultScale.columnData()) { c[visibility: $0] == .automatic && !pinned.contains($0) }
    }

    /// Что показать таблице: выбор человека, поверх него — спрятанное нами (пустые столбцы и столбец по смыслу раздела).
    static func shown(_ stored: TableColumnCustomization<ProfileRow>, auto: [String], forced: String?) -> TableColumnCustomization<ProfileRow> {
        var c = stored
        for id in auto { c[visibility: id] = .hidden }
        if let forced { c[visibility: forced] = .hidden }
        return c
    }

    /// Что запомнить, когда таблица вернула видимость столбцов (человек что-то поменял в меню заголовка):
    /// спрятанное нами остаётся «как было», а столбец, который человек включил сам, — включён и больше не прячется.
    static func stored(_ new: TableColumnCustomization<ProfileRow>, over old: TableColumnCustomization<ProfileRow>,
                       auto: [String], forced: String?, pinned: Set<String>) -> (columns: TableColumnCustomization<ProfileRow>, pinned: Set<String>) {
        var c = new
        var pins = pinned
        for id in auto where id != forced {
            if c[visibility: id] == .hidden {
                c[visibility: id] = old[visibility: id]
            } else {
                c[visibility: id] = .visible
                pins.insert(id)
            }
        }
        if let forced { c[visibility: forced] = old[visibility: forced] }
        return (c, pins)
    }

    /// Столбец, который не имеет смысла в разделе: внутри группы — «Группа», внутри тега — «Теги».
    static func forcedHidden(in section: ProfilesModel.Section) -> String? {
        switch section {
        case .group: return "group"
        case .tag: return "tags"
        default: return nil
        }
    }
}

/// Общая колонка карточки на «Главной» и в «Профилях». Стабильное место сохраняет столбцы таблицы.
struct ProfileCardColumn: ViewModifier {
    @ObservedObject var model: ProfilesModel

    var deferred = false
    @State private var built = false
    func body(content: Content) -> some View {
        if deferred && !built && !model.inspectorShown {
            content
        } else {
            content.inspector(isPresented: model.cardBinding) {
                ProfileInspector(model: model).fitsWindowHeight().inspectorColumnWidth(min: 380, ideal: 400, max: 480)
            }
            .onAppear { if deferred { built = true } }
        }
    }
}

struct ProfilesDashboard: View {
    @ObservedObject var model: ProfilesModel
    /// Таблица стоит на «Главной»: над ней полоса `HomeHeader`. Число — `ControlCenterModel.tick`; nil — раздел «Профили».
    var home: Int?
    /// Таблица стоит блоком на странице «Главной» (`HomeTableBlock`): число — высота самой таблицы. Поиск, фильтр и столбцы —
    /// строкой над ней, полоса массовых действий — под ней; панель инструментов и карточку держит страница.
    var embedded: CGFloat?
    @AppStorage(ProfilesTableColumns.key) private var columnsData = Data()
    @State private var columns = TableColumnCustomization<ProfileRow>()
    @State private var columnsLoaded = false
    @AppStorage(ProfilesTableColumns.pinnedKey) private var pinnedColumns = ""
    /// Текст поля поиска — в объекте, за которым раздел не следит: буква в поле не перерисовывает таблицу (`ProfileSearchRelay`).
    @Environment(\.nativePultBar) private var nativeBar
    @State private var gridOwner = ProfileGridHost.Owner()
    @State private var search = ProfileSearchRelay()
    /// Раздел достаточно широк для полной панели (`PultScale.roomyFrom`); в тесном окне поле поиска главнее.
    @State private var roomy = true
    /// Раздел так широк, что «Фильтр» и «Столбцы» подписаны словами (`PultScale.wordsFrom`); уже — значок и подсказка.
    @State private var wide = true

    @ViewBuilder var body: some View {
        if let embedded { block(height: embedded) } else { whole }
    }

    /// Таблица блоком «Главной».
    private func block(height: CGFloat) -> some View {
        let _ = model.tick
        let own = ProfileColumnsMemory.openList(model)?.columns
        let auto = ProfilesTableColumns.autoHidden(own?.choice ?? columns, pinned: own == nil ? ProfilesTableColumns.pinned(pinnedColumns) : [])
        let ids = model.selection.count >= 2 ? model.selectedVisible : []
        // Что стоит над таблицей, решает `PultScale.homeBar`: пока профилей единицы, строки нет совсем (H9).
        let bar = PultScale.homeBar(PultScale.count, searching: !model.query.isEmpty,
                                    filterActive: model.quickFilter.isActive || model.activeList != nil, lists: ProfileSavedLists.all.count)
        return VStack(spacing: 0) {
            if !bar.isEmpty {
                HStack(spacing: 8) {
                    if bar.contains(.search) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                        TextField("Найти профиль", text: search.binding(for: model)).textFieldStyle(.plain).frame(maxWidth: 260)
                            .accessibilityLabel("Поиск по профилям")
                    }
                    Spacer(minLength: 8)
                    if bar.contains(.filter) { ProfileFilterButton(model: model, titled: true) }
                    if bar.contains(.columns) { ProfileColumnsButton(model: model, titled: true) }
                }
                .controlSize(.small)
                .padding(.horizontal, 12).frame(height: 34)
            }
            NewProfileHintLine()
            ProfileBatchBanner(model: model)
            if model.isFiltered { FilterBanner(model: model) }
            Divider()
            // Таблица сама просит ширину всех своих столбцов и растянула бы страницу: место ей отмеряет страница.
            GeometryReader { g in
                table(auto: auto, quiet: PultScale.isQuiet(PultScale.count)).frame(width: g.size.width, height: g.size.height)
            }
            .frame(height: height)
            if ids.count >= 2 { BulkBar(model: model, ids: ids) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .modifier(DocPlate(radius: 12))
        .onChange(of: model.query) { _, q in search.follow(q) }
        .sheet(isPresented: $model.creating) { ProfileCreateSheet(model: model) }
        .onChange(of: columnsData) { _, data in
            let fresh = ProfilesTableColumns.decode(data)
            if columnsLoaded, fresh != columns { columns = fresh }
        }
        .onAppear {
            guard !columnsLoaded else { return }
            columns = ProfilesTableColumns.decode(columnsData)
            columnsLoaded = true
            search.follow(model.query)
        }
    }

    private var whole: some View {
        let _ = model.tick
        let scale = PultScale.count   // мало профилей — панель проще (`PultScale`); от девяти — как всегда
        // Пустые столбцы («Аккаунты», «Группа», «Теги», «Этап») прячутся сами. Открыт свой список со своими
        // столбцами — выбор берётся у него (`ProfileListColumns`).
        let own = ProfileColumnsMemory.openList(model)?.columns
        let auto = ProfilesTableColumns.autoHidden(own?.choice ?? columns, pinned: own == nil ? ProfilesTableColumns.pinned(pinnedColumns) : [])
        return table(auto: auto, quiet: PultScale.isQuiet(scale))
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    FirstStepsLine(model: model, profiles: scale)   // самый первый запуск: три шага с галочками
                    if let home { HomeHeader(tick: home, attentionOn: model.quickFilter == ProfileQuickFilter(attention: true)) }
                    NewProfileHintLine()   // первые разы после «+»: что делать с новой строкой
                    ProfileBatchBanner(model: model)
                    AutoWarmSummaryLine()
                    WarmNowLine()
                    StoreBudgetLine()
                    ProxyGateSummaryLine()
                    ProfileStateLines(model: model)   // «Требует внимания»: починка одной кнопкой; «Открытые»: раскладка окон
                    if model.isFiltered { FilterBanner(model: model) }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                let ids = model.selection.count >= 2 ? model.selectedVisible : []
                if ids.count >= 2 { BulkBar(model: model, ids: ids) }
            }
            .onGeometryChange(for: Bool.self) { $0.size.height >= HomeStrip.tallFrom } action: { HomeCursor.shared.fit(tall: $0) }
            // Верх раздела — общим средством (`PaneTop`): поиск, а у «Всех профилей» ещё кнопки одной группой и «+ Профиль».
            // Стоит до карточки (`.inspector`), как раньше стоял поиск: поле остаётся над таблицей.
            .paneTop(home != nil ? .today : .profiles,
                     Self.top(model, search: search.binding(for: model), profiles: scale, home: home != nil, roomy: roomy, wide: wide, native: nativeBar))
            .onChange(of: model.query) { _, q in search.follow(q) }
            .modifier(ProfileCardColumn(model: model, deferred: nativeBar))
            .toolbar {
                // «Главная» с таблицей: её кнопки как были (K6 её не трогал). У «Всех профилей» кнопки объявляет `Self.top`.
                if home != nil && !nativeBar {
                    let filterOn = model.quickFilter.isActive || model.activeList != nil, lists = ProfileSavedLists.all.count
                    let items = PultScale.toolbar(scale, filterActive: filterOn, lists: lists, home: true, roomy: roomy)
                    ToolbarItemGroup {
                        if PultScale.showsSettingsButton(roomy: roomy) { PultSettingsButton() }
                        if items.contains(.homeCustomize) { HomeCustomizeButton() }
                        if items.contains(.filter) { ProfileFilterButton(model: model, titled: wide) }
                        if items.contains(.columns) { ProfileColumnsButton(model: model, titled: wide) }
                        Button { model.inspectorShown.toggle() } label: { Label("Карточка профиля", systemImage: "sidebar.right") }
                            .help("Показать или скрыть карточку профиля (⌥⌘I)")
                            .keyboardShortcut("i", modifiers: [.command, .option])
                    }
                    ToolbarItem {
                        NewProfileToolbarMenu(model: model, titled: PultScale.plusHasTitle(scale, roomy: roomy, filterActive: filterOn, lists: lists)).equatable()
                    }
                }
            }
            // Ширина раздела вместе с карточкой: от неё зависит состав панели.
            .onGeometryChange(for: Bool.self) { Double($0.size.width) >= PultScale.roomyFrom } action: { roomy = $0 }
            .onGeometryChange(for: Bool.self) { Double($0.size.width) >= PultScale.wordsFrom } action: { wide = $0 }
            .onChange(of: roomy) { _, now in if !now { ProfileColumnsMemory.relayoutToolbar() } }
            .sheet(isPresented: $model.creating) { ProfileCreateSheet(model: model) }
            // Общие столбцы поменяли со стороны («Обычные столбцы» и его «Вернуть»).
            .onChange(of: columnsData) { _, data in
                let fresh = ProfilesTableColumns.decode(data)
                if columnsLoaded, fresh != columns { columns = fresh }
            }
            .onAppear {
                guard !columnsLoaded else { return }
                columns = ProfilesTableColumns.decode(columnsData)
                columnsLoaded = true
                search.follow(model.query)
            }
    }

    /// Что таблица профилей кладёт в строку окна. «Все профили»: фильтр, столбцы и карточка одной группой, «+ Профиль»,
    /// поиск; состав — то же правило `PultScale.toolbar` (с ростом числа профилей кнопки только добавляются).
    /// «Главная» с таблицей: только поиск — её кнопки остаются в её `.toolbar`.
    static func top(_ model: ProfilesModel, search: Binding<String>, profiles: Int, home: Bool, roomy: Bool, wide: Bool, native: Bool = false) -> PaneTop {
        let field = PaneTop.Search(search, prompt: PultScale.searchPrompt(profiles, home: home))
        if home && !native { return PaneTop(search: field) }
        let f = model.quickFilter
        let filterOn = f.isActive || model.activeList != nil, lists = ProfileSavedLists.all.count
        let bar = PultScale.toolbar(profiles, filterActive: filterOn, lists: lists, home: home, roomy: roomy)
        var items: [PaneTop.Item] = []
        if bar.contains(.homeCustomize) {
            items.append(.button(String(localized: "Настроить «Главную»"), symbol: "slider.horizontal.3",
                                 help: String(localized: "Настроить «Главную»")) {
                PanePopover.toggle("profiles.home") { _ in HomeCustomizer(quiet: PultScale.isQuiet(PultScale.count)) }
            })
        }
        if bar.contains(.filter) {
            items.append(.button(String(localized: "Фильтр"), symbol: f.isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                                 help: f.isActive ? String(localized: "Фильтр: \(f.title)") : String(localized: "Показать только профили, которые подходят под все выбранные условия. В одном условии можно отметить несколько значений"),
                                 titled: wide) {
                PanePopover.toggle("profiles.filter") { close in ProfileFilterPopover(model: model, close: close) }
            })
        }
        if bar.contains(.columns) {
            items.append(.button(String(localized: "Столбцы"), symbol: "tablecells",
                                 help: String(localized: "Какие столбцы показывать и в каком порядке. Ширину меняют границей заголовка столбца"), titled: wide) {
                PanePopover.toggle("profiles.columns") { _ in ProfileColumnsPopover(model: model) }
            })
        }
        items.append(.button(String(localized: "Карточка профиля"), symbol: "sidebar.right", help: String(localized: "Показать или скрыть карточку профиля (⌥⌘I)"),
                             key: KeyboardShortcut("i", modifiers: [.command, .option])) { model.inspectorShown.toggle() })
        let titled = PultScale.plusHasTitle(profiles, roomy: roomy, filterActive: filterOn, lists: lists)
        return PaneTop(search: field,
                       create: .view(String(localized: "Профиль"), help: String(localized: "Новый профиль (⌘N). Стрелка — другие способы"),
                                     NewProfileToolbarMenu(model: model, titled: titled).equatable()),
                       items: items)
    }

    /// Видимость столбцов: что выбрал пользователь, плюс скрытый по смыслу раздела столбец (выбор пользователя не трогаем).
    private func columnsBinding(auto: [String]) -> Binding<TableColumnCustomization<ProfileRow>> {
        let forced = ProfilesTableColumns.forcedHidden(in: model.section)
        return Binding(
            get: { ProfilesTableColumns.shown(ProfileColumnsMemory.openList(model)?.columns?.choice ?? columns, auto: auto, forced: forced) },
            set: { new in
                // Открыт свой список: видимость столбцов запоминает он, общие остаются как были.
                if let list = ProfileColumnsMemory.openList(model) {
                    let base = list.columns?.choice ?? columns
                    let r = ProfilesTableColumns.stored(new, over: base, auto: auto, forced: forced, pinned: [])
                    ProfileColumnsMemory.setChoice(list.id, r.columns, model: model)
                    return
                }
                let pins = ProfilesTableColumns.pinned(pinnedColumns)
                let r = ProfilesTableColumns.stored(new, over: columns, auto: auto, forced: forced, pinned: pins)
                if r.pinned != pins { pinnedColumns = r.pinned.sorted().joined(separator: ",") }
                columns = r.columns
                columnsData = ProfilesTableColumns.encode(r.columns)
            })
    }

    static let rowHeight: CGFloat = 24

    /// Таблица раздела (`Grid/ProfileGridController.swift`): строки, выделение и сортировку берёт у модели сама.
    private func table(auto: [String], quiet: Bool) -> some View {
        // «Личный · обычный браузер» — пока профилей мало; от девяти строка как всегда (и базу ради неё не читаем).
        let personal = quiet ? BrowserApp.shared.database.personalProfileID : nil
        let _ = model.tableRendered()   // всё пришедшее до этой перерисовки — на экране (см. `BulkRefresh`)
        return ProfileGridHost(model: model, owner: gridOwner, personal: personal, forcedHidden: ProfilesTableColumns.forcedHidden(in: model.section),
                               columns: columnsBinding(auto: auto))
            .overlay {
                // Блоку «Главной» хватает одной строки: приветствие и крупные пустые состояния — у раздела «Профили».
                if embedded == nil { emptyState } else if model.rows.isEmpty {
                    Text(model.isFiltered ? "Под поиск и фильтр ничего не подошло" : "Профилей нет").foregroundStyle(.secondary)
                }
            }
            // Ширина таблицы — она же ширина полосы массовых действий: по ней полоса сразу строится в нужном виде.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { BulkBarFit.barWidth = $0 }
    }

    private var allProfiles: some View {
        Button("Все профили") { ControlCenter.model.sidebarSelection = .profiles(.all) }.buttonStyle(.borderedProminent)
    }

    @ViewBuilder private var emptyState: some View {
        if ProfilesWelcome.shouldShow(model) {
            ProfilesWelcome(model: model)   // первый запуск: только «Личный» и ни одного прокси
        } else if model.rows.isEmpty {
            if !model.query.isEmpty {
                ContentUnavailableView.search(text: model.query)
            } else if let lost = model.quickFilter.lost {
                LostConditionState(model: model, lost: lost)
            } else if model.quickFilter.isActive {
                ContentUnavailableView {
                    Label("Нет профилей под фильтр", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(model.quickFilter.title)
                } actions: {
                    Button("Сбросить фильтр") { model.quickFilter = ProfileQuickFilter() }
                }
            } else if ProfileAttention.shared.isOn {
                AttentionEmptyState()
            } else if model.section == .running {
                ContentUnavailableView {
                    Label("Нет открытых профилей", systemImage: "play.circle")
                } description: {
                    Text("Откройте профиль двойным щелчком или кнопкой ▶ в разделе «Все профили».")
                } actions: { allProfiles }
            } else if model.section == .archived {
                ContentUnavailableView {
                    Label("Архив пуст", systemImage: "archivebox")
                } description: {
                    Text("Сюда попадают профили, убранные в архив. Их можно вернуть.")
                } actions: { allProfiles }
            } else {
                ContentUnavailableView {
                    Label("Профилей нет", systemImage: "person.crop.circle.badge.plus")
                } description: {
                    Text("Профиль — отдельный браузер со своими куки, прокси и устройством.")
                } actions: {
                    Button("Новый профиль") { model.quickCreate() }.buttonStyle(.borderedProminent)
                    Button("Создать несколько…") { ProfileBatchCreator.show(groupID: model.currentGroup) }
                }
            }
        }
    }
}

/// «+»: щелчок — новый профиль, стрелка — другие способы (несколько сразу, из файла, группа, шаблоны).
/// `titled` — пока профилей мало, кнопка подписана словами «Новый профиль»; делает она то же самое.
/// Отдельным сравнимым видом: иначе система разбирает меню заново на каждую перерисовку раздела.
struct NewProfileToolbarMenu: View, Equatable {
    let model: ProfilesModel
    let titled: Bool

    nonisolated static func == (a: Self, b: Self) -> Bool { a.model === b.model && a.titled == b.titled }

    var body: some View {
        if titled { plusMenu.labelStyle(.titleAndIcon) } else { plusMenu }
    }

    private var plusMenu: some View {
        Menu {
            NewProfileMenuItems(model: model)
            Button("Перенести профили…") { model.transfer(model.selectedVisible.isEmpty ? model.rows.map(\.id) : model.selectedVisible) }
            Divider()
            Button("Новая группа") { ProfileGroupEditing.createAndRename() }
            Button("Шаблоны профилей…") { ProfileTemplateSheets.showManager() }
        } label: {
            Label("Профиль", systemImage: "plus")   // подпись у «+» — одним словом, как во всех разделах (K6)
        } primaryAction: {
            model.quickCreate()
        }
        .help("Новый профиль (⌘N). Стрелка — другие способы")
    }
}
