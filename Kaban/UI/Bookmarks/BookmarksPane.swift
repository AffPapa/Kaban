// Раздел «Закладки и история» пульта: общие закладки и закладки каждого профиля деревом с папками.
import AppKit
import SwiftUI

/// Закладки и история. В строке окна (`PaneTop`, G6) — «+ Закладка» (стрелка рядом — «Новая папка…») и поиск; у истории —
/// «Очистить историю…» и поиск. В разделе сверху — чей набор («Общие» или профиль), «Закладки / История», «Открывать в:»
/// и «…» (порядок, импорт и экспорт): отдельной кнопкой строки окна «…» стоило бы ещё 20–40 мс при входе (замер G6).
/// Раздел открывается на общих закладках: они видны во всех профилях.
struct LibraryPane: View {
    @ObservedObject var model: ControlCenterModel
    @ObservedObject private var scope = BookmarkScope.shared
    @State private var query = ""
    /// Растёт после «Очистить историю…»: список истории строится заново.
    @State private var historyStamp = 0

    /// Что раздел кладёт в строку окна. Состояние (общие или профиль, закладки или история) берётся в момент нажатия.
    static func top(_ model: ControlCenterModel, _ scope: BookmarkScope, query: Binding<String>, historyCleared: @escaping @MainActor () -> Void = {}) -> PaneTop {
        let shared = scope.showsShared
        let pid = model.libraryRef.profileID.flatMap { BrowserApp.shared.profiles.isActive($0) ? $0 : nil }
        if model.libraryPage != 0 {
            let search = PaneTop.Search(query, prompt: String(localized: "Поиск в истории"))
            guard !shared, let pid else { return PaneTop(search: search) }
            return PaneTop(search: search, items: [
                .menu(String(localized: "Очистить историю…"), symbol: "clock.badge.xmark", help: String(localized: "Очистить историю профиля")) {
                    HistoryCleanup.menu(pid, done: historyCleared)
                },
            ])
        }
        let search = PaneTop.Search(query, prompt: String(localized: "Поиск в закладках"))
        guard shared || pid != nil else { return PaneTop(search: search) }
        // Два вида — закладка и папка: кнопка заводит закладку, стрелка рядом — папку. Это один элемент строки окна.
        return PaneTop(search: search, create: .split(String(localized: "Закладка"), help: String(localized: "Новая закладка…"),
                                                      action: { scope.command = .newBookmark },
                                                      menu: { PaneTop.menu([.item(String(localized: "Новая папка…"), symbol: "folder.badge.plus") { scope.command = .newFolder }]) }))
    }

    var body: some View {
        let hasProfile = model.libraryRef.profileID.map { BrowserApp.shared.profiles.isActive($0) } ?? false
        let shared = scope.showsShared
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                BookmarkSetChooser(profile: shared ? nil : model.libraryRef.profileID, shared: shared) { pick in
                    if let pick { model.libraryRef = .persistent(pick); scope.showsShared = false } else { scope.showsShared = true }
                }
                Picker("Раздел", selection: $model.libraryPage) {
                    Text("Закладки").tag(0)
                    Text("История").tag(1)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .disabled(!shared && !hasProfile)
                Spacer(minLength: 0)
                if model.libraryPage == 0, shared || hasProfile { BookmarkPaneButtons(shared: shared) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            if model.libraryPage == 0, shared {
                BookmarkTreeView(set: nil, query: query).id("shared")
            } else if shared {
                ProfileMissingPane(note: "История хранится отдельно у каждого профиля — выберите профиль.") {
                    model.libraryRef = .persistent($0); scope.showsShared = false
                }
            } else if !hasProfile {
                ProfileMissingPane(note: "Закладки и история хранятся отдельно у каждого профиля.") { model.libraryRef = .persistent($0) }
            } else if model.libraryPage == 0, let pid = model.libraryRef.profileID {
                BookmarkTreeView(set: pid, query: query).id(pid)
            } else {
                LibraryView(ref: model.libraryRef, page: 1, query: query).id("\(model.libraryRef)-1-\(historyStamp)")
            }
        }
        .paneTop(.library, Self.top(model, scope, query: $query) { historyStamp += 1 })
    }
}

/// Чьи закладки на экране: «Общие» первой строкой, затем профили с поиском.
struct BookmarkSetChooser: View {
    let profile: UUID?
    let shared: Bool
    /// nil — выбраны общие.
    let onSelect: (UUID?) -> Void
    @State private var open = false

    var body: some View {
        let app = BrowserApp.shared
        let p = profile.flatMap { app.profiles.profile($0) }.flatMap { $0.state == .active ? $0 : nil }
        Button { open.toggle() } label: {
            HStack(spacing: 10) {
                if shared {
                    SharedSetTile(side: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Общие").font(.headline).lineLimit(1)
                        Text(SharedBookmarks.everywhere ? "Видны во всех профилях" : "Видны в отмеченных профилях")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else if let p {
                    ProfileIconTile(icon: p.icon, color: p.color, side: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(p.name).font(.headline).lineLimit(1)
                        Text("Профиль").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    Image(systemName: "person.crop.circle.badge.questionmark").font(.title2).foregroundStyle(.secondary)
                    Text("Выберите профиль").font(.headline)
                }
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hitPlain)
        .help("Чьи закладки показать: общие или одного профиля")
        .accessibilityLabel(shared ? Text("Набор закладок: общие") : Text("Набор закладок: профиль \(p?.name ?? "")"))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(spacing: 0) {
                Button { open = false; onSelect(nil) } label: {
                    HStack(spacing: 8) {
                        SharedSetTile(side: 20)
                        Text("Общие")
                        Text("во всех профилях").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if shared { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.hitPlain)
                Divider()
                ProfileChooserList(selected: shared ? nil : p?.id) { id in open = false; onSelect(id) }
            }
        }
    }
}

/// Значок набора «Общие».
struct SharedSetTile: View {
    var side: CGFloat = 20
    var body: some View {
        Image(systemName: BookmarkMenus.sharedSymbol)
            .font(.system(size: side * 0.5, weight: .semibold)).foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side * 0.25).fill(Color.accentColor))
            .accessibilityHidden(true)
    }
}

/// Кнопки раздела справа: в каком профиле открывать общие закладки и «…» (порядок, импорт и экспорт).
/// «Новая закладка» и «Новая папка» — в строке окна (`LibraryPane.top`).
struct BookmarkPaneButtons: View {
    let shared: Bool
    @ObservedObject private var scope = BookmarkScope.shared
    @State private var everywhere = SharedBookmarks.everywhere

    var body: some View {
        HStack(spacing: 6) {
            if shared {
                ProfilePickButton(selected: scope.target, onSelect: { scope.target = $0 }) {
                    HStack(spacing: 4) {
                        Text("Открывать в:").foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        Text(BookmarkActions.setName(scope.target)).lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: 230)
                }
                .help("Профиль, в окне которого открываются общие закладки — через его прокси")
            }
            Menu {
                Button("Поднять выше") { scope.command = .moveUp }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Опустить ниже") { scope.command = .moveDown }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Divider()
                Button("Импорт закладок из HTML…") { scope.command = .importFile }
                Button("Экспорт закладок в HTML…") { scope.command = .exportFile }
                if shared {
                    Divider()
                    Toggle("Показывать общие во всех профилях", isOn: $everywhere)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Ещё: порядок, импорт и экспорт")
            .accessibilityLabel("Ещё действия с закладками")
            .onChange(of: everywhere) { _, now in if SharedBookmarks.everywhere != now { SharedBookmarks.everywhere = now } }
        }
    }
}

/// Лист «Новая закладка», «Изменить закладку», «Новая папка», «Переименовать папку».
struct BookmarkForm: Identifiable {
    enum Kind { case bookmark, folder }
    let id = UUID()
    var kind: Kind
    /// Что правят; nil — заводят новое.
    var editing: UUID?
    var title = ""
    var url = ""
    var folder: UUID?
}

struct BookmarkFormSheet: View {
    @State var form: BookmarkForm
    let set: UUID?
    let content: BookmarkTree.Content
    let save: (BookmarkForm) -> Void
    @Environment(\.dismiss) private var dismiss

    private var heading: LocalizedStringKey {
        switch (form.kind, form.editing == nil) {
        case (.bookmark, true): "Новая закладка"
        case (.bookmark, false): "Изменить закладку"
        case (.folder, true): "Новая папка"
        case (.folder, false): "Изменить папку"
        }
    }

    private var ready: Bool {
        form.kind == .folder ? !form.title.trimmingCharacters(in: .whitespaces).isEmpty : BookmarkTree.address(form.url) != nil
    }

    var body: some View {
        let places = BookmarkTree.places(content, moving: form.kind == .folder ? Set([form.editing].compactMap { $0 }) : [], folder: form.kind == .folder)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(heading).font(.headline)
                Text(set == nil ? "Общие закладки — видны во всех профилях" : "Закладки профиля «\(BookmarkActions.setName(set))»")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Form {
                TextField("Название", text: $form.title, prompt: Text(form.kind == .folder ? "Название папки" : "Название страницы"))
                if form.kind == .bookmark {
                    TextField("Адрес", text: $form.url, prompt: Text(verbatim: "https://example.com"))
                        .autocorrectionDisabled()
                }
                Picker("Папка", selection: $form.folder) {
                    ForEach(places, id: \.id) { p in
                        Text(verbatim: String(repeating: "    ", count: p.depth) + p.title).tag(p.id)
                    }
                }
            }
            if form.kind == .bookmark, !form.url.isEmpty, !ready {
                Label("Адрес должен вести на сайт: например, example.com", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            SheetButtons(form.editing == nil ? "Добавить" : "Сохранить", ready: ready, cancel: { dismiss() }) {
                save(form)
                dismiss()
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Выбор профиля листом: «Открыть в профиле…» и «Скопировать в профиль…».
struct BookmarkProfilePick: Identifiable {
    enum Purpose { case open([Bookmark]), copy(Set<UUID>) }
    let id = UUID()
    let purpose: Purpose
}

struct BookmarkProfileSheet: View {
    let pick: BookmarkProfilePick
    let excluded: UUID?
    let done: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if case .open = pick.purpose { Text("Открыть в профиле") } else { Text("Скопировать в профиль") }
            }
            .font(.headline).padding([.horizontal, .top], 14)
            ProfileChooserList(selected: nil, excluded: excluded) { id in dismiss(); done(id) }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .bottom], 14)
        }
    }
}

/// Буква сайта на цветной плитке вместо значка. Значки сайтов пульт не загружает: запрос из пульта ушёл бы мимо
/// прокси профиля.
struct SiteLetter: View {
    let url: String

    static func host(_ url: String) -> String {
        var h = URL(string: url)?.host ?? url
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    static func letter(_ url: String) -> String { host(url).first.map { String($0).uppercased() } ?? "•" }

    static func tint(_ url: String) -> Color {
        let palette: [Color] = [.blue, .teal, .green, .orange, .pink, .purple, .indigo, .brown]
        return palette[host(url).unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 9973 } % palette.count]
    }

    var body: some View {
        Text(verbatim: Self.letter(url))
            .font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.white)
            .frame(width: 16, height: 16)
            .background(RoundedRectangle(cornerRadius: 4).fill(Self.tint(url).gradient))
            .accessibilityHidden(true)
    }
}
