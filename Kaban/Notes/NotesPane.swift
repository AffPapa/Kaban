// Раздел пульта «Заметки» (N7, образец — Kaban Desk): слева карточки, справа сама заметка; ярлык, архив, поиск и
// «+ Заметка» — в строке окна (`PaneTop`, F6). Это те же общие заметки, что в колонке заметок окна профиля: то же хранилище (`NoteStore`), тот же редактор
// (`NoteTextView`), та же запись и «Вернуть». Здесь добавлены ярлыки, архив и «Сделать документом».
// Пульт — не профиль: заметки профилей он не показывает. Запертый Kaban заметок не показывает. В сеть отсюда ничего не ходит.
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class NotesPult: ObservableObject {
    static let shared = NotesPult()

    /// То же состояние, что у окна браузера, но без профиля: разделы — только общие заметки.
    let state = NotesWindowState(ref: .privateSession(UUID()))
    /// Выбранный ярлык; nil — «Все ярлыки».
    @Published var label: String?
    /// Показан архив, а не обычный список.
    @Published var showsArchive = false
    /// Заметка, которая была открыта, когда из раздела ушли: при возврате открывается она же.
    private var last: NoteID?
    private var bag: AnyCancellable?

    init() {
        state.window = { ControlCenter.window }
        bag = state.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    var window: NSWindow? { ControlCenter.window }

    // MARK: Список

    /// Карточки под архив, ярлык и запрос: название и выдержка — сразу, текст — когда дочитаются файлы (`state.hits`).
    func shown(_ all: [NoteCard]) -> [NoteCard] {
        let q = state.query.trimmingCharacters(in: .whitespaces), want = label?.lowercased()
        return all.filter { c in
            guard c.archived == showsArchive else { return false }
            if let want, !c.labels.contains(where: { $0.lowercased() == want }) { return false }
            guard !q.isEmpty else { return true }
            return c.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || c.preview.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || c.labels.contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                || state.found(c.id.id, query: q)
        }
    }

    /// Раздел показан: открыта прежняя заметка, а без неё — первая из списка.
    func appear() {
        guard !NoteStore.shared.isLocked() else { return }
        NoteStore.shared.sync(.shared)
        settle(prefer: last)
    }

    /// Из раздела ушли: заметка дописывается и отпускается (пустая новая при этом не остаётся в списке).
    func leave() {
        last = state.open
        state.show(nil)
    }

    /// Справа всегда стоит заметка из показанного списка. Открытая и в нём есть — остаётся.
    func settle(prefer: NoteID? = nil) {
        let list = shown(NoteStore.shared.list(.shared))
        if let open = state.open, list.contains(where: { $0.id == open }) { return }
        if let prefer, list.contains(where: { $0.id == prefer }), state.show(prefer) { return }
        state.show(list.first?.id)
    }

    /// Ярлык, которого больше нет ни у одной заметки, выбранным не остаётся.
    func dropStaleLabel() {
        if let l = label, !NoteStore.shared.labels(in: .shared).contains(where: { $0.lowercased() == l.lowercased() }) { label = nil }
    }

    // MARK: Действия

    /// «Новая заметка»: пустая, сразу открыта, курсор в тексте. С выбранным ярлыком — получает его.
    @discardableResult
    func newNote(text: String = "") -> NoteID? {
        guard !NoteStore.shared.isLocked() else { return nil }
        do {
            let id = try NoteStore.shared.create(in: .shared, text: text)
            (state.query, showsArchive) = ("", false)
            if let label, !NoteStore.shared.setLabels(id, [label]) {
                self.label = nil
                Toast.show(verbatim: String(localized: "Заметка создана, но ярлык не записался. Фильтр снят."), in: window, isError: true)
            }
            state.show(id, focus: true)
            return id
        } catch {
            Toast.show(verbatim: NoteWords.refusal(error as? NoteError ?? .failed), in: window, isError: true)
            return nil
        }
    }

    /// Открыть заметку в разделе: архивную — в архиве, обычную — в списке; ярлык и поиск сбрасываются, если прячут её.
    @discardableResult
    func open(_ id: NoteID) -> Bool {
        guard id.scope == .shared, let c = NoteStore.shared.card(id) else { return false }
        showsArchive = c.archived
        if !shown(NoteStore.shared.list(.shared)).contains(where: { $0.id == id }) { (label, state.query) = (nil, "") }
        return state.show(id)
    }

    func setArchived(_ id: NoteID, _ on: Bool) {
        NoteDocuments.shared.flush(id)
        guard NoteStore.shared.setArchived(id, on) else {
            Toast.show(verbatim: NoteWords.refusal(.failed), in: window, isError: true)
            return
        }
        settle()
        let w = window
        Toast.show(verbatim: on ? String(localized: "Заметка в архиве") : String(localized: "Заметка возвращена из архива"), in: w,
                   action: .init(String(localized: "Вернуть")) { [weak self] in
                       guard NoteStore.shared.setArchived(id, !on) else {
                           Toast.show(verbatim: NoteWords.refusal(.failed), in: self?.window, isError: true)
                           return
                       }
                       self?.settle()
                   })
    }

    func delete(_ id: NoteID) {
        NotesActions.delete(id, state: state, window: window)
        settle()
    }

    func toggleLabel(_ id: NoteID, _ label: String) {
        guard let c = NoteStore.shared.card(id) else { return }
        let has = c.labels.contains { $0.lowercased() == label.lowercased() }
        setLabels(id, has ? c.labels.filter { $0.lowercased() != label.lowercased() } : c.labels + [label])
    }

    func setLabels(_ id: NoteID, _ labels: [String]) {
        guard labels.count <= NoteLimit.labels else {
            Toast.show(verbatim: String(localized: "У заметки уже \(NoteLimit.labels) ярлыков — больше не добавить"), in: window, isError: true)
            return
        }
        guard NoteStore.shared.setLabels(id, labels) else { return NotesActions.reportMetadataFailure(in: window) }
        dropStaleLabel()
    }

    /// «Новый ярлык…» — маленькое поле у мыши; подсказывает уже заведённые.
    func askNewLabel(_ id: NoteID) {
        guard let c = NoteStore.shared.card(id) else { return }
        guard c.labels.count < NoteLimit.labels else {
            Toast.show(verbatim: String(localized: "У заметки уже \(NoteLimit.labels) ярлыков — больше не добавить"), in: window, isError: true)
            return
        }
        let known = NoteStore.shared.labels(in: .shared).filter { l in !c.labels.contains { $0.lowercased() == l.lowercased() } }
        InlinePrompt.show(title: String(localized: "Новый ярлык"), placeholder: String(localized: "Например: работа"), suggestions: known) { text in
            guard let c = NoteStore.shared.card(id), let l = NoteStore.cleanLabel(text) else { return }
            self.setLabels(id, c.labels + [l])
        }
    }

    /// «Сделать документом»: текст заметки становится текстовым документом в «Документах» (через тот же приём файла .md,
    /// что «Открыть файл…»), сама заметка уходит с «Вернуть». Документ не создался — заметка остаётся как была.
    func makeDocument(_ id: NoteID) {
        guard let text = NoteDocuments.shared.current(id) else { return }
        guard !text.isBlankNote else { Toast.show(verbatim: String(localized: "Заметка пуста — делать документом нечего"), in: window, isError: true); return }
        let w = window
        Task { @MainActor in
            guard let doc = await Self.document(from: text) else {
                Toast.show(verbatim: String(localized: "Не удалось сделать документ: диск заполнен, недоступен или документов слишком много. Заметка осталась на месте."), in: w, isError: true)
                return
            }
            let wasOpen = state.open == id
            if wasOpen { state.show(nil) }
            if let removed = NoteStore.shared.delete(id) {
                NotesActions.offerRestore(removed, in: w, until: UndoCenter.now().addingTimeInterval(120), String(localized: "Заметка стала документом"))
            } else if wasOpen { state.show(id) }   // заметка не удалилась — документ всё равно есть, заметка остаётся
            settle()
            ControlCenter.show(.documents)
            DocumentsModel.shared.open(doc)
        }
    }

    /// Текст заметки → документ. Файл .md на миг кладётся во временную папку программы (как при перетаскивании карточки)
    /// и сразу убирается.
    static func document(from text: String) async -> UUID? {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("kaban-note-doc-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let title = NoteTransfer.title(of: text)
        let file = dir.appendingPathComponent(NoteTransfer.fileBase(title.isEmpty ? String(localized: "Без названия") : title) + ".md")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try SecureFile.write(Data(text.utf8), to: file)
        } catch { return nil }
        return await DocStore.shared.importFiles([file]).added.first
    }

    /// Нажали ссылку в заметке: у пульта своего профиля нет — профиль выбирает человек (то же окошко, что «Открыть ссылку
    /// в профиле…»). Только http и https; запертый Kaban не открывает ничего.
    @discardableResult
    static func openLink(_ url: URL) -> Bool {
        guard !NoteStore.shared.isLocked(), NoteLinks.url(url.absoluteString) != nil else { return false }
        pickProfile(CleanLink.clean(url))
        return true
    }
    /// Чем спросить профиль (в проверках подменяется).
    static var pickProfile: @MainActor (URL) -> Void = { LinkInProfile.start(url: $0, scope: .controlCenter, origin: nil, anchor: ControlCenter.window) }
}

/// Заметки для «Главной»: плитка «Новая заметка» и блок «Заметки». Запертый Kaban не отдаёт ничего.
@MainActor
enum NotesHome {
    /// Последние общие заметки (без архива): закреплённые, затем свежие. За изменениями следить по `NoteStore.shared.revision`.
    static func recent(_ limit: Int = 4) -> [NoteCard] { Array(NoteStore.shared.list(.shared).lazy.filter { !$0.archived }.prefix(limit)) }

    /// Открыть раздел «Заметки» с новой пустой заметкой, курсор — в тексте.
    @discardableResult
    static func new() -> NoteID? {
        guard !NoteStore.shared.isLocked() else { return nil }
        ControlCenter.show(.notes)
        return NotesPult.shared.newNote()
    }

    /// Открыть раздел «Заметки» на этой заметке. false — заметки нет или Kaban заперт.
    @discardableResult
    static func open(_ id: NoteID) -> Bool {
        guard NoteStore.shared.card(id) != nil else { return false }
        ControlCenter.show(.notes)
        return NotesPult.shared.open(id)
    }
}

// MARK: - Раздел

struct NotesPane: View {
    @ObservedObject var model: NotesPult
    @ObservedObject private var store = NoteStore.shared
    @ObservedObject private var lock = NotesLockWatch.shared

    static let listWidth: CGFloat = 250

    var body: some View {
        // Верх раздела — в строке окна (`PaneTop`): ярлык, архив, «…», поиск и «+ Заметка». Своей шапки у раздела нет.
        content.paneTop(.notes, lock.isLocked ? .none : Self.top(model))
    }

    /// Что «Заметки» кладут в строку окна. Запертый Kaban — ничего.
    static func top(_ model: NotesPult) -> PaneTop {
        PaneTop(
            search: .init(Binding(get: { model.state.query }, set: { model.state.query = $0 }), prompt: String(localized: "Поиск в заметках")),
            create: .button(String(localized: "Заметка"), help: String(localized: "Новая заметка. Заметки общие для всех профилей")) { model.newNote() },
            items: [
                .menu(model.label ?? String(localized: "Все ярлыки"), symbol: "tag", help: String(localized: "Показать заметки с одним ярлыком"), titled: true) {
                    NotesPultMenus.labelFilter(model)
                },
                .button(String(localized: "Архив"), symbol: model.showsArchive ? "archivebox.fill" : "archivebox",
                        help: model.showsArchive ? String(localized: "Вернуться к заметкам") : String(localized: "Показать архив"), on: model.showsArchive) {
                    model.showsArchive.toggle()
                },
                .more(help: String(localized: "Импорт и экспорт")) { NotesPultMenus.list(model) },
            ])
    }

    @ViewBuilder private var content: some View {
        if lock.isLocked {
            EmptyPane("Kaban заперт", "lock", "Отоприте Kaban, чтобы увидеть заметки.") {}
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let all = store.list(.shared)
            VStack(spacing: 0) {
                NotesPultBanner(model: model)
                if all.isEmpty {
                    EmptyPane("Заметок пока нет", "note.text", "Запишите мысль, список дел или кусок страницы. Заметки общие: их видно здесь и в колонке заметок любого окна профиля.") {
                        Button("Новая заметка") { model.newNote() }.buttonStyle(.borderedProminent)
                        Button("Импортировать .md или .txt…") { NotesActions.importAsk(model.state, window: model.window) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack(spacing: 0) {
                        NotesPultList(model: model, all: all).frame(width: Self.listWidth)
                        Divider()
                        if let id = model.state.open, let card = store.card(id) {
                            NotesPultEditor(model: model, id: id, card: card).id(id)
                        } else {
                            EmptyPane(model.showsArchive ? "В архиве пусто" : "Заметка не выбрана", model.showsArchive ? "archivebox" : "note.text",
                                      model.showsArchive ? "Сюда попадают заметки, убранные кнопкой «В архив»." : "Выберите заметку слева или создайте новую.") {}
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .fitsWindowHeight()
            .onAppear { model.appear() }
            .onDisappear { model.leave() }
            .onChange(of: store.revision) { model.dropStaleLabel(); model.settle() }
            .onChange(of: model.label) { model.settle() }
            .onChange(of: model.showsArchive) { model.settle() }
            // Поиск по тексту повторяется и когда меняется сам список: находка появляется без повторного ввода запроса.
            .task(id: model.state.query + "|\(store.revision)") { await model.state.search(model.state.query, pause: 180_000_000) }
        }
    }
}

/// Плашка «Не удалось сохранить заметку» — как в колонке заметок окна.
private struct NotesPultBanner: View {
    @ObservedObject var model: NotesPult
    @ObservedObject private var documents = NoteDocuments.shared

    var body: some View {
        if let d = documents.unsaved(in: [.shared]).first {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(verbatim: String(localized: "Не удалось сохранить заметку") + ": " + d.title + " — " + NoteWords.refusal(.failed)).lineLimit(2).summaryLineText()
                Spacer(minLength: 8)
                Button("Повторить запись") { d.flush() }.fixedSize()
                Button("Сохранить как файл…") { NotesActions.saveUnsavedAsFile(d, window: model.window) }.fixedSize()
            }
            .font(.callout).padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.14))
            .accessibilityElement(children: .contain)
            Divider()
        }
    }
}

// MARK: - Список слева

private struct NotesPultList: View {
    @ObservedObject var model: NotesPult
    let all: [NoteCard]
    @State private var dropping = false

    var body: some View {
        let cards = model.shown(all)
        VStack(spacing: 0) {
            if model.showsArchive {
                Text("Архив").font(.caption.weight(.semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
            }
            Group {
                if cards.isEmpty { nothing } else {
                    ScrollView {
                        let parts = NoteSections.split(cards)
                        LazyVStack(spacing: 4) {
                            if !parts.pinned.isEmpty {
                                NoteSectionTitle(title: "Закреплённые").padding(.horizontal, 6).padding(.bottom, 2)
                                ForEach(parts.pinned) { NotesPultCard(card: $0, model: model, selected: model.state.open == $0.id) }
                                if !parts.rest.isEmpty { NoteSectionTitle(title: "Заметки").padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 2) }
                            }
                            ForEach(parts.rest) { NotesPultCard(card: $0, model: model, selected: model.state.open == $0.id) }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 8)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4])).padding(6) } }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { NotesActions.drop($0, into: model.state, window: model.window) }
    }

    private var nothing: some View {
        VStack(spacing: 6) {
            Image(systemName: model.state.query.isEmpty ? (model.showsArchive ? "archivebox" : "tag") : "magnifyingglass").font(.system(size: 22, weight: .light)).foregroundStyle(.secondary)
            Text(model.state.query.isEmpty ? (model.showsArchive ? "В архиве пусто" : "С этим ярлыком заметок нет") : "Ничего не нашлось").font(.callout.weight(.semibold))
            if !model.state.query.isEmpty { Button("Сбросить поиск") { model.state.query = "" }.buttonStyle(.hitLink) }
            else if model.label != nil { Button("Все ярлыки") { model.label = nil }.buttonStyle(.hitLink) }
        }
        .multilineTextAlignment(.center).padding(.horizontal, 12)
    }
}

/// Карточка: название, под ним дата и начало текста, ниже ярлыки. Выбранная подсвечена мягко, цвет-метка — полоской слева.
private struct NotesPultCard: View {
    let card: NoteCard
    @ObservedObject var model: NotesPult
    let selected: Bool
    @State private var hovered = false

    var body: some View {
        Button { model.state.show(card.id) } label: { face }
            .buttonStyle(.hitPlain)
            .onHover { hovered = $0 }
            .contextMenu {
                Button(card.pinned ? "Открепить" : "Закрепить") { NotesActions.pin(card.id, !card.pinned, in: model.window) }
                Button(card.archived ? "Вернуть из архива" : "В архив") { model.setArchived(card.id, !card.archived) }
                Divider()
                Button("Сделать документом") { model.makeDocument(card.id) }
                Button("Экспортировать…") { NotesActions.exportAsk(card.id, window: model.window) }
                Divider()
                Button("Удалить") { model.delete(card.id) }
            }
            .onDrag { NoteTransfer.dragProvider(card.id) ?? NSItemProvider() }
            .accessibilityLabel(Text(verbatim: NoteWords.title(card) + (card.pinned ? ", " + String(localized: "закреплена") : "")))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var face: some View {
        HStack(alignment: .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 1.5).fill(card.color.map { Color(nsColor: NoteWords.nsColor($0)) } ?? .clear).frame(width: 3).padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 3) {
                NoteCardText(card: card, lines: NoteCardText.usualLines)
                if !card.labels.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "tag").font(.system(size: 9)).accessibilityHidden(true)
                        Text(verbatim: card.labels.joined(separator: ", ")).lineLimit(1).truncationMode(.tail)
                    }
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            .padding(.leading, 7).padding(.trailing, 10).padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.18) : hovered ? Color(nsColor: .labelColor).opacity(0.05) : .clear))
        .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Заметка справа

private struct NotesPultEditor: View {
    @ObservedObject var model: NotesPult
    let id: NoteID
    let card: NoteCard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button { NotesPultMenus.popUp(NotesPultMenus.labels(id, model)) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "tag").font(.system(size: 11))
                        Text("Ярлыки · \(card.labels.count)").lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 12)).padding(.horizontal, 9).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .labelColor).opacity(0.07)))
                }
                .buttonStyle(.hitPlain).fixedSize().help("Ярлыки заметки").accessibilityLabel("Ярлыки заметки")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(card.labels, id: \.self) { l in
                            Text(verbatim: l).font(.system(size: 11)).lineLimit(1).padding(.horizontal, 7).frame(height: 20)
                                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                        }
                    }
                }
                .frame(height: 24)
                Spacer(minLength: 4)
                tool(card.pinned ? "pin.fill" : "pin", card.pinned ? "Открепить" : "Закрепить вверху списка") { NotesActions.pin(id, !card.pinned, in: model.window) }
                Button { NotesActions.popUpColorMenu(id, in: model.window) } label: {
                    Image(systemName: NoteWords.colorSymbol(card.color)).font(.system(size: 13))
                        .foregroundStyle(card.color.map { Color(nsColor: NoteWords.nsColor($0)) } ?? Color.primary).frame(width: 26, height: 24)
                }
                .buttonStyle(.hitBorderless).help("Цвет-метка: полоска слева у заметки в списке").accessibilityLabel("Цвет-метка")
                tool("doc.badge.plus", "Сделать документом") { model.makeDocument(id) }
                tool("square.and.arrow.up", "Экспортировать в файл…") { NotesActions.exportAsk(id, window: model.window) }
                tool(card.archived ? "arrow.uturn.backward" : "archivebox", card.archived ? "Вернуть из архива" : "В архив") { model.setArchived(id, !card.archived) }
                tool("trash", "Удалить") { model.delete(id) }
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
            NoteFormatBar(state: model.state, large: true)
            Divider()
            if let doc = model.state.document, doc.id == id {
                NotesPultEditorHost(document: doc, state: model.state)
            } else {
                Text("Заметку не удалось прочитать").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    Text("Первая строка — название. Заметку видят все профили.").lineLimit(1)
                    Text("Заметку видят все профили").lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 4)
                if model.state.document?.failed == true {
                    Text("Не сохранено").foregroundStyle(.red).help(Text(verbatim: NoteWords.refusal(.failed)))
                } else {
                    Text("Сохранено \(NoteWords.date(card.modified))").lineLimit(1).layoutPriority(1)
                }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 14).frame(height: 26)
        }
    }

    private func tool(_ symbol: String, _ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 13)).frame(width: 26, height: 24) }
            .buttonStyle(.hitBorderless).help(Text(title)).accessibilityLabel(Text(title))
    }
}

/// Тот же редактор (AppKit), что в колонке заметок окна; ссылки — через выбор профиля.
private struct NotesPultEditorHost: NSViewRepresentable {
    let document: NoteDocument
    let state: NotesWindowState

    func makeNSView(context: Context) -> NoteEditorScroll {
        let v = NoteEditorScroll(document: document)
        v.editor.delegate = context.coordinator
        v.editor.onRefusal = { text in Toast.show(verbatim: text, in: ControlCenter.window, isError: true) }
        document.onKept = { _ in
            Toast.show(verbatim: String(localized: "Заметку изменили не в этом окне: другая версия сохранена рядом отдельной заметкой"), in: ControlCenter.window)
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
        /// Сама ссылка не открывается никогда: только через выбор профиля.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = (link as? URL) ?? (link as? String).flatMap(NoteLinks.url) { NotesPult.openLink(url) }
            return true
        }
    }
}

// MARK: - Меню под мышью (на время показа)

@MainActor
enum NotesPultMenus {
    static func popUp(_ menu: NSMenu) { menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }

    /// «…» в строке окна: импорт и экспорт.
    static func list(_ model: NotesPult) -> NSMenu {
        let m = NSMenu(), w = model.window
        m.autoenablesItems = false
        m.addItem(ClosureMenuItem(plain: String(localized: "Импортировать .md или .txt…")) { NotesActions.importAsk(model.state, window: w) })
        let all = ClosureMenuItem(plain: String(localized: "Экспортировать все общие…")) { NotesActions.exportAllAsk(.shared, window: w) }
        all.isEnabled = !NoteStore.shared.list(.shared).isEmpty
        m.addItem(all)
        return m
    }

    /// «Все ярлыки» в строке окна.
    static func labelFilter(_ model: NotesPult) -> NSMenu {
        let m = NSMenu()
        let every = ClosureMenuItem(plain: String(localized: "Все ярлыки")) { model.label = nil }
        every.state = model.label == nil ? .on : .off
        m.addItem(every)
        let labels = NoteStore.shared.labels(in: .shared)
        if labels.isEmpty {
            let none = NSMenuItem(title: String(localized: "Ярлыков пока нет — добавьте их в заметке"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            m.addItem(none)
        } else { m.addItem(.separator()) }
        for l in labels {
            let it = ClosureMenuItem(plain: l) { model.label = l }
            it.state = model.label?.lowercased() == l.lowercased() ? .on : .off
            m.addItem(it)
        }
        return m
    }

    /// «Ярлыки · N» у заметки: отметить готовые, завести новый, убрать все.
    static func labels(_ id: NoteID, _ model: NotesPult) -> NSMenu {
        let m = NSMenu(), mine = NoteStore.shared.card(id)?.labels ?? []
        m.autoenablesItems = false
        for l in NoteStore.shared.labels(in: .shared) {
            let it = ClosureMenuItem(plain: l) { model.toggleLabel(id, l) }
            it.state = mine.contains { $0.lowercased() == l.lowercased() } ? .on : .off
            m.addItem(it)
        }
        if m.numberOfItems > 0 { m.addItem(.separator()) }
        m.addItem(ClosureMenuItem(plain: String(localized: "Новый ярлык…")) { model.askNewLabel(id) })
        let clear = ClosureMenuItem(plain: String(localized: "Убрать все ярлыки")) { model.setLabels(id, []) }
        clear.isEnabled = !mine.isEmpty
        m.addItem(clear)
        return m
    }
}
