import AppKit
import SwiftUI

/// Столбцы таблицы профилей, как их помнит свой список: состав, порядок и ширина. У списка без такой записи
/// (в том числе записанного прошлой версией) своих столбцов нет — он показывается с общими.
struct ProfileListColumns: Codable, Equatable {
    /// Порядок столбцов слева направо (вместе со спрятанными); пусто — обычный.
    var order: [String] = []
    /// Столбцы, которые человек спрятал сам, и которые сам включил; остальных он не трогал.
    var hidden: [String] = []
    var shown: [String] = []
    /// Ширины, какими их выставил человек.
    var widths: [String: Double] = [:]

    init(order: [String] = [], hidden: [String] = [], shown: [String] = [], widths: [String: Double] = [:]) {
        self.order = order; self.hidden = hidden; self.shown = shown; self.widths = widths
    }

    /// Каждое поле необязательное: неполная запись читается, незнакомые столбцы потом просто пропускаются.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        order = (try? c.decodeIfPresent([String].self, forKey: .order)) ?? []
        hidden = (try? c.decodeIfPresent([String].self, forKey: .hidden)) ?? []
        shown = (try? c.decodeIfPresent([String].self, forKey: .shown)) ?? []
        widths = ((try? c.decodeIfPresent([String: Double].self, forKey: .widths)) ?? [:]).filter { $0.value >= 10 && $0.value < 5000 }
    }

    @MainActor
    init(choice: TableColumnCustomization<ProfileRow>, layout: ProfileGridLayout) {
        for id in ProfileGridColumn.all.map(\.id) {
            switch choice[visibility: id] {
            case .hidden: hidden.append(id)
            case .visible: shown.append(id)
            default: break
            }
        }
        order = layout.order
        widths = layout.widths.mapValues { Double($0) }
    }

    /// Видимость столбцов — в том виде, в каком её держит таблица (`ProfilesTableColumns`).
    var choice: TableColumnCustomization<ProfileRow> {
        var c = TableColumnCustomization<ProfileRow>()
        for id in hidden { c[visibility: id] = .hidden }
        for id in shown { c[visibility: id] = .visible }
        return c
    }

    var layout: ProfileGridLayout { ProfileGridLayout(order: order, widths: widths.mapValues { CGFloat($0) }) }
}

/// Чьи столбцы сейчас на таблице: открыт свой список — его (правка столбцов в списке остаётся в списке), иначе общие.
@MainActor
enum ProfileColumnsMemory {
    /// Окно резко сузили (плитка, кнопка увеличения): панель на миг не помещалась, и поле поиска свернулось в кнопку.
    /// Когда лишние кнопки с панели ушли, само оно не разворачивается — панель раскладывается заново.
    static func relayoutToolbar() {
        Task { @MainActor in
            guard let w = ControlCenter.window,
                  let item = w.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first else { return }
            let width = item.preferredWidthForSearchField
            item.preferredWidthForSearchField = width + 1
            item.preferredWidthForSearchField = width
            w.standardWindowButton(.closeButton)?.superview?.superview?.needsLayout = true
        }
    }

    /// Общие столбцы («Все профили» и разделы), как они записаны в настройках программы.
    static func general(_ defaults: UserDefaults = .standard) -> ProfileListColumns {
        ProfileListColumns(choice: ProfilesTableColumns.decode(defaults.data(forKey: ProfilesTableColumns.key) ?? Data()),
                           layout: ProfileGridLayout.load(defaults))
    }

    /// Открытый свой список (nil — открыт раздел, а не список).
    static func openList(_ model: ProfilesModel) -> ProfileSavedList? { model.activeList.flatMap(ProfileSavedLists.list) }

    /// Столбцы для нового списка: те, что сейчас на таблице.
    static func current(_ model: ProfilesModel) -> ProfileListColumns {
        ProfileGridController.shown?.rememberLayout()   // только что потянутая граница — тоже в счёт
        return openList(model)?.columns ?? general()
    }

    /// Человек поменял видимость столбцов в открытом списке.
    static func setChoice(_ id: UUID, _ choice: TableColumnCustomization<ProfileRow>, model: ProfilesModel) {
        guard let list = ProfileSavedLists.list(id) else { return }
        var c = list.columns ?? general()
        let fresh = ProfileListColumns(choice: choice, layout: c.layout)
        c.hidden = fresh.hidden; c.shown = fresh.shown
        write(id, c, model: model)
    }

    /// Человек поменял порядок или ширину столбцов в открытом списке.
    static func setLayout(_ id: UUID, _ layout: ProfileGridLayout, model: ProfilesModel) {
        guard let list = ProfileSavedLists.list(id) else { return }
        var c = list.columns ?? general()
        c.order = layout.order
        c.widths = layout.widths.mapValues { Double($0) }
        write(id, c, model: model)
    }

    private static func write(_ id: UUID, _ columns: ProfileListColumns?, model: ProfilesModel) {
        guard ProfileSavedLists.list(id)?.columns != columns else { return }
        ProfileSavedLists.setColumns(id, columns)
        model.tick += 1
    }

    /// «Общие столбцы»: список забывает свои столбцы и снова показывается с общими — с «Вернуть».
    static func followGeneral(_ id: UUID, model: ProfilesModel) {
        guard let list = ProfileSavedLists.list(id), let old = list.columns else { return }
        write(id, nil, model: model)
        ProfileGridController.shown?.reloadLayout()
        UndoCenter.offer(String(localized: "Список «\(list.name)» показывается с общими столбцами"), actionName: String(localized: "изменение списка")) {
            write(id, old, model: model)
            ProfileGridController.shown?.reloadLayout()
        }
    }

    /// «Обычные столбцы»: общие состав, порядок и ширина — как при первом запуске. С «Вернуть».
    static func resetGeneral(model: ProfilesModel, defaults: UserDefaults = .standard) {
        let keys = [ProfilesTableColumns.key, ProfilesTableColumns.pinnedKey, ProfileGridLayout.key]
        ProfileGridController.shown?.rememberLayout()
        let old = keys.map { defaults.object(forKey: $0) }
        guard old.contains(where: { $0 != nil }) else { return }
        func put(_ values: [Any?]) {
            for (key, value) in zip(keys, values) { defaults.set(value, forKey: key) }
            ProfileGridController.shown?.reloadLayout()
            model.tick += 1
        }
        put([Data(), "", nil])
        UndoCenter.offer(String(localized: "Столбцы таблицы — обычные"), actionName: String(localized: "сброс столбцов")) { put(old) }
    }
}

// MARK: - Кнопка и окошко «Столбцы»

/// Кнопка «Столбцы» рядом с «Фильтром»: то же, что меню заголовка таблицы, но на виду, и с порядком столбцов.
struct ProfileColumnsButton: View {
    @ObservedObject var model: ProfilesModel
    /// В просторном окне — со словом, а не одним значком (`PultScale.wordsFrom`).
    var titled = false
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: { Label("Столбцы", systemImage: "tablecells").labelStyle(PultBarLabelStyle(titled: titled)) }
            .help("Какие столбцы показывать и в каком порядке. Ширину меняют границей заголовка столбца")
            .popover(isPresented: $shown, arrowEdge: .bottom) { ProfileColumnsPopover(model: model) }
    }
}

struct ProfileColumnsPopover: View {
    @ObservedObject var model: ProfilesModel
    /// Таблица, столбцы которой правим; nil — таблицы на экране нет (тогда окошко только показывает состав).
    var grid: ProfileGridController? = ProfileGridController.shown
    /// Порядок меняется у самой таблицы, мимо модели: счётчик перерисовывает окошко.
    @State private var moved = 0

    /// Строка окошка: столбец, показан ли он, можно ли менять.
    struct Row: Identifiable, Equatable {
        let id: String
        let title: String
        var isOn: Bool
        var locked: Bool
    }

    /// Строки окошка в порядке столбцов таблицы. «Профиль» показан всегда; столбец, спрятанный по смыслу раздела
    /// или уступивший место карточке, — серый (как в меню заголовка).
    @MainActor
    static func rows(order: [String], choice: TableColumnCustomization<ProfileRow>, forced: String?, crowded: Set<String>) -> [Row] {
        let titles = Dictionary(uniqueKeysWithValues: ProfileGridColumn.all.map { ($0.id, $0.title) })
        return order.compactMap { id in
            guard let title = titles[id] else { return nil }
            let always = id == ProfileGridColumn.alwaysShown
            return Row(id: id, title: title, isOn: always || !ProfileGridColumn.isHidden(id, in: choice),
                       locked: always || id == forced || crowded.contains(id))
        }
    }

    /// Чьи это столбцы — словами.
    @MainActor
    static func scope(list: ProfileSavedList?) -> String {
        guard let list else { return String(localized: "Общие столбцы: «Все профили», группы, теги, этапы. Свой список помнит свои.") }
        return list.columns == nil
            ? String(localized: "Список «\(list.name)» пока показывается с общими столбцами. Поменяете здесь — он запомнит свои.")
            : String(localized: "Список «\(list.name)» помнит свои столбцы: состав, порядок и ширину.")
    }

    var body: some View {
        let _ = (model.tick, moved)
        let list = ProfileColumnsMemory.openList(model)
        let order = grid?.table.tableColumns.map(\.identifier.rawValue) ?? ProfileGridColumn.all.map(\.id)
        let choice = grid?.columns.wrappedValue ?? (list?.columns ?? ProfileColumnsMemory.general()).choice
        let rows = Self.rows(order: order, choice: choice, forced: grid?.forcedHidden, crowded: grid?.crowdedOut ?? [])
        VStack(alignment: .leading, spacing: 10) {
            Text("Столбцы").font(.headline)
            Text(Self.scope(list: list)).font(.caption).foregroundStyle(.secondary)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    HStack(spacing: 4) {
                        Toggle(row.title, isOn: Binding(get: { row.isOn }, set: { grid?.setColumn(row.id, shown: $0); moved += 1 }))
                            .disabled(row.locked || grid == nil)
                        Spacer(minLength: 8)
                        Button { grid?.moveColumn(row.id, by: -1); moved += 1 } label: { Image(systemName: "chevron.up") }
                            .buttonStyle(.hitBorderless)
                            .disabled(i == 0 || grid == nil)
                            .accessibilityLabel(Text("Левее: \(row.title)"))
                            .help("Сдвинуть столбец левее")
                        Button { grid?.moveColumn(row.id, by: 1); moved += 1 } label: { Image(systemName: "chevron.down") }
                            .buttonStyle(.hitBorderless)
                            .disabled(i == rows.count - 1 || grid == nil)
                            .accessibilityLabel(Text("Правее: \(row.title)"))
                            .help("Сдвинуть столбец правее")
                    }
                }
            }
            Divider()
            HStack {
                if let list {
                    Button("Общие столбцы") { ProfileColumnsMemory.followGeneral(list.id, model: model); moved += 1 }
                        .disabled(list.columns == nil)
                        .help("Список забудет свои столбцы и будет показываться с общими")
                } else {
                    Button("Обычные столбцы") { ProfileColumnsMemory.resetGeneral(model: model); moved += 1 }
                        .help("Вернуть состав, порядок и ширину столбцов, какими они были при первом запуске")
                }
                Spacer()
            }
        }
        .lineLimit(1)
        .padding(16)
        .frame(width: 300)
    }
}
