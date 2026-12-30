// Заметки в колонке панели сайтов: список карточками (поиск, два раздела, перетаскивание файлов) и редактор в той же
// колонке. Колонка узкая — от 320 точек: всё рассчитано на неё. Запертый Kaban заметок не показывает.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Заперт ли Kaban — для перерисовки колонки.
@MainActor
final class NotesLockWatch: ObservableObject {
    static let shared = NotesLockWatch()
    private var watch: NSObjectProtocol?
    init() { watch = NotificationCenter.watch(.kabanLockChanged) { [weak self] in self?.objectWillChange.send() } }
    var isLocked: Bool { NoteStore.shared.isLocked() }
    func changed() { objectWillChange.send() }
}

struct NotesColumn: View {
    @ObservedObject var state: NotesWindowState
    @ObservedObject private var store = NoteStore.shared
    @ObservedObject private var lock = NotesLockWatch.shared
    let controller: WeakBrowserWindow

    var body: some View {
        VStack(spacing: 0) {
            if !lock.isLocked { NoteUnsavedBanner(state: state, controller: controller) }
            if lock.isLocked { locked } else if let id = state.open, store.card(id) != nil {
                NoteEditorPane(state: state, id: id, controller: controller).id(id)
            } else {
                NotesListPane(state: state, controller: controller)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var locked: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.fill").font(.system(size: 26)).foregroundStyle(.secondary)
            Text("Kaban заперт").fontWeight(.semibold)
            Text("Заметки появятся после отпирания.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Плашка «Не удалось сохранить заметку»: набранное лежит в памяти, пока человек не повторит запись или не сохранит файлом.
struct NoteUnsavedBanner: View {
    @ObservedObject var state: NotesWindowState
    let controller: WeakBrowserWindow
    @ObservedObject private var documents = NoteDocuments.shared

    var body: some View {
        if let d = documents.unsaved(in: state.scopes).first {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Не удалось сохранить заметку").fontWeight(.semibold).lineLimit(1)
                }
                Text(verbatim: d.title + " — " + NoteWords.refusal(.failed)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 12) {
                    Button("Повторить запись") { d.flush() }.buttonStyle(.hitLink)
                    Button("Сохранить как файл…") { NotesActions.saveUnsavedAsFile(d, window: controller.value?.window) }.buttonStyle(.hitLink)
                }
            }
            .font(.system(size: 12)).padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.14))
            .accessibilityElement(children: .contain)
            Divider()
        }
    }
}

// MARK: - Список

struct NotesListPane: View {
    @ObservedObject var state: NotesWindowState
    @ObservedObject private var store = NoteStore.shared
    let controller: WeakBrowserWindow
    @State private var dropping = false
    @FocusState private var searching: Bool

    private var all: [NoteCard] { store.list(state.scope).filter { !$0.archived } }   // архив — в разделе пульта «Заметки»

    /// Карточки под запрос: название и выдержка — сразу, текст заметки — когда дочитаются файлы (`state.hits`).
    private var shown: [NoteCard] {
        let q = state.query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter { c in
            c.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || c.preview.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil || state.found(c.id.id, query: q)
        }
    }

    var body: some View {
        let cards = shown
        VStack(spacing: 0) {
            header
            if state.scopes.count > 1 {
                Picker("Раздел заметок", selection: $state.scope) {
                    ForEach(state.scopes, id: \.self) { Text(verbatim: NoteWords.section($0)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 12).padding(.top, 2)
            }
            Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).padding(.horizontal, 12).padding(.top, 6)
            if !all.isEmpty { search.padding(.horizontal, 12).padding(.top, 8) }
            Divider().padding(.top, 8)
            Group {
                if all.isEmpty { empty } else if cards.isEmpty { nothingFound } else {
                    ScrollView {
                        let parts = NoteSections.split(cards)
                        LazyVStack(spacing: 8) {
                            if !parts.pinned.isEmpty {
                                NoteSectionTitle(title: "Закреплённые")
                                ForEach(parts.pinned) { c in NoteCardRow(card: c, state: state, controller: controller) }
                                if !parts.rest.isEmpty { NoteSectionTitle(title: "Заметки").padding(.top, 4) }
                            }
                            ForEach(parts.rest) { c in NoteCardRow(card: c, state: state, controller: controller) }
                        }
                        .padding(12)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { if dropping { dropHint } }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in NotesActions.drop(providers, into: state, window: controller.value?.window) }
        // Поиск повторяется и когда меняется сам список (`revision`): заметку правили в другом окне — находка
        // появляется или уходит без повторного ввода запроса.
        .task(id: state.query + "|" + NoteWords.section(state.scope) + "|\(store.revision)") {
            await state.search(state.query, pause: 180_000_000)
        }
    }

    private var caption: LocalizedStringKey {
        if state.scopes.count == 1 { return "Общие заметки — видны во всех окнах. В частном окне заметок профиля нет." }
        return state.scope == .shared ? "Видны во всех окнах Kaban" : "Видны только в окнах этого профиля"
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Заметки").fontWeight(.semibold).lineLimit(1)
            Spacer(minLength: 4)
            Button { if let wc = controller.value { NotesPlace.shared.newNote(in: wc) } } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.hitBorderless).help("Новая заметка (⌃⌘N)").accessibilityLabel("Новая заметка")
            Button { NotesActions.popUpListMenu(state, in: controller.value) } label: { Image(systemName: "ellipsis.circle") }
                .buttonStyle(.hitBorderless).help("Импорт и экспорт").accessibilityLabel("Импорт и экспорт")
            Button { controller.value?.closeSideColumnAsked() } label: { Image(systemName: "xmark") }
                .buttonStyle(.hitBorderless).help("Закрыть заметки").accessibilityLabel("Закрыть заметки")
        }
        .padding(.leading, 12).padding(.trailing, 8).frame(height: 32)
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 12))
            TextField("Поиск по заметкам", text: $state.query).textFieldStyle(.plain).font(.system(size: 13)).focused($searching)
            if !state.query.isEmpty {
                Button { state.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.hitPlain).help("Сбросить поиск").accessibilityLabel("Сбросить поиск")
            }
        }
        .padding(.horizontal, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .labelColor).opacity(0.06)))
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "note.text").font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
            Text("Заметок пока нет").font(.headline)
            Text("Запишите мысль, список дел или кусок страницы. Заголовки, списки и галочки оформляются прямо при наборе, а хранится всё обычным Markdown.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Новая заметка") { if let wc = controller.value { NotesPlace.shared.newNote(in: wc) } }
                .buttonStyle(.borderedProminent).padding(.top, 4)
            Button("Импортировать .md или .txt…") { NotesActions.importAsk(state, window: controller.value?.window) }.buttonStyle(.hitLink)
            Text("Файлы можно перетащить прямо сюда.").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 24).frame(maxWidth: 360)
    }

    private var nothingFound: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 24, weight: .light)).foregroundStyle(.secondary)
            Text("Ничего не нашлось").font(.headline)
            Text("Поиск идёт по названию и тексту заметок этого раздела.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Сбросить поиск") { state.query = "" }.buttonStyle(.hitLink)
        }
        .padding(.horizontal, 24)
    }

    private var dropHint: some View {
        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor).opacity(0.92)))
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.down").font(.system(size: 22))
                    Text("Отпустите — файлы станут заметками").font(.callout)
                }
                .foregroundStyle(Color.accentColor)
            }
            .padding(8)
    }
}

/// Список делится на закреплённые и остальные — с подписями, как в «Заметках» Apple.
enum NoteSections {
    static func split(_ cards: [NoteCard]) -> (pinned: [NoteCard], rest: [NoteCard]) { (cards.filter(\.pinned), cards.filter { !$0.pinned }) }

    /// Выдержка одной строкой — для строки «дата и начало текста».
    static func oneLine(_ preview: String) -> String {
        preview.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

struct NoteSectionTitle: View {
    let title: LocalizedStringKey
    var body: some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
    }
}

/// Слова карточки, как в «Заметках» Apple: название жирным, под ним подряд дата и начало текста. Общие для колонки и пульта.
struct NoteCardText: View {
    let card: NoteCard
    /// Сколько строк занимает «дата и начало текста».
    var lines = 1
    /// Столько — и в колонке окна, и в разделе пульта (U9): карточки одного вида.
    static let usualLines = 2

    var body: some View {
        let rest = NoteSections.oneLine(card.preview)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: NoteWords.title(card)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(card.title.isEmpty ? .secondary : .primary)
                Spacer(minLength: 0)
                if card.pinned { Image(systemName: "pin.fill").font(.system(size: 9.5)).foregroundStyle(.secondary).accessibilityHidden(true) }
            }
            (Text(verbatim: NoteWords.date(card.modified)).foregroundColor(.secondary)
                + Text(verbatim: "  " + (rest.isEmpty ? String(localized: "Нет дополнительного текста") : rest)).foregroundColor(Color(nsColor: .tertiaryLabelColor)))
                .font(.system(size: 12)).lineLimit(lines).multilineTextAlignment(.leading)
        }
    }
}

/// Карточка заметки: цвет-метка слева, название, под ним дата и начало текста, закрепление.
struct NoteCardRow: View {
    let card: NoteCard
    @ObservedObject var state: NotesWindowState
    let controller: WeakBrowserWindow
    @State private var hovered = false

    var body: some View {
        Button { state.show(card.id) } label: { face }
            .buttonStyle(.hitPlain)
            .onHover { hovered = $0 }
            .contextMenu { NoteCardMenu(card: card, state: state, controller: controller) }
            .onDrag {
                // Карточку можно вытащить в Finder: получится файл .md с именем по названию.
                NoteTransfer.dragProvider(card.id) ?? NSItemProvider()
            }
            .accessibilityLabel(Text(verbatim: NoteWords.title(card) + (card.pinned ? ", " + String(localized: "закреплена") : "")))
    }

    private var tint: Color? { card.color.map { Color(nsColor: NoteWords.nsColor($0)) } }

    private var face: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(tint ?? .clear).frame(width: 4)
            NoteCardText(card: card, lines: NoteCardText.usualLines).padding(.leading, 9).padding(.trailing, 10).padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .background((tint ?? .clear).opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(hovered ? Color.accentColor.opacity(0.55) : Color(nsColor: .separatorColor), lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 9))
    }
}

/// Меню карточки (правая кнопка): закрепить, цвет, экспорт, перенос, удаление.
struct NoteCardMenu: View {
    let card: NoteCard
    @ObservedObject var state: NotesWindowState
    let controller: WeakBrowserWindow

    var body: some View {
        Button("Открыть") { state.show(card.id) }
        Button(card.pinned ? "Открепить" : "Закрепить") { NotesActions.pin(card.id, !card.pinned, in: controller.value?.window) }
        Menu("Цвет") {
            ForEach(NoteColor.allCases, id: \.self) { c in
                Button { NotesActions.color(card.id, c, in: controller.value?.window) } label: { Text(verbatim: (card.color == c ? "✓ " : "") + NoteWords.color(c)) }
            }
            Divider()
            Button("Без цвета") { NotesActions.color(card.id, nil, in: controller.value?.window) }.disabled(card.color == nil)
        }
        Divider()
        Button("Экспортировать…") { NotesActions.exportAsk(card.id, window: controller.value?.window) }
        if let other = state.scopes.first(where: { $0 != card.id.scope }) {
            Button(other == .shared ? "Сделать общей" : "Перенести в заметки этого профиля") { NotesActions.move(card.id, to: other, state: state, window: controller.value?.window) }
        }
        Divider()
        Button("Удалить") { NotesActions.delete(card.id, state: state, window: controller.value?.window) }
    }
}

// MARK: - Редактор

struct NoteEditorPane: View {
    @ObservedObject var state: NotesWindowState
    let id: NoteID
    let controller: WeakBrowserWindow
    @ObservedObject private var store = NoteStore.shared
    @ObservedObject private var documents = NoteDocuments.shared

    var body: some View {
        let card = store.card(id)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { state.show(nil) } label: {
                    HStack(spacing: 3) { Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)); Text("Назад") }
                }
                .buttonStyle(.hitBorderless).help("К списку заметок").accessibilityLabel("Назад к списку заметок")
                Spacer(minLength: 4)
                Button { NotesActions.pin(id, card?.pinned != true, in: controller.value?.window) } label: { Image(systemName: card?.pinned == true ? "pin.fill" : "pin") }
                    .buttonStyle(.hitBorderless).help(card?.pinned == true ? "Открепить" : "Закрепить вверху списка")
                    .accessibilityLabel(card?.pinned == true ? "Открепить" : "Закрепить")
                Button { NotesActions.popUpColorMenu(id, in: controller.value?.window) } label: {
                    Image(systemName: NoteWords.colorSymbol(card?.color)).foregroundStyle(card?.color.map { Color(nsColor: NoteWords.nsColor($0)) } ?? Color.secondary)
                }
                .buttonStyle(.hitBorderless).help("Цвет-метка: полоска слева у заметки в списке").accessibilityLabel("Цвет-метка")
                Button { NotesActions.popUpNoteMenu(id, state: state, in: controller.value) } label: { Image(systemName: "ellipsis.circle") }
                    .buttonStyle(.hitBorderless).help("Действия с заметкой").accessibilityLabel("Действия с заметкой")
                Button { controller.value?.closeSideColumnAsked() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.hitBorderless).help("Закрыть заметки").accessibilityLabel("Закрыть заметки")
            }
            .padding(.leading, 8).padding(.trailing, 8).frame(height: 32)
            NoteFormatBar(state: state)
            Divider()
            if let doc = state.document, doc.id == id {
                NoteEditorHost(document: doc, state: state, controller: controller)
            } else {
                Text("Заметку не удалось прочитать").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: id.scope == .shared ? "square.on.square" : "person.crop.circle").font(.system(size: 10))
                Text(verbatim: id.scope == .shared ? String(localized: "Общая заметка") : NoteWords.whose(id.scope)).lineLimit(1).help(Text(verbatim: NoteWords.whose(id.scope)))
                Spacer(minLength: 4)
                if state.document?.failed == true {
                    Text("Не сохранено").foregroundStyle(.red).help(Text(verbatim: NoteWords.refusal(.failed)))
                } else if let d = card?.modified {
                    Text("Сохранено \(NoteWords.date(d))").lineLimit(1).layoutPriority(1)
                }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 12).frame(height: 24)
        }
    }
}

/// Строка кнопок оформления — одна на колонку окна и на раздел пульта (U9): тот же набор и порядок, тот же вид кнопки,
/// что в текстах и таблицах (`DocBarGlyph`). В самой узкой колонке (320) помещается целиком; уже — прокручивается.
struct NoteFormatBar: View {
    @ObservedObject var state: NotesWindowState
    /// Раздел пульта: клетки крупнее, как в «Документах».
    var large = false

    struct Item: Equatable {
        let symbol: String
        let title: String
        var hint = ""
        /// nil — меню «Стиль».
        var format: NoteFormat?
    }

    /// Группы слева направо: начертание · списки · стиль, цитата, код, ссылка, черта.
    static let groups: [[Item]] = [
        [Item(symbol: "bold", title: String(localized: "Жирный"), hint: "⌘B", format: .bold),
         Item(symbol: "italic", title: String(localized: "Курсив"), hint: "⌘I", format: .italic),
         Item(symbol: "underline", title: String(localized: "Подчёркнутый"), hint: "⌘U", format: .underline),
         Item(symbol: "strikethrough", title: String(localized: "Зачёркнутый"), hint: "⇧⌘X", format: .strike)],
        [Item(symbol: "list.bullet", title: String(localized: "Список"), format: .bullet),
         Item(symbol: "list.number", title: String(localized: "Нумерация"), format: .ordered),
         Item(symbol: "checklist", title: String(localized: "Галочки"), format: .task)],
        [Item(symbol: "textformat.size", title: String(localized: "Стиль текста")),
         Item(symbol: "text.quote", title: String(localized: "Цитата"), format: .quote),
         Item(symbol: "chevron.left.forwardslash.chevron.right", title: String(localized: "Код"), format: .code),
         Item(symbol: "link", title: String(localized: "Ссылка"), hint: "⌘K", format: .link),
         Item(symbol: "minus", title: String(localized: "Разделительная черта"), format: .rule)],
    ]

    private func button(_ i: Item) -> some View {
        Button {
            guard let e = state.editor else { return }
            guard let f = i.format else { NotesActions.popUpStyleMenu(e); return }
            e.window?.makeFirstResponder(e)
            e.apply(f)
        } label: { DocBarGlyph(symbol: i.symbol, small: !large) }
            .buttonStyle(.hitBorderless(leading: large ? 3 : 1, trailing: large ? 3 : 1))
            .help(Text(verbatim: i.hint.isEmpty ? i.title : "\(i.title) (\(i.hint))")).accessibilityLabel(Text(verbatim: i.title))
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(Self.groups.enumerated()), id: \.offset) { n, group in
                    if n > 0 { gap }
                    ForEach(group, id: \.symbol) { button($0) }
                }
            }
            .padding(.horizontal, large ? 10 : 9)
        }
        .frame(height: large ? 30 : 28)
    }

    private var gap: some View { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1, height: 14).padding(.horizontal, large ? 6 : 4).accessibilityHidden(true) }
}

/// Сам редактор (AppKit) внутри колонки.
struct NoteEditorHost: NSViewRepresentable {
    let document: NoteDocument
    let state: NotesWindowState
    let controller: WeakBrowserWindow

    func makeNSView(context: Context) -> NoteEditorScroll {
        let v = NoteEditorScroll(document: document)
        let wc = controller
        v.editor.delegate = context.coordinator
        context.coordinator.open = { url in NotesPlace.openLink(url, in: wc.value) }
        v.editor.onRefusal = { text in Toast.show(verbatim: text, in: wc.value?.window, isError: true) }
        document.onKept = { _ in
            Toast.show(verbatim: String(localized: "Заметку изменили не в этом окне: другая версия сохранена рядом отдельной заметкой"), in: wc.value?.window)
        }
        state.editor = v.editor
        if state.focusEditor {
            state.focusEditor = false
            DispatchQueue.main.async { [weak v] in MainActor.assumeIsolated { if let v { v.window?.makeFirstResponder(v.editor) } } }
        }
        return v
    }

    func updateNSView(_ nsView: NoteEditorScroll, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var open: ((URL) -> Void)?   // → `NotesPlace.openLink`: правила ссылок окна

        /// Ссылка открывается во вкладке этого окна — и только http или https.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = (link as? URL) ?? (link as? String).flatMap(NoteLinks.url), NoteLinks.url(url.absoluteString) != nil { open?(url) }
            return true
        }
    }
}

// MARK: - Действия и меню

@MainActor
enum NotesActions {
    /// Отказ записи свойств оставляет выбор, фильтр и редактор на месте.
    static func reportMetadataFailure(in window: NSWindow?) {
        Toast.show(verbatim: NoteWords.refusal(.failed), in: window, isError: true)
    }

    static func pin(_ id: NoteID, _ on: Bool, in window: NSWindow?) {
        if !NoteStore.shared.setPinned(id, on) { reportMetadataFailure(in: window) }
    }

    static func color(_ id: NoteID, _ color: NoteColor?, in window: NSWindow?) {
        if !NoteStore.shared.setColor(id, color) { reportMetadataFailure(in: window) }
    }

    static func report(_ r: NoteTransfer.Report, in window: NSWindow?) {
        if r.refused.isEmpty {
            Toast.show(verbatim: String(localized: "Добавлено заметок: \(r.added.count)"), in: window)
        } else if r.added.isEmpty {
            Toast.showError(String(localized: "Файлы не добавлены"), details: r.refused.joined(separator: "\n"), in: window)
        } else {
            Toast.showError(String(localized: "Добавлено заметок: \(r.added.count), не добавлено файлов: \(r.refused.count)"), details: r.refused.joined(separator: "\n"), in: window)
        }
    }

    static func importAsk(_ state: NotesWindowState, window: NSWindow?) {
        let scope = state.scope
        NoteTransfer.pickFiles(window) { urls in
            guard !urls.isEmpty else { return }
            Task { @MainActor in report(await NoteTransfer.importFilesAsync(urls, into: scope), in: window) }
        }
    }

    /// Файлы бросили на список.
    static func drop(_ providers: [NSItemProvider], into state: NotesWindowState, window: NSWindow?) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty else { return false }
        let scope = state.scope
        Task { @MainActor in
            var urls: [URL] = []
            for p in files { if let u = await droppedFile(p) { urls.append(u) } }
            // Бросили свою же карточку обратно на список — это не импорт.
            urls.removeAll { $0.path.hasPrefix(NoteTransfer.dragFolder.path) }
            if !urls.isEmpty { report(await NoteTransfer.importFilesAsync(urls, into: scope), in: window) }
        }
        return true
    }

    /// Файл, который бросили. Поставщик может отдать и адрес сети (объявив себя файлом) — такой не берётся:
    /// читать его значило бы сходить в сеть мимо прокси профиля.
    static func droppedFile(_ p: NSItemProvider) async -> URL? {
        await withCheckedContinuation { done in
            _ = p.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url.flatMap { $0.isFileURL ? $0 : nil }) }
        }
    }

    static func exportAsk(_ id: NoteID, window: NSWindow?) {
        // Имя файла — из нынешнего текста, а не из карточки: в ней может быть название, которое уже стёрли.
        guard NoteStore.shared.card(id) != nil, let title = NoteTransfer.currentTitle(id) else { return }
        NoteTransfer.pickSaveFile(NoteTransfer.fileBase(title), window) { url in
            do {
                try NoteTransfer.export(id, to: url)
                Toast.showSaved(String(localized: "Заметка сохранена в файл"), files: [url], in: window)
            } catch { Toast.show(verbatim: NoteWords.refusal(error as? NoteError ?? .failed), in: window, isError: true) }
        }
    }

    /// «Сохранить как файл…» на плашке: текст, который не лёг в папку заметок, уходит туда, куда укажет человек.
    static func saveUnsavedAsFile(_ d: NoteDocument, window: NSWindow?) {
        NoteTransfer.pickSaveFile(NoteTransfer.fileBase(d.title), window) { url in
            do {
                try NoteTransfer.exportUnsaved(d, to: url)
                Toast.showSaved(String(localized: "Заметка сохранена в файл"), files: [url], in: window)
            } catch { Toast.show(verbatim: NoteWords.refusal(error as? NoteError ?? .failed), in: window, isError: true) }
        }
    }

    static func exportAllAsk(_ scope: NoteScope, window: NSWindow?) {
        NoteTransfer.pickFolder(window) { dir in
            do {
                let name = scope == .shared ? String(localized: "Заметки Kaban — общие") : String(localized: "Заметки Kaban — профиль")
                let r = try NoteTransfer.exportAll(scope, into: dir, folderName: name)
                if r.failed.isEmpty { Toast.showSaved(String(localized: "Экспортировано заметок: \(r.count)"), files: [r.folder], in: window) } else {
                    Toast.showError(String(localized: "Экспортировано заметок: \(r.count), не удалось прочитать: \(r.failed.count)"),
                                    details: r.failed.map { "• " + $0 }.joined(separator: "\n") + "\n\n" + String(localized: "Этих заметок в папке нет. Повторите экспорт позже."), in: window)
                }
            } catch { Toast.show(verbatim: NoteWords.refusal(error as? NoteError ?? .failed), in: window, isError: true) }
        }
    }

    /// Удаление без «Вы уверены?»: сразу, с «Вернуть» на плашке и по ⌘Z (две минуты — потом текст забывается).
    static func delete(_ id: NoteID, state: NotesWindowState?, window: NSWindow?) {
        let wasOpen = state?.open == id
        if wasOpen { state?.show(nil) }
        guard let removed = NoteStore.shared.delete(id) else {
            // Файл не удалился: заметка осталась в списке — человеку сказано, об успехе речи нет.
            if NoteStore.shared.card(id) != nil {
                if wasOpen { state?.show(id) }
                Toast.show(verbatim: String(localized: "Не удалось удалить заметку: файл остался на диске"), in: window, isError: true)
            }
            return
        }
        offerRestore(removed, in: window, until: UndoCenter.now().addingTimeInterval(120), String(localized: "Заметка удалена"))
    }

    /// «Вернуть» удалённую заметку говорит, что вышло на самом деле. Не вернулась (диск) — возврат предлагается снова,
    /// пока не вышел срок: её текст всё это время есть только здесь, в памяти.
    static func offerRestore(_ r: NoteStore.Removed, in window: NSWindow?, until: Date, _ message: String) {
        UndoCenter.offerReporting(message, actionName: String(localized: "удаление заметки"), in: window, profiles: r.id.scope.profileID.map { [$0] } ?? [],
                                  lifetime: max(1, until.timeIntervalSince(UndoCenter.now()))) {
            switch NoteStore.shared.restore(r) {
            case .complete: return .restored
            case .textOnly: return .partial(String(localized: "Текст заметки возвращён, но её свойства не записались. Проверьте место на диске."))
            case .failed: break
            }
            let gone = r.id.scope.profileID.map { BrowserApp.shared.profiles.profile($0) == nil } ?? false
            guard !gone, until.timeIntervalSince(UndoCenter.now()) > 1 else {
                return .failed(gone ? String(localized: "Заметка не возвращена: её профиль удалён.") : String(localized: "Заметка не возвращена: диск заполнен или недоступен."))
            }
            offerRestore(r, in: window, until: until, String(localized: "Заметка не возвращена: диск заполнен или недоступен. Попробуйте ещё раз."))
            return .handled
        }
    }

    static func move(_ id: NoteID, to scope: NoteScope, state: NotesWindowState, window: NSWindow?) {
        let wasOpen = state.open == id
        if wasOpen { state.show(nil) }
        do {
            let moved = try NoteStore.shared.move(id, to: scope)
            Toast.show(verbatim: scope == .shared ? String(localized: "Заметка стала общей: видна во всех окнах") : String(localized: "Заметка теперь видна только в этом профиле"), in: window)
            if wasOpen { state.show(moved) }
        } catch { Toast.show(verbatim: NoteWords.refusal(error as? NoteError ?? .failed), in: window, isError: true) }
    }

    // Меню под мышью — на время показа (постоянное меню SwiftUI пересобиралось бы на каждое изменение).

    private static func popUp(_ menu: NSMenu) { menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }

    static func listMenu(_ state: NotesWindowState, in wc: BrowserWindowController?) -> NSMenu {
        let m = NSMenu(), w = wc?.window, scope = state.scope
        m.addItem(ClosureMenuItem(plain: String(localized: "Импортировать .md или .txt…")) { importAsk(state, window: w) })
        let all = ClosureMenuItem(plain: scope == .shared ? String(localized: "Экспортировать все общие…") : String(localized: "Экспортировать все заметки профиля…")) { exportAllAsk(scope, window: w) }
        all.isEnabled = !NoteStore.shared.list(scope).isEmpty
        m.autoenablesItems = false
        m.addItem(all)
        return m
    }

    static func popUpListMenu(_ state: NotesWindowState, in wc: BrowserWindowController?) { popUp(listMenu(state, in: wc)) }

    static func noteMenu(_ id: NoteID, state: NotesWindowState, in wc: BrowserWindowController?) -> NSMenu {
        let m = NSMenu(), w = wc?.window
        m.addItem(ClosureMenuItem(plain: String(localized: "Найти в заметке")) { state.editor?.find(.showFindInterface) })
        m.addItem(ClosureMenuItem(plain: String(localized: "Экспортировать…")) { exportAsk(id, window: w) })
        if let other = state.scopes.first(where: { $0 != id.scope }) {
            m.addItem(ClosureMenuItem(plain: other == .shared ? String(localized: "Сделать общей") : String(localized: "Перенести в заметки этого профиля")) { move(id, to: other, state: state, window: w) })
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(plain: String(localized: "Удалить")) { delete(id, state: state, window: w) })
        return m
    }

    static func popUpNoteMenu(_ id: NoteID, state: NotesWindowState, in wc: BrowserWindowController?) { popUp(noteMenu(id, state: state, in: wc)) }

    static func popUpColorMenu(_ id: NoteID, in window: NSWindow?) {
        let m = NSMenu(), now = NoteStore.shared.card(id)?.color
        for c in NoteColor.allCases {
            let it = ClosureMenuItem(plain: NoteWords.color(c)) { NotesActions.color(id, c, in: window) }
            it.state = now == c ? .on : .off
            let dot = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { r in NoteWords.nsColor(c).setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill(); return true }
            it.image = dot
            m.addItem(it)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(plain: String(localized: "Без цвета")) { NotesActions.color(id, nil, in: window) })
        popUp(m)
    }

    /// Меню «Стиль», как в «Заметках» Apple: заглавие, заголовок, подзаголовок, основной текст. Галочка — у стиля
    /// строки с курсором. В файле это «# », «## », «### » и строка без знака.
    static func styleMenu(_ editor: NoteTextView) -> NSMenu {
        let m = NSMenu(), now = editor.line(at: editor.selectedRange().location)?.block ?? .text
        var isHeading = false
        if case .heading = now { isHeading = true }
        func add(_ title: String, _ format: NoteFormat, on: Bool) {
            let it = ClosureMenuItem(plain: title) { [weak editor] in
                guard let editor else { return }
                editor.window?.makeFirstResponder(editor)
                editor.setStyle(format)
            }
            it.state = on ? .on : .off
            m.addItem(it)
        }
        add(String(localized: "Заглавие"), .heading(1), on: now == .heading(1))
        add(String(localized: "Заголовок"), .heading(2), on: now == .heading(2))
        add(String(localized: "Подзаголовок"), .heading(3), on: now == .heading(3))
        m.addItem(.separator())
        add(String(localized: "Основной текст"), .body, on: !isHeading)
        return m
    }

    static func popUpStyleMenu(_ editor: NoteTextView?) {
        if let editor { popUp(styleMenu(editor)) }
    }
}
