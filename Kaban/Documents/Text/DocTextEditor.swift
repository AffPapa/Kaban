// Редактор текстового документа: две строки инструментов (стиль, шрифт и вставка; оформление букв и абзацев), лист по
// центру и строка состояния со счётом слов и знаков. Счёт идёт в фоне после паузы в наборе: набор он не задерживает.
import SwiftUI
import UniformTypeIdentifiers

struct DocTextEditor: View {
    @ObservedObject var model: DocTextModel
    @StateObject private var controller = DocTextController()
    @State private var refusal: String?
    @State private var selection: [NSRange] = []
    @State private var picked: DocWordCount.Tally?
    @State private var total = DocWordCount.Tally()

    var body: some View {
        VStack(spacing: 0) {
            DocTextBar(model: model, controller: controller, refusal: $refusal)
            Divider()
            if let refusal {
                HStack(spacing: 8) {
                    Label { Text(verbatim: refusal) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Spacer()
                    Button { self.refusal = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.hitBorderless)
                        .accessibilityLabel(Text("Закрыть"))
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                Divider()
            }
            DocTextHost(model: model, controller: controller) { refusal = $0 }
                .id(ObjectIdentifier(model))
            Divider()
            DocStatusLine(right: Self.count(total, picked))
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
            guard let view = note.object as? DocTextView, view === controller.view else { return }
            let ranges = view.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
            if ranges != selection { selection = ranges; picked = nil }
        }
        .task(id: selection) {
            guard !selection.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let text = model.storage.string, ranges = selection
            let part = await Task.detached(priority: .utility) { DocWordCount.selectedTally(text as NSString, ranges: ranges) }.value
            if !Task.isCancelled { picked = part }
        }
        // Счёт — после паузы в наборе и не на главном потоке: на тексте в миллионы знаков он идёт доли секунды.
        .task(id: model.revision) {
            if model.revision > 0 { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            let text = model.storage.string, ranges = selection
            let (all, part) = await Task.detached(priority: .utility) {
                (DocWordCount.tally(text as NSString), DocWordCount.selectedTally(text as NSString, ranges: ranges))
            }.value
            if !Task.isCancelled { (total, picked) = (all, part) }
        }
    }

    /// Правый край строки состояния: слова и знаки всего документа или выделенного.
    static func count(_ all: DocWordCount.Tally, _ picked: DocWordCount.Tally?) -> String {
        if let picked { return String(localized: "Выделено слов: \(String(picked.words)) из \(String(all.words)) · знаков: \(String(picked.characters))") }
        return String(localized: "Слов: \(String(all.words)) · Знаков: \(String(all.characters))")
    }
}

struct DocTextHost: NSViewRepresentable {
    let model: DocTextModel
    let controller: DocTextController
    let onRefusal: (String) -> Void

    func makeNSView(context: Context) -> DocTextScroll {
        let v = DocTextScroll(model: model, controller: controller)
        v.editor.onRefusal = onRefusal
        DispatchQueue.main.async { [weak v] in MainActor.assumeIsolated { v?.editor.refreshState() } }
        return v
    }
    func updateNSView(_ nsView: DocTextScroll, context: Context) {}
}

/// Лист с прокруткой и строкой «Найти».
@MainActor
final class DocTextScroll: NSScrollView {
    let editor: DocTextView

    init(model: DocTextModel, controller: DocTextController) {
        editor = DocTextView(model: model, controller: controller)
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = DocLook.desk
        borderType = .noBorder
        findBarPosition = .aboveContent
        documentView = editor
    }
    required init?(coder: NSCoder) { fatalError() }

    override func tile() {
        super.tile()
        editor.minSize = NSSize(width: 0, height: contentSize.height)
        if editor.frame.width != contentSize.width { editor.setFrameSize(NSSize(width: contentSize.width, height: max(editor.frame.height, contentSize.height))) }
    }
}

// MARK: - Панель

/// Две строки, как лента Word: сверху — отмена, стиль абзаца, шрифт, размер и вставка; снизу — оформление букв и абзацев.
/// Обе помещаются в самом узком пульте целиком: значки никуда не прячутся.
private struct DocTextBar: View {
    @ObservedObject var model: DocTextModel
    @ObservedObject var controller: DocTextController
    @Binding var refusal: String?
    @State private var pickingColor = false
    @State private var pickingMarker = false

    private static let row: CGFloat = 30
    private var s: DocTextState { controller.state }
    private func act(_ body: (DocTextView) -> Void) {
        guard let v = controller.view else { return }
        refusal = nil
        body(v)
        v.window?.makeFirstResponder(v)
    }

    var body: some View {
        VStack(spacing: 0) {
            // В совсем узком окне список шрифтов уходит: стиль и размер важнее.
            ViewThatFits(in: .horizontal) { first(font: true); first(font: false) }.frame(height: Self.row)
            second.frame(height: Self.row)
        }
        .padding(.vertical, 3)
    }

    private func first(font: Bool) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                DocBarButton("arrow.uturn.backward", "Отменить") { act { _ in model.undo.undo() } }.disabled(!model.undo.canUndo)
                DocBarButton("arrow.uturn.forward", "Повторить") { act { _ in model.undo.redo() } }.disabled(!model.undo.canRedo)
            }
            DocBarGap()
            Picker(selection: Binding(get: { s.style ?? .normal }, set: { v in act { $0.setStyle(v) } })) {
                ForEach(DocParagraphStyle.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            } label: { Text("Стиль абзаца") }
                .labelsHidden()
                .frame(width: 132)
                .help(Text("Стиль абзаца: ⌥⌘0 — обычный, ⌥⌘1–3 — заголовки"))
            if font { fontPicker }
            sizePicker
            DocBarGap()
            HStack(spacing: 2) {
                table
                DocBarButton("photo", "Вставить картинку") { pick() }
                Button { controller.editingLink = true } label: { DocBarGlyph(symbol: "link", on: s.link != nil) }
                    .buttonStyle(.hitBorderless)
                    .accessibilityLabel(Text("Ссылка (⌘K)"))
                    .help(Text("Ссылка (⌘K)"))
                    .popover(isPresented: $controller.editingLink, arrowEdge: .bottom) { DocLinkPopover(controller: controller) }
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                DocBarButton("printer", "Напечатать…") { act { $0.printDocument() } }
                DocBarButton("magnifyingglass", "Найти в документе (⌘F)") { act { $0.find(.showFindInterface) } }
            }
        }
        .padding(.horizontal, 10)
    }

    private var second: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                tool("bold", "Жирный (⌘B)", on: s.bold) { $0.toggle(.boldFontMask) }
                tool("italic", "Курсив (⌘I)", on: s.italic) { $0.toggle(.italicFontMask) }
                tool("underline", "Подчёркнутый (⌘U)", on: s.underline) { $0.toggleUnderline() }
                tool("strikethrough", "Зачёркнутый", on: s.strike) { $0.toggleStrike() }
                color
                marker
            }
            DocBarGap()
            HStack(spacing: 2) {
                tool("text.alignleft", "По левому краю", on: s.align == .left || s.align == .natural) { $0.setAlignment(to: .left) }
                tool("text.aligncenter", "По центру", on: s.align == .center) { $0.setAlignment(to: .center) }
                tool("text.alignright", "По правому краю", on: s.align == .right) { $0.setAlignment(to: .right) }
                tool("text.justify", "По ширине", on: s.align == .justified) { $0.setAlignment(to: .justified) }
            }
            DocBarGap()
            HStack(spacing: 2) {
                tool("list.bullet", "Список с точками", on: s.list == .bullet) { $0.toggleList(.bullet) }
                tool("list.number", "Список с номерами", on: s.list == .ordered) { $0.toggleList(.ordered) }
                tool("decrease.indent", "Уменьшить отступ", on: false) { $0.shiftIndent(-1) }
                tool("increase.indent", "Увеличить отступ", on: false) { $0.shiftIndent(1) }
            }
            DocBarGap()
            iconMenu("arrow.up.and.down.text.horizontal", "Межстрочный интервал и отступ первой строки") {
                ForEach(Self.spacings.indices, id: \.self) { i in
                    let (k, name) = Self.spacings[i]
                    DocMenuCheck(name, on: abs(s.line - k) < 0.03) { act { $0.setLineSpacing(k) } }
                }
                Divider()
                DocMenuCheck("Отступ первой строки", on: s.firstLine) { act { $0.toggleFirstLine() } }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
    }

    private static let spacings: [(CGFloat, LocalizedStringKey)] = [(1, "Одинарный интервал"), (1.15, "Интервал 1,15"), (1.5, "Полуторный интервал"), (2, "Двойной интервал")]

    private func tool(_ name: String, _ title: LocalizedStringKey, on: Bool, _ action: @escaping (DocTextView) -> Void) -> some View {
        DocBarButton(name, title, on: on) { act(action) }
    }

    /// Значок с выпадающим списком, одного размера с кнопками строки.
    private func iconMenu<C: View>(_ symbol: String, _ title: LocalizedStringKey, @ViewBuilder _ content: () -> C) -> some View {
        Menu(content: content) { Image(systemName: symbol).accessibilityLabel(Text(title)) }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: DocBar.cell.width, height: DocBar.cell.height)
            .accessibilityLabel(Text(title))
            .help(Text(title))
    }

    // MARK: Шрифт и размер

    /// Шрифт под курсором есть в списке всегда: у текста из файла он может быть любым.
    private var fontPicker: some View {
        let all = DocLook.families.contains(s.family) ? DocLook.families : DocLook.families + [s.family]
        return Picker(selection: Binding(get: { s.family }, set: { v in act { $0.setFontFamily(v) } })) {
            ForEach(all, id: \.self) { Text(verbatim: $0).tag($0) }
        } label: { Text("Шрифт") }
            .labelsHidden()
            .frame(width: 132)
            .help(Text("Шрифт"))
    }

    private var sizePicker: some View {
        let all = DocLook.sizes.contains(s.size) ? DocLook.sizes : (DocLook.sizes + [s.size]).sorted()
        return Picker(selection: Binding(get: { s.size }, set: { v in act { $0.setFontSize(v) } })) {
            ForEach(all, id: \.self) { Text(verbatim: Self.sizeName($0)).tag($0) }
        } label: { Text("Размер шрифта") }
            .labelsHidden()
            .frame(width: 62)
            .help(Text("Размер шрифта"))
    }

    /// «12», «10,5» — без лишних нулей.
    private static func sizeName(_ v: CGFloat) -> String { Double(v).formatted(.number.precision(.fractionLength(0...1))) }

    // MARK: Цвет и маркер

    // Цвета средней яркости: читаются и на светлом, и на тёмном листе.
    private static let colors: [(String?, LocalizedStringKey)] = [(nil, "Обычный цвет"), ("D32F2F", "Красный"), ("E07B00", "Оранжевый"), ("2E8B3D", "Зелёный"),
                                                                  ("1F6FD6", "Синий"), ("7B3FC4", "Фиолетовый"), ("808080", "Серый")]
    // Маркеры светлые, как у настоящего текстовыделителя; в тёмной теме рисуются вполсилы (`DocScreenLayout`).
    private static let markers: [(String?, LocalizedStringKey)] = [(nil, "Без выделения"), ("FFF176", "Жёлтый"), ("A5D6A7", "Зелёный"), ("81D4FA", "Голубой"),
                                                                   ("F8BBD0", "Розовый"), ("FFCC80", "Оранжевый")]

    private func tint(_ hex: String?) -> Color? { hex.flatMap(DocLook.color(hex:)).map(Color.init(nsColor:)) }

    private var color: some View {
        Button { pickingColor = true } label: {
            DocBarGlyph(symbol: "character").overlay(alignment: .bottom) { Capsule().fill(tint(s.color) ?? Color.primary).frame(width: 14, height: 3) }
        }
        .buttonStyle(.hitBorderless)
        .accessibilityLabel(Text("Цвет текста"))
        .help(Text("Цвет текста"))
        .popover(isPresented: $pickingColor, arrowEdge: .bottom) {
            swatches(Self.colors, current: s.color, none: "circle.fill") { hex in pickingColor = false; act { $0.setColor(hex) } }
        }
    }

    private var marker: some View {
        Button { pickingMarker = true } label: {
            DocBarGlyph(symbol: "highlighter", on: s.highlight != nil).overlay(alignment: .bottom) {
                if let c = tint(s.highlight) { Capsule().fill(c).frame(width: 14, height: 3) }
            }
        }
        .buttonStyle(.hitBorderless)
        .accessibilityLabel(Text("Выделить маркером"))
        .help(Text("Выделить маркером"))
        .popover(isPresented: $pickingMarker, arrowEdge: .bottom) {
            swatches(Self.markers, current: s.highlight, none: "circle.slash") { hex in pickingMarker = false; act { $0.setHighlight(hex) } }
        }
    }

    /// Кружки цветов; первый — «без цвета» значком `none`.
    private func swatches(_ items: [(String?, LocalizedStringKey)], current: String?, none: String, _ pick: @escaping (String?) -> Void) -> some View {
        HStack(spacing: 8) {
            ForEach(items.indices, id: \.self) { i in
                let (hex, name) = items[i]
                Button { pick(hex) } label: {
                    Group {
                        if let c = tint(hex) { Circle().fill(c) } else { Image(systemName: none).resizable().foregroundStyle(Color.primary) }
                    }
                    .frame(width: 20, height: 20)
                    .overlay { if current == hex { Circle().strokeBorder(Color.accentColor, lineWidth: 2).padding(-3) } }
                }
                .buttonStyle(.hitPlain)
                .accessibilityLabel(Text(name))
                .help(Text(name))
            }
        }
        .padding(12)
    }

    // MARK: Таблица и картинка

    private var table: some View {
        iconMenu("tablecells", "Таблица") {
            if s.inTable {
                Button("Добавить строку ниже") { act { $0.editTable(.addRow) } }
                Button("Добавить столбец справа") { act { $0.editTable(.addColumn) } }
                Divider()
                Button("Удалить строку") { act { $0.editTable(.deleteRow) } }
                Button("Удалить столбец") { act { $0.editTable(.deleteColumn) } }
                Button("Удалить таблицу") { act { $0.editTable(.deleteTable) } }
            } else {
                ForEach([[2, 2], [3, 2], [3, 3], [4, 4], [6, 5]], id: \.self) { n in
                    Button("Таблица \(n[0]) × \(n[1])") { act { $0.insertTable(rows: n[0], columns: n[1]) } }
                }
            }
        }
    }

    /// Картинка — только файлом с этого Mac: из сети документ ничего не берёт.
    private func pick() {
        guard let v = controller.view, let window = v.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .gif, .tiff, .bmp, .heic]
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { r in
            guard r == .OK, let url = panel.url else { return }
            guard let d = DocImages.load(url) else { refusal = String(localized: "Файл картинки не читается"); return }
            act { $0.insertPicture(d, name: url.lastPathComponent) }
        }
    }
}

/// Адрес ссылки: вписать, поправить, скопировать, убрать. Сама ссылка по нажатию не открывается.
private struct DocLinkPopover: View {
    @ObservedObject var controller: DocTextController
    @State private var address = ""
    @State private var wrong = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(text: $address, prompt: Text(verbatim: "https://")) { Text("Адрес ссылки") }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
                .onSubmit(save)
            if wrong { Text("Нужен адрес сайта или почты: https://… или mailto:…").font(.caption).foregroundStyle(.red) }
            HStack {
                if let link = controller.state.link {
                    Button("Убрать ссылку") { controller.view?.removeLink(); close() }
                    Button("Копировать адрес") {
                        let board = controller.view?.board ?? .general   // тот же буфер, что у поля: в проверках он свой
                        board.clearContents(); board.setString(link, forType: .string); close()
                    }
                    if let open = DocTextView.openLink, let url = DocLook.link(link) {
                        Button("Открыть") { let w = controller.view?.window; close(); open(url, w) }
                    }
                }
                Spacer()
                Button("Готово", action: save).keyboardShortcut(.defaultAction).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .onAppear { address = controller.state.link ?? "" }
    }

    private func save() { if controller.view?.setLink(address) == true { close() } else { wrong = true } }
    private func close() {
        controller.editingLink = false
        if let v = controller.view { v.window?.makeFirstResponder(v) }
    }
}
