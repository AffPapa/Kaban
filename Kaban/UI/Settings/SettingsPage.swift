// «Настройки» как вкладка окна браузера: список разделов слева, читаемая колонка справа, поиск сверху.
import AppKit
import SwiftUI

/// Выбранный раздел и поиск. Настройки общие для всех окон, поэтому и состояние одно: открыли во втором окне — раздел тот же.
@MainActor
final class SettingsPageModel: ObservableObject {
    static let shared = SettingsPageModel()
    @Published var selected: SettingsTab = SettingsWindow.savedTab
    @Published var query = ""

    /// Перейти к разделу или к строке: поиск очищается, строка подсвечивается.
    func go(_ section: SettingsTab?, row: SettingsRow?) {
        query = ""
        if let row { selected = row.tab } else if let section { selected = section }
        UserDefaults.standard.set(selected.rawValue, forKey: SettingsWindow.lastTabKey)
        if let row { SettingsLive.shared.highlight(row) } else { SettingsLive.shared.changed() }
    }

    /// Строки, подходящие под запрос: по названию, по другим словам (на двух языках) и по названию раздела.
    static func matches(_ query: String) -> [SettingsRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return SettingsRow.allCases.filter { r in
            r.title.localizedCaseInsensitiveContains(q) || r.keywords.contains { $0.localizedCaseInsensitiveContains(q) }
                || r.tab.title.localizedCaseInsensitiveContains(q)
        }
    }
}

/// Вид вкладки: кладётся в область страницы вместо WKWebView.
final class SettingsPageHost: NSHostingView<SettingsPageView> {
    required init(rootView: SettingsPageView) {
        super.init(rootView: rootView)
        sizingOptions = []   // размер задаёт окно: вид не распирает его и не просит своей высоты
        setAccessibilityIdentifier("KabanSettingsPage")
    }

    convenience init() { self.init(rootView: SettingsPageView()) }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

struct SettingsPageView: View {
    /// Уже этой ширины список слева не держится: разделы встают значками в одну строку сверху.
    static let compactWidth: CGFloat = 640
    /// Колонка настроек не шире: длинная строка в большой вкладке читается плохо.
    static let columnWidth: CGFloat = 720

    /// Страница лежит в пульте (раздел «Настройки»): слово «Настройки» уже есть в левом меню, поле поиска — в строке окна
    /// (`.searchable`, ⌘F), колонка прижата к списку разделов. Во вкладке окна профиля — как раньше: шапка с поиском.
    var inPult = false

    @ObservedObject private var model = SettingsPageModel.shared
    @ObservedObject private var live = SettingsLive.shared

    var body: some View {
        if inPult {
            core.paneTop(.settings, PaneTop(search: .init($model.query, prompt: String(localized: "Найти настройку"))))
        } else {
            core
        }
    }

    private var core: some View {
        VStack(spacing: 0) {
            if inPult { pultNote } else { header }
            Divider()
            GeometryReader { geo in
                if geo.size.width < Self.compactWidth {
                    VStack(spacing: 0) { compactBar; Divider(); detail }
                } else {
                    HStack(spacing: 0) { sidebar; Divider(); detail }
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { title; Spacer(minLength: 12); searchField(width: 220) }
            VStack(alignment: .leading, spacing: 8) { title; searchField(width: nil) }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    /// Вместо шапки в пульте — одна строка пояснения (заголовок и поиск вынесены в строку окна).
    private var pultNote: some View {
        Text("Общие для всех профилей и окон. Изменения действуют сразу.").settingNote().summaryLineText()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 8)
    }

    private var title: some View {
        HStack(spacing: 12) {
            Image(systemName: SettingsTabInfo.symbol).font(.system(size: 22, weight: .regular)).foregroundStyle(.secondary).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("Настройки").font(.title3.weight(.semibold))
                Text("Общие для всех профилей и окон. Изменения действуют сразу.").settingNote().lineLimit(1)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func searchField(width: CGFloat?) -> some View {
        TextField("Найти настройку", text: $model.query)
            .textFieldStyle(.roundedBorder)
            .frame(width: width)
            .accessibilityIdentifier("KabanSettingsSearch")
    }

    private var sidebar: some View {
        List(selection: Binding(get: { model.selected }, set: { if let t = $0 { model.go(t, row: nil) } })) {
            ForEach(SettingsTab.allCases, id: \.self) { t in
                Label(t.title, systemImage: t.systemImage).tag(t)
            }
        }
        .listStyle(.sidebar)
        .frame(width: 190)
    }

    private var compactBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(SettingsTab.allCases, id: \.self) { t in
                    Button { model.go(t, row: nil) } label: {
                        Label(t.title, systemImage: t.systemImage).labelStyle(.titleAndIcon).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(model.selected == t ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.hitPlain)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
    }

    @ViewBuilder private var detail: some View {
        if model.query.trimmingCharacters(in: .whitespaces).isEmpty {
            SettingsTabView(tab: model.selected, style: .page)
                .id(model.selected)
                .frame(maxWidth: Self.columnWidth)
                .frame(maxWidth: .infinity, alignment: inPult ? .leading : .center)
        } else {
            SettingsSearchResults(query: model.query).frame(maxWidth: Self.columnWidth)
                .frame(maxWidth: .infinity, alignment: inPult ? .leading : .center)
        }
    }
}

/// Результаты поиска внутри вкладки: нажатие ведёт к строке и подсвечивает её.
struct SettingsSearchResults: View {
    let query: String
    @ObservedObject private var model = SettingsPageModel.shared

    var body: some View {
        let found = SettingsPageModel.matches(query)
        if found.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 26)).foregroundStyle(.tertiary)
                Text("Такой настройки нет").font(.headline)
                Text("Попробуйте другое слово: «тема», «пароль», «прогрев».").settingNote()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(found, id: \.self) { r in
                Button { model.go(r.tab, row: r) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: r.tab.systemImage).frame(width: 22).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.title)
                            Text(r.tab.title).settingNote()
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 3)
                }
                .buttonStyle(.hitPlain)
            }
        }
    }
}
