// Окошко загрузок в окне браузера: список, ход, показать в Finder.
import AppKit
import SwiftUI
import WebKit

// MARK: - Загрузки

@MainActor
final class DownloadsPanel: NSObject {
    static let shared = DownloadsPanel()
    private var popover: NSPopover?
    let model = DownloadsModel()

    func toggle(relativeTo window: NSWindow?) {
        if let p = popover, p.isShown { p.close(); return }
        guard let wc = window?.windowController as? BrowserWindowController,
              let anchor = wc.popoverAnchor(wc.window?.toolbar?.items.first { $0.itemIdentifier == BrowserToolbar.downloadsID }?.view, wc.addressBar)
        else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = NSHostingController(rootView: DownloadsView(model: model))
        p.contentSize = NSSize(width: 360, height: 320)
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        popover = p
        model.refresh()
    }

    func showIfNeeded() {
        model.refresh()
        BrowserApp.shared.windows.controllers.forEach { $0.refreshToolbar() }
        if popover?.isShown != true { toggle(relativeTo: BrowserApp.shared.windows.frontmost?.window) }
    }
}

extension BrowserWindowController {
    /// К чему привязать окошко: первый из видов, который сейчас стоит в окне. Кнопка панели бывает без окна
    /// (ушла в «»», ещё не появилась, панель скрыта в полном экране) — показ от неё роняет программу.
    func popoverAnchor(_ views: NSView?...) -> NSView? {
        views.compactMap { $0 }.first { $0.window != nil } ?? window?.contentView
    }
}

@MainActor
final class DownloadsModel: ObservableObject {
    @Published var items: [DownloadRow] = []
    init() {
        BrowserApp.shared.downloads.onChange = { [weak self] in self?.refresh() }
        refresh()   // загрузки, возвращённые при запуске, уже прочитаны — их события модель пропустила
    }

    func refresh() {
        items = BrowserApp.shared.downloads.items.map {
            DownloadRow(id: $0.id, name: $0.filename.isEmpty ? ($0.sourceURL?.lastPathComponent ?? String(localized: "Файл")) : $0.filename,
                        progress: $0.progress, state: $0.state, file: $0.fileURL, profile: $0.profileName, error: $0.errorText, item: $0)
        }
    }
}

struct DownloadRow: Identifiable {
    let id: UUID
    let name: String
    let progress: Double
    let state: DownloadItem.State
    let file: URL?
    let profile: String
    let error: String
    var item: DownloadItem?
}

struct DownloadsView: View {
    @ObservedObject var model: DownloadsModel
    /// В пульте: заголовок раздела уже в панели окна, «Убрать завершённые» и поиск — тоже в ней.
    /// Во всплывающем окне у кнопки загрузок — своя строка с заголовком.
    var embedded = false
    @State private var query = ""

    /// Загрузки под строку поиска (имя файла или профиль).
    static func filter(_ rows: [DownloadRow], _ query: String) -> [DownloadRow] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return rows }
        return rows.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.profile.localizedCaseInsensitiveContains(q) }
    }

    /// Что «Загрузки» кладут в строку окна пульта: «Очистить список» и поиск. Создавать здесь нечего.
    static func top(_ model: DownloadsModel, query: Binding<String>) -> PaneTop {
        PaneTop(search: .init(query, prompt: String(localized: "Поиск в загрузках")),
                items: [.button(String(localized: "Очистить список"), symbol: "checkmark.circle.badge.xmark",   // словом, как «Очистить» в загрузках Safari
                                help: String(localized: "Убрать из списка завершённые, отменённые и неудачные загрузки. Скачанные файлы остаются, недокачанные удаляются."),
                                titled: true, enabled: model.items.contains { $0.state != .running && $0.state != .paused }) {
                    BrowserApp.shared.downloads.clearFinished()
                }])
    }

    var body: some View {
        if embedded {
            PaneBody(.downloads) { content }
                .paneTop(.downloads, Self.top(model, query: $query))
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Загрузки").font(.headline)
                    Spacer()
                    Button("Очистить список") { BrowserApp.shared.downloads.clearFinished() }
                        .help("Убрать из списка завершённые, отменённые и неудачные загрузки. Скачанные файлы остаются, недокачанные удаляются.")
                        .disabled(!model.items.contains { $0.state != .running && $0.state != .paused })
                }.padding(12)
                Divider()
                content
            }
        }
    }

    /// «Показать в Finder». Файл с прошлого запуска могли перенести или удалить — тогда открываем папку, где он лежал.
    static func reveal(_ file: URL, open: (URL) -> Void = { NSWorkspace.shared.open($0) }, select: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        if FileManager.default.fileExists(atPath: file.path) { select(file) } else { open(file.deletingLastPathComponent()) }
    }

    /// «Готово · Анна». В окне браузера действует «Скрывать имя профиля», в пульте имена видны.
    private func caption(_ what: String, _ row: DownloadRow) -> String {
        let owner = !embedded && ProfileNameMask.isOn ? row.item?.ref.map(ProfileNameMask.name) ?? "" : row.profile
        return owner.isEmpty ? what : "\(what) · \(owner)"
    }

    @ViewBuilder private var content: some View {
        let rows = Self.filter(model.items, query)
        if model.items.isEmpty {
            EmptyPane("Загрузок нет", "arrow.down.circle", "Здесь появятся файлы, скачанные в любом профиле.") {
                if embedded { OpenProfileButton() }   // в самом окне профиля открывать нечего
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            // Не `List`: строке, появившейся при открытом списке, он давал слишком малую высоту — ход и кнопки обрезались.
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        line(row).padding(.horizontal, 14).padding(.vertical, 6)
                        Divider().padding(.leading, 38)
                    }
                }.padding(.vertical, 4)
            }
        }
    }

    private func line(_ row: DownloadRow) -> some View {
        HStack {
            Image(systemName: "doc").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).lineLimit(1)
                switch row.state {
                case .running:
                    ProgressView(value: row.progress).controlSize(.small)
                    Text(verbatim: caption(row.progress.formatted(.percent.precision(.fractionLength(0))), row)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                case .paused: Text(row.item?.pausedText ?? "").note()
                case .done: Text(verbatim: caption(row.item?.doneText ?? String(localized: "Готово"), row)).font(.caption).foregroundStyle(row.item?.unmoved == true ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                case .failed: Text(verbatim: caption(row.error.isEmpty ? String(localized: "Ошибка") : row.error, row)).font(.caption).foregroundStyle(.red)
                case .cancelled: Text("Отменено").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let it = row.item, row.state == .running {
                Button { BrowserApp.shared.downloads.pause(it) } label: { Image(systemName: "pause.circle") }
                    .buttonStyle(.hitBorderless).help(it.pauseHint).accessibilityLabel("Поставить на паузу")
            } else if let it = row.item, row.state == .paused, it.canRetry {
                IconButton("Продолжить загрузку", "play.circle") { BrowserApp.shared.downloads.retry(it) }
            }
            if row.state == .running || row.state == .paused {
                Button { if let it = row.item { BrowserApp.shared.downloads.cancel(it) } } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.hitBorderless(trailing: 0)).help("Отменить загрузку").accessibilityLabel("Отменить загрузку")
            } else if let f = row.file, row.state == .done {
                Button { Self.reveal(f) } label: { Image(systemName: "magnifyingglass.circle") }.buttonStyle(.hitBorderless(trailing: 0)).help("Показать в Finder").accessibilityLabel("Показать в Finder")
            } else if let it = row.item, it.crashed {
                // Прервана сбоем программы: недокачанное лежит в папке Kaban — скачать заново, удалить кусок или посмотреть папку.
                if it.canRetry {
                    Button { BrowserApp.shared.downloads.retry(it) } label: { Image(systemName: "play.circle") }
                        .buttonStyle(.hitBorderless).help("Продолжить: файл скачается заново").accessibilityLabel("Продолжить")
                }
                if it.canRemovePiece {
                    Button { BrowserApp.shared.downloads.removePiece(it) } label: { Image(systemName: "trash.circle") }
                        .buttonStyle(.hitBorderless).help("Удалить кусок").accessibilityLabel("Удалить кусок")
                }
                if let dir = it.pieceFolder {
                    Button { Self.reveal(dir) } label: { Image(systemName: "magnifyingglass.circle") }.buttonStyle(.hitBorderless(trailing: 0)).help("Показать в Finder").accessibilityLabel("Показать в Finder")
                }
            } else if let it = row.item, it.canRetry {
                Button { BrowserApp.shared.downloads.retry(it) } label: { Image(systemName: "arrow.clockwise.circle") }.buttonStyle(.hitBorderless(trailing: 0)).help("Повторить загрузку").accessibilityLabel("Повторить загрузку")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if let f = row.file, row.state == .done { NSWorkspace.shared.open(f) } }
        .help(row.state == .done ? String(localized: "Двойной щелчок — открыть файл") : "")
    }
}

// MARK: - Библиотека: закладки и история профиля

/// Список закладок или истории. Профиль, раздел и поиск выбираются в панели окна (`LibraryPane`).
struct LibraryView: View {
    let ref: ProfileRef
    let page: Int
    var query = ""
    @State private var reloadToken = 0
    @State private var historySelection = Set<Int64>()
    /// Строки истории читаются из базы один раз при показе, а не при каждой перерисовке (выделение строки базу не трогает).
    @StateObject private var historyList: HistoryList

    /// «Открыть: N» открывает не больше стольких вкладок за раз — пункт меню говорит об этом сам.
    static let openLimit = 20

    init(ref: ProfileRef, page: Int, query: String = "") {
        (self.ref, self.page, self.query) = (ref, page, query)
        _historyList = StateObject(wrappedValue: HistoryList(page == 1 ? ref.profileID : nil, query: query))
    }

    var body: some View {
        Group {
            if page == 0 { bookmarks } else { history }
        }
        .id(reloadToken)
    }

    /// Пункт «Открыть» у выделенного в истории: сверх предела — «Открыть первые 20 из N», а не молчаливые 20.
    static func openTitle(_ count: Int) -> String {
        if count > openLimit { return String(localized: "Открыть первые \(openLimit) из \(count)") }
        return count > 1 ? String(localized: "Открыть: \(count)") : String(localized: "Открыть")
    }

    @MainActor private var bookmarks: some View {
        let app = BrowserApp.shared
        let list = query.isEmpty ? app.bookmarks.visible(in: ref.profileID).bookmarks : app.bookmarks.search(query, in: ref.profileID)
        let folders = app.bookmarks.visible(in: ref.profileID).folders
        return List {
            ForEach(list) { b in
                HStack {
                    Image(systemName: b.profileID == nil ? "star" : "person.crop.circle").foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text(b.title).lineLimit(1)
                        Text(b.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(folders.first { $0.id == b.folderID }?.title ?? "").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { open(b.url) }
                .contextMenu {
                    Button("Открыть") { open(b.url) }
                    Button("Удалить") { app.bookmarks.delete(bookmark: b.id); reloadToken += 1 }
                }
            }
        }
        .overlay {
            if list.isEmpty {
                EmptyPane("Закладок нет", "star", "Добавьте страницу в закладки в окне профиля (⌘D).", query: query) {
                    if let pid = ref.profileID { OpenProfileButton(profile: pid) }
                }
            }
        }
    }

    @MainActor private var history: some View {
        guard let pid = ref.profileID else {
            return AnyView(Text("В частном окне история не сохраняется").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity))
        }
        let items = historyList.items, sections = historyList.sections
        return AnyView(VStack(spacing: 0) {
            List(selection: $historySelection) {
                ForEach(sections, id: \.title) { sec in
                    Section(sec.title) {
                        ForEach(sec.items) { h in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(h.title.isEmpty ? h.url : h.title).lineLimit(1)
                                    Text(verbatim: h.url).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Text(h.lastVisit.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .tag(h.id)
                        }
                    }
                }
            }
            .contextMenu(forSelectionType: Int64.self) { ids in
                Button(Self.openTitle(ids.count)) { openHistory(items, ids) }
                Button(ids.count > 1 ? String(localized: "Удалить из истории: \(ids.count)") : String(localized: "Удалить из истории")) { deleteHistory(ids) }
            } primaryAction: { ids in openHistory(items, ids) }
            .onDeleteCommand { deleteHistory(historySelection) }
            .onChange(of: query) { _, q in historyList.show(pid, query: q) }
            .overlay {
                if items.isEmpty {
                    EmptyPane("История пуста", "clock", "Здесь появятся страницы, открытые в этом профиле.", query: query) { OpenProfileButton(profile: pid) }
                }
            }
        })
    }

    @MainActor private func openHistory(_ items: [HistoryEntry], _ ids: Set<Int64>) {
        let urls = items.filter { ids.contains($0.id) }.prefix(Self.openLimit).compactMap { URL(string: $0.url) }
        guard !urls.isEmpty else { return }
        BrowserApp.shared.windows.open(urls: Array(urls), in: ref)
    }

    @MainActor private func deleteHistory(_ ids: Set<Int64>) {
        guard historyList.delete(ids) > 0 else { return }
        historySelection.subtract(ids)
    }

    @MainActor private func open(_ s: String) {
        guard let u = URL(string: s) else { return }
        BrowserApp.shared.windows.open(urls: [u], in: ref)
    }
}

/// «Очистить историю…» — меню кнопки строки окна (`LibraryPane.top`): сколько записей — заголовком, дальше сроки.
extension HistoryCleanup {
    @MainActor static func menu(_ pid: UUID, done: @escaping @MainActor () -> Void) -> NSMenu {
        let app = BrowserApp.shared
        return PaneTop.menu([
            .header(String(localized: "Записей: \(app.history.count(pid))")),
            .item(String(localized: "За последний час")) { clear(pid, since: Date().addingTimeInterval(-3600)); done() },
            .item(String(localized: "За сегодня")) { clear(pid, since: Calendar.current.startOfDay(for: Date())); done() },
            .item(String(localized: "За всё время…")) {
                let sure = NSAlert.ask(String(localized: "Очистить всю историю профиля «\(app.profileName(.persistent(pid)))»?"),
                                       warning(entries: app.history.count(pid)), yes: String(localized: "Очистить"))
                if sure { clear(pid, since: nil); done() }
            },
        ])
    }
}

/// Строки «Истории» на экране. В базу ходит при показе, при смене запроса (после паузы набора) и после удаления или
/// его возврата — не при каждой перерисовке: выделение строки раньше перечитывало все 500 строк.
@MainActor
final class HistoryList: ObservableObject {
    @Published private(set) var items: [HistoryEntry] = []
    @Published private(set) var sections: [HistorySections.Day] = []
    /// Сколько раз читали базу (для проверок).
    private(set) var reads = 0
    /// Пауза набора в поиске: буквы подряд — одно чтение.
    static var typingPause: TimeInterval = 0.15
    private var profile: UUID?
    private var query = ""
    private var waiting: Task<Void, Never>?

    init(_ profile: UUID?, query: String = "") {
        (self.profile, self.query) = (profile, query)
        read()
    }

    /// Профиль или запрос сменились. Запрос — после паузы набора; пустой (поиск стёрли) и новый профиль — сразу.
    func show(_ pid: UUID, query q: String) {
        let other = profile != pid
        guard other || q != query else { return }
        (profile, query) = (pid, q)
        waiting?.cancel()
        if other || q.isEmpty { read(); return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.typingPause))
            guard !Task.isCancelled else { return }
            self?.read()
        }
    }

    func reload() {
        waiting?.cancel()
        read()
    }

    /// Удалить строки из истории с «Вернуть» (и ⌘Z): строки возвращаются как были. Ответ — сколько удалено.
    @discardableResult
    func delete(_ ids: Set<Int64>) -> Int {
        guard let pid = profile else { return 0 }
        let gone = items.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return 0 }
        BrowserApp.shared.history.delete(pid, ids: gone.map(\.id))
        reload()
        // Строки держат адреса и заголовки страниц — возврат забывается, как всё скрытое, и вместе с профилем.
        UndoCenter.offer(gone.count == 1 ? String(localized: "Удалено из истории") : String(localized: "Удалено из истории: \(gone.count)"),
                         actionName: String(localized: "удаление из истории"), holdsSecret: true, profiles: [pid]) { [weak self] in
            BrowserApp.shared.history.restore(pid, gone)
            self?.reload()
        }
        return gone.count
    }

    private func read() {
        guard let pid = profile else { return }
        let h = BrowserApp.shared.history
        items = query.isEmpty ? h.recent(pid, limit: 500) : h.search(pid, query, limit: 300)
        sections = HistorySections.group(items)
        reads += 1
    }
}

/// История по дням: «Сегодня», «Вчера», дальше — дата.
enum HistorySections {
    struct Day { let title: String; let items: [HistoryEntry] }
    static func group(_ items: [HistoryEntry], now: Date = Date(), calendar: Calendar = .current) -> [Day] {
        var order: [Date] = []
        var byDay: [Date: [HistoryEntry]] = [:]
        for h in items {
            let d = calendar.startOfDay(for: h.lastVisit)
            if byDay[d] == nil { order.append(d) }
            byDay[d, default: []].append(h)
        }
        return order.map { d in
            let title: String
            if calendar.isDate(d, inSameDayAs: now) { title = String(localized: "Сегодня") }
            else if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { title = String(localized: "Вчера") }
            else { title = d.formatted(date: .complete, time: .omitted) }
            return Day(title: title, items: byDay[d] ?? [])
        }
    }
}

// MARK: - Данные сайта (стереть в профиле)

@MainActor
enum SiteData {
    /// Запись WebKit относится к этому сайту: он сам, его домен или поддомен.
    static func matches(_ record: String, _ base: String) -> Bool {
        record == base || base.hasSuffix("." + record) || record.hasSuffix("." + base)
    }

    /// Списки разрешений сайтов вшиты в сценарии страниц: пересобрать их у всех живых страниц профиля —
    /// у вкладок окон и у страниц профиля в панели сайтов.
    static func refreshScripts(_ ref: ProfileRef) {
        let app = BrowserApp.shared
        app.refreshPageScripts(ref)
        guard let pid = ref.profileID else { return }
        let denied = app.siteSettings.hosts(ref, with: .location, .deny)
        for tab in ProfileSidePages.shared.liveTabs(of: pid) { tab.updateDeniedGeoHosts(denied) }
    }

    static func clear(host: String, ref: ProfileRef, store: WKWebsiteDataStore, completion: @escaping @MainActor () -> Void) {
        let base = SiteSettingsStore.normalizedHost(host)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        SleptSessionData.forget(ref: ref, host: base)   // спящие вкладки сайта: их данные сеанса — тоже данные сайта
        BrowserApp.shared.windows.forgetClosedTabs(of: ref, site: base)   // и закрытые: ⇧⌘T вернул бы страницу стёртого сайта
        store.fetchDataRecords(ofTypes: types) { records in
            MainActor.assumeIsolated {
                let match = records.filter { matches($0.displayName, base) }
                store.removeData(ofTypes: types, for: match) {
                    MainActor.assumeIsolated {
                        if let pid = ref.profileID { BrowserApp.shared.history.clearHost(pid, host: base) }
                        BrowserApp.shared.siteSettings.clearSite(ref, host: base)
                        refreshScripts(ref)   // стёртое разрешение не должно дожить в сценариях уже открытых страниц
                        completion()
                    }
                }
            }
        }
    }
}
