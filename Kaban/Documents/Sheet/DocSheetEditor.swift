import AppKit
import SwiftUI

/// Редактор таблицы: одна строка инструментов, строка формулы, сетка, листы с итогами выделенного и строка состояния.
struct DocSheetEditor: View {
    @ObservedObject var model: DocBookModel
    // Открыли другую таблицу на том же месте — всё состояние сетки заводится заново.
    var body: some View { DocSheetBody(model: model).id(ObjectIdentifier(model)) }
}

private struct DocSheetBody: View {
    @StateObject private var controller: DocSheetController
    init(model: DocBookModel) { _controller = StateObject(wrappedValue: DocSheetController(model)) }

    var body: some View { DocSheetFrame(controller: controller) }
}

/// Сам редактор вокруг готового управления (так его показывают и проверки).
struct DocSheetFrame: View {
    @ObservedObject var controller: DocSheetController

    var body: some View {
        VStack(spacing: 0) {
            DocSheetToolbar(controller: controller)
            HStack(spacing: 8) {
                Text(controller.address)
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(.primary).lineLimit(1)
                    .frame(width: 76, alignment: .leading)
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityLabel("Выбрано: \(controller.address)")
                Image(systemName: "function").font(.system(size: 11)).foregroundStyle(.tertiary).accessibilityHidden(true)
                DocFormulaField(controller: controller).frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 12).frame(height: DocBar.formula)
            Divider()
            if controller.findShown { DocFindBar(controller: controller); Divider() }
            DocGridHost(controller: controller)
            Divider()
            DocSheetFooter(controller: controller)
            Divider()
            // Лист один — считать нечего: строка «Лист 1 из 1» не показывается (U9).
            DocStatusLine(right: controller.model.book.sheets.count > 1 ? String(localized: "Лист \(String(controller.index + 1)) из \(String(controller.model.book.sheets.count))") : nil)
        }
        .onDisappear { controller.finishEdit() }
    }
}

private struct DocGridHost: NSViewRepresentable {
    let controller: DocSheetController
    func makeNSView(context: Context) -> DocGridView { DocGridView(controller) }
    func updateNSView(_ v: DocGridView, context: Context) {}
}

// MARK: Панель вида

private struct DocSheetToolbar: View {
    @ObservedObject var controller: DocSheetController

    var body: some View {
        // В узком окне редкое уходит в «Ещё», а не обрезается: сначала буфер и цвета, в самом узком — и сортировка.
        ViewThatFits(in: .horizontal) { row(0); row(1); row(2) }
            .frame(height: DocBar.height)
    }

    private func row(_ tight: Int) -> some View {
        let s = controller.activeStyle, undo = controller.model.undo, compact = tight > 0
        return HStack(spacing: 6) {
            HStack(spacing: 2) {
                DocBarButton("arrow.uturn.backward", "Отменить") { controller.undo() }.disabled(!undo.canUndo)
                DocBarButton("arrow.uturn.forward", "Повторить") { controller.redo() }.disabled(!undo.canRedo)
            }
            // Группы как в Excel (U9): буфер · шрифт · выравнивание · «Формат» · «Формула» · «Сортировка и фильтр» · «Структура».
            if !compact {
                DocBarGap()
                HStack(spacing: 2) {
                    DocBarButton("scissors", "Вырезать") { _ = controller.copy(cut: true) }
                    DocBarButton("doc.on.doc", "Скопировать") { _ = controller.copy() }
                    DocBarButton("doc.on.clipboard", "Вставить") { controller.paste() }
                }
            }
            DocBarGap()
            HStack(spacing: 2) {
                DocBarButton("bold", "Жирный", on: s.bold) { controller.toggleBold() }
                DocBarButton("italic", "Курсив", on: s.italic) { controller.toggleItalic() }
                if !compact {
                    DocColorButton(symbol: "paintbrush", title: "Заливка", none: "Без заливки", colors: DocPalette.fills, current: s.fill) { controller.setFill($0) }
                    DocColorButton(symbol: "character", title: "Цвет текста", none: "Обычный цвет", colors: DocPalette.inks, current: s.color) { controller.setColor($0) }
                }
            }
            if tight < 2 {
                DocBarGap()
                HStack(spacing: 2) {
                    DocBarButton("text.alignleft", "По левому краю", on: s.align == .left) { controller.setAlign(.left) }
                    DocBarButton("text.aligncenter", "По центру", on: s.align == .center) { controller.setAlign(.center) }
                    DocBarButton("text.alignright", "По правому краю", on: s.align == .right) { controller.setAlign(.right) }
                }
            }
            DocBarGap()
            formats(s)
            DocBarMenu(title: "Формула", help: "Вставить функцию в выбранную ячейку") { formulas }
            if tight < 2 { DocBarMenu(title: "Сортировка и фильтр", help: "Сортировка и фильтр по столбцу выбранной ячейки") { sorting } }
            DocBarMenu(title: "Структура", help: "Строки и столбцы, заголовок, закрепление строк, ширина столбцов, листы") {
                Menu("Строки и столбцы") { lines }
                Divider()
                structure
            }
            if compact {
                DocBarMenu(title: "Ещё", symbol: "ellipsis.circle", help: "Ещё: буфер обмена, заливка, цвет текста") {
                    Button("Вырезать") { _ = controller.copy(cut: true) }
                    Button("Скопировать") { _ = controller.copy() }
                    Button("Вставить") { controller.paste() }
                    Button("Очистить содержимое") { controller.clear() }
                    Divider()
                    if tight > 1 { sorting; Divider() }
                    colors("Заливка", none: "Без заливки", DocPalette.fills, s.fill) { controller.setFill($0) }
                    colors("Цвет текста", none: "Обычный цвет", DocPalette.inks, s.color) { controller.setColor($0) }
                }
            }
            Spacer(minLength: 0)
            DocBarButton("magnifyingglass", "Найти в таблице", on: controller.findShown) { controller.findShown ? controller.hideFind() : controller.showFind() }
        }
        .padding(.horizontal, 10)
    }

    // «Формат»: вид значения, знаки после запятой, начертание и выравнивание.
    private func formats(_ s: DocCellStyle) -> some View {
        DocBarMenu(title: "Формат", help: "Вид значения, знаки после запятой, курсив, выравнивание") {
            DocMenuCheck("Обычный", on: s.format == .general) { controller.setFormat(.general) }
            DocMenuCheck("Число", on: s.format == .number) { controller.setFormat(.number) }
            DocMenuCheck("Проценты", on: s.format == .percent) { controller.setFormat(.percent) }
            Divider()
            ForEach(["₽", "$", "€"], id: \.self) { sign in
                DocMenuCheck("Деньги, \(sign)", on: s.format == .money && s.currency == sign) { controller.setFormat(.money, currency: sign) }
            }
            Divider()
            DocMenuCheck("Дата", on: s.format == .date) { controller.setFormat(.date) }
            DocMenuCheck("Дата и время", on: s.format == .dateTime) { controller.setFormat(.dateTime) }
            Divider()
            DocMenuCheck("Галочка", on: s.format == .checkbox) { controller.setFormat(.checkbox) }
            DocMenuCheck("Текст", on: s.format == .text) { controller.setFormat(.text) }
            Divider()
            Button("Больше знаков после запятой") { controller.changeDecimals(1) }
            Button("Меньше знаков после запятой") { controller.changeDecimals(-1) }
            Divider()
            DocMenuCheck("Курсив", on: s.italic) { controller.toggleItalic() }
            DocMenuCheck("По левому краю", on: s.align == .left) { controller.setAlign(.left) }
            DocMenuCheck("По центру", on: s.align == .center) { controller.setAlign(.center) }
            DocMenuCheck("По правому краю", on: s.align == .right) { controller.setAlign(.right) }
            Divider()
            Button("Вернуть обычный вид") { controller.clear(style: true) }
            Button("Очистить содержимое") { controller.clear() }
        }
        .accessibilityValue(name(s.format))
    }
    private func name(_ f: DocCellStyle.Format) -> String {
        switch f {
        case .general: String(localized: "Обычный")
        case .number: String(localized: "Число")
        case .percent: String(localized: "Проценты")
        case .money: String(localized: "Деньги")
        case .date: String(localized: "Дата")
        case .dateTime: String(localized: "Дата и время")
        case .checkbox: String(localized: "Галочка")
        case .text: String(localized: "Текст")
        }
    }

    @ViewBuilder private var sorting: some View {
        Button("Сортировать по возрастанию") { controller.sort(column: DocGridMenu.sortColumn(controller), ascending: true) }
        Button("Сортировать по убыванию") { controller.sort(column: DocGridMenu.sortColumn(controller), ascending: false) }
        Divider()
        Button("Фильтр: только такие, как в выбранной ячейке") { controller.filterByActive() }.disabled(controller.selection.mode != .cells)
        Button("Показать все строки") { controller.clearFilter() }.disabled(controller.filter == nil)
    }

    @ViewBuilder private var lines: some View {
        let mode = controller.selection.mode
        if mode == .cells || mode == .rows {
            Button("Вставить строки выше") { controller.insertRows() }
            Button("Вставить строки ниже") { controller.insertRows(below: true) }
        }
        if mode == .cells || mode == .columns {
            Button("Вставить столбцы слева") { controller.insertColumns() }
            Button("Вставить столбцы справа") { controller.insertColumns(after: true) }
        }
        Divider()
        if mode == .cells || mode == .rows { Button("Удалить строки") { controller.deleteRows() } }
        if mode == .cells || mode == .columns { Button("Удалить столбцы") { controller.deleteColumns() } }
    }

    @ViewBuilder private var formulas: some View {
        Button("Сумма") { DocSheetToolbarActions.insert(.SUM, controller) }
        Button("Среднее") { DocSheetToolbarActions.insert(.AVERAGE, controller) }
        Button("Количество чисел") { DocSheetToolbarActions.insert(.COUNT, controller) }
        Button("Наименьшее") { DocSheetToolbarActions.insert(.MIN, controller) }
        Button("Наибольшее") { DocSheetToolbarActions.insert(.MAX, controller) }
        Button("Условие «если»") { DocSheetToolbarActions.insert(.IF, controller) }
        Divider()
        Button("Заполнить вниз") { controller.fillDown() }
        Button("Вставить только значения") { controller.paste(valuesOnly: true) }
    }

    @ViewBuilder private var structure: some View {
        let mode = controller.selection.mode, r = controller.selection.range
        DocMenuCheck("Первая строка — заголовок", on: controller.hasHeader) { controller.toggleHeader() }
        if mode != .columns, mode != .all, r.top > 0, r.top <= 50 { Button("Закрепить строки выше") { controller.freeze(above: r.top) } }
        if controller.sheet.frozenRows > 1 { Button("Открепить строки") { controller.freeze(above: 0) } }
        if mode == .cells || mode == .columns {
            Button("Ширина по содержимому") { controller.fitWidth(columns: DocSheetToolbarActions.fitColumns(controller)) }
        }
        Divider()
        Button("Новый лист") { controller.addSheet() }
        Button("Удалить лист") { controller.removeSheet(controller.index) }.disabled(controller.model.book.sheets.count < 2)
    }

    private func colors(_ title: LocalizedStringKey, none: LocalizedStringKey, _ list: [(String, String)], _ current: String?, _ pick: @escaping (String?) -> Void) -> some View {
        Menu(title) {
            ForEach(list, id: \.1) { name, hex in
                Button { pick(hex) } label: { if current == hex { Label(DocPalette.name(name), systemImage: "checkmark") } else { Text(verbatim: DocPalette.name(name)) } }
            }
            Divider()
            Button(none) { pick(nil) }
        }
    }
}

/// Действия строки инструментов, которых нет в управлении таблицей: они только набирают текст или выбирают столбцы.
@MainActor
enum DocSheetToolbarActions {
    /// Начало формулы в выбранной ячейке: «=СУММ(» — дальше человек указывает ячейки сам. Имя — на языке записи формул.
    static func text(_ f: Fn, _ locale: DocLocale) -> String {
        "=" + (locale.decimal == "," ? FNames.info[f]?.russian ?? f.rawValue : f.rawValue) + "("
    }
    static func insert(_ f: Fn, _ c: DocSheetController) {
        c.finishEdit()
        c.beginEdit(typing: true)
        c.editChanged(text(f, c.locale))
    }
    /// Столбцы выделения, в которых что-то есть (как в меню сетки).
    static func fitColumns(_ c: DocSheetController) -> [Int] {
        let r = c.selection.range
        return Array(r.left...min(r.right, max(r.left, c.used.columns - 1)))
    }
}

/// Короткий набор цветов: светлые заливки, под которыми читается текст, и тёмные чернила.
enum DocPalette {
    static let fills = [("Жёлтый", "FFF2A8"), ("Зелёный", "CDEFC4"), ("Голубой", "C9E4FF"), ("Розовый", "FFD3D9"), ("Оранжевый", "FFDDB5"), ("Сиреневый", "E3D6FF"), ("Серый", "E3E3E6")]
    static let inks = [("Красный", "D70015"), ("Оранжевый", "C93400"), ("Зелёный", "248A3D"), ("Синий", "0A6CDB"), ("Фиолетовый", "8944AB"), ("Коричневый", "7F6545"), ("Серый", "7C7C80")]
    /// Название цвета на языке программы.
    static func name(_ key: String) -> String {
        switch key {
        case "Жёлтый": String(localized: "Жёлтый")
        case "Зелёный": String(localized: "Зелёный")
        case "Голубой": String(localized: "Голубой")
        case "Розовый": String(localized: "Розовый")
        case "Оранжевый": String(localized: "Оранжевый")
        case "Сиреневый": String(localized: "Сиреневый")
        case "Красный": String(localized: "Красный")
        case "Синий": String(localized: "Синий")
        case "Фиолетовый": String(localized: "Фиолетовый")
        case "Коричневый": String(localized: "Коричневый")
        default: String(localized: "Серый")
        }
    }
}

private struct DocColorButton: View {
    let symbol: String
    let title: LocalizedStringKey
    let none: LocalizedStringKey
    let colors: [(String, String)]
    let current: String?
    let pick: (String?) -> Void
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            DocBarGlyph(symbol: symbol).overlay(alignment: .bottom) {
                Capsule().fill(swatch(current) ?? Color.secondary.opacity(0.35)).frame(width: 14, height: 3)
            }
        }
        .buttonStyle(.hitBorderless).help(title).accessibilityLabel(title)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(colors, id: \.1) { name, hex in
                        Button { open = false; pick(hex) } label: {
                            Circle().fill(swatch(hex) ?? .clear).frame(width: 20, height: 20)
                                .overlay(Circle().strokeBorder(current == hex ? Color.accentColor : Color.primary.opacity(0.2), lineWidth: current == hex ? 2 : 1))
                        }
                        .buttonStyle(.hitPlain).help(DocPalette.name(name)).accessibilityLabel(DocPalette.name(name))
                    }
                }
                Button(none) { open = false; pick(nil) }
            }
            .padding(12)
        }
    }
    private func swatch(_ hex: String?) -> Color? { hex.flatMap { DocGridPaint.color($0) }.map { Color(nsColor: $0) } }
}

// MARK: Строка формулы

private struct DocFormulaField: NSViewRepresentable {
    @ObservedObject var controller: DocSheetController

    func makeCoordinator() -> Coordinator { Coordinator(controller) }
    func makeNSView(context: Context) -> NSTextField {
        // Надпись, которую можно править: без рамки и подложки, как строка формулы в Numbers.
        let f = NSTextField(labelWithString: "")
        f.isEditable = true
        f.isSelectable = true
        f.focusRingType = .none
        f.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        f.lineBreakMode = .byTruncatingTail
        f.cell?.isScrollable = true
        f.cell?.usesSingleLineMode = true
        f.placeholderString = String(localized: "Значение или формула, например =A1+B1")
        f.delegate = context.coordinator
        f.setAccessibilityLabel(String(localized: "Содержимое ячейки"))
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return f
    }
    func updateNSView(_ f: NSTextField, context: Context) {
        let t = controller.barText
        if f.stringValue != t {
            f.stringValue = t
            f.currentEditor()?.selectedRange = NSRange(location: (t as NSString).length, length: 0)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let controller: DocSheetController
        init(_ c: DocSheetController) { controller = c }
        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            if controller.editText == nil { controller.beginEdit(inBar: true) }
            // Живую ячейку руками не правят: набранное не берётся, внизу — почему.
            guard controller.editText != nil else { f.stringValue = controller.barText; return }
            controller.editChanged(f.stringValue)
        }
        func controlTextDidEndEditing(_ n: Notification) { controller.finishEdit() }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
            guard DocEditKeys.handle(s, controller, arrows: false) else { return false }
            controller.view?.takeFocus()
            return true
        }
    }
}

// MARK: Поиск

private struct DocFindBar: View {
    @ObservedObject var controller: DocSheetController
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Найти на этом листе", text: Binding { controller.findText } set: { controller.find($0) })
                .textFieldStyle(.plain).focused($focused)
                .onSubmit { controller.findNext(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1); focused = true }
                .onExitCommand { controller.hideFind() }
            if !controller.findText.isEmpty {
                Text(controller.hits.isEmpty ? String(localized: "Не найдено") : String(localized: "\(String(controller.hit + 1)) из \(String(controller.hits.count))"))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Button { controller.findNext(-1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.hitBorderless).help("Найти ранее").accessibilityLabel("Найти ранее").disabled(controller.hits.isEmpty)
            Button { controller.findNext() } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.hitBorderless).help("Найти далее").accessibilityLabel("Найти далее").disabled(controller.hits.isEmpty)
            Button { controller.hideFind() } label: { Image(systemName: "xmark") }
                .buttonStyle(.hitBorderless).help("Закрыть поиск").accessibilityLabel("Закрыть поиск")
        }
        .padding(.horizontal, 12).frame(height: 30)
        .onAppear { focused = true }
    }
}

// MARK: Листы и итоги

private struct DocSheetFooter: View {
    @ObservedObject var controller: DocSheetController
    @State private var renaming: Int?
    @State private var name = ""
    @FocusState private var nameFocused: Bool
    /// Счёт идёт дольше 0,3 с. Большая книга считается в стороне на каждый ввод — без задержки подпись мелькала бы.
    @State private var slowCalculation = false

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(Array(controller.model.book.sheets.map { DocSheetWords.shown($0.name) }.enumerated()), id: \.offset) { i, title in
                    Button { controller.show(sheet: i); controller.view?.takeFocus() } label: {
                        if i == controller.index { Label { Text(verbatim: title) } icon: { Image(systemName: "checkmark") } } else { Text(verbatim: title) }
                    }
                }
            } label: { Image(systemName: "list.bullet") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: DocBar.cell.width, height: DocBar.cell.height)
                .help("Все листы").accessibilityLabel("Все листы")
            DocBarButton("plus", "Новый лист") { controller.addSheet() }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(controller.model.book.sheets.map(\.name).enumerated()), id: \.offset) { i, title in tab(i, title) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Фильтр — о листе, а не об итогах выделенного: стоит отдельно, сразу за листами (U9).
            if let f = controller.filterWords {
                Label { Text(verbatim: f) } icon: { Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(Color.accentColor) }
                    .font(.caption).foregroundStyle(.primary).lineLimit(1).layoutPriority(2).help("Показаны не все строки: включён фильтр")
                DocBarGap()
            }
            if slowCalculation {
                Text("Считаю формулы…").font(.caption).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            }
            DocRowProfileButton(controller: controller).layoutPriority(1)
            if let n = controller.notice ?? controller.remark {
                Text(n).font(.caption).foregroundStyle(.orange).lineLimit(1).help(n).layoutPriority(1)
            } else if controller.summary.filled > 1 {
                Text(summary).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).layoutPriority(1).textSelection(.enabled)
                if controller.summaryValues != nil {
                    Menu {
                        Button("Копировать сумму") { controller.copySummary(.sum) }
                        Button("Копировать среднее") { controller.copySummary(.average) }
                    } label: { Image(systemName: "doc.on.doc") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(controller.calculating)
                    .accessibilityLabel("Копировать итог").help("Копировать итог")
                }
            }
        }
        .padding(.horizontal, 10).frame(height: DocBar.tabs)
        .task(id: controller.calculating) {
            guard controller.calculating else { slowCalculation = false; return }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { slowCalculation = true }
        }
    }

    @ViewBuilder private func tab(_ i: Int, _ title: String) -> some View {
        let on = i == controller.index
        if renaming == i {
            TextField("Название листа", text: $name)
                .textFieldStyle(.plain).font(.system(size: 12)).frame(width: 120).focused($nameFocused)
                .padding(.horizontal, 8)
                .onSubmit { finish(i) }
                .onExitCommand { renaming = nil; controller.view?.takeFocus() }
                .onChange(of: nameFocused) { _, now in if !now, renaming == i { finish(i) } }
        } else {
            Button { controller.show(sheet: i); controller.view?.takeFocus() } label: {
                Text(verbatim: DocSheetWords.shown(title)).font(.system(size: 12, weight: on ? .semibold : .regular)).lineLimit(1)
                    .padding(.horizontal, 10).frame(minWidth: 32, minHeight: 22)
                    .background(on ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.hitPlain)
            .accessibilityLabel("Лист «\(DocSheetWords.shown(title))»").accessibilityAddTraits(on ? .isSelected : [])
            .simultaneousGesture(TapGesture(count: 2).onEnded { rename(i, title) })
            .contextMenu {
                Button("Переименовать") { rename(i, title) }
                Button("Удалить лист") { controller.removeSheet(i) }.disabled(controller.model.book.sheets.count < 2)
            }
        }
    }
    private func rename(_ i: Int, _ title: String) {
        controller.show(sheet: i)
        name = title
        renaming = i
        DispatchQueue.main.async { nameFocused = true }
    }
    private func finish(_ i: Int) {
        renaming = nil
        controller.renameSheet(i, name)
        controller.view?.takeFocus()
    }

    private var summary: String {
        let count = String(localized: "Количество: \(String(controller.summary.filled))")
        guard let values = controller.summaryValues else { return count }
        return String(localized: "Сумма: \(values.sum)") + "   " + String(localized: "Среднее: \(values.average)") + "   " + count
    }
}

/// Слова о листах на экране.
enum DocSheetWords {
    /// Лист, названный одним числом («1» у новой книги и у .csv), на экране зовётся «Лист 1»; в книге и формулах имя прежнее.
    static func shown(_ name: String) -> String {
        guard let n = Int(name), n > 0, String(n) == name else { return name }
        return String(localized: "Лист \(String(n))")
    }
}

extension DocSheetController {
    /// В буфер уходит ровно то число, которое показано, с теми же округлением, валютой и языком.
    var summaryValues: (sum: String, average: String)? {
        let s = summary, style = activeStyle
        guard s.numbers > 0, style.format != .date, style.format != .dateTime else { return nil }
        func show(_ n: Double, _ digits: Double) -> String {
            var c = DocCell(value: .number((n * digits).rounded() / digits))
            c.style.format = style.format == .money || style.format == .percent ? style.format : .number
            c.style.currency = style.currency
            return DocShow.text(c, locale)
        }
        let share = style.format == .percent ? 1e4 : 100.0
        return (show(s.sum, 1e6), show(s.sum / Double(s.numbers), share))
    }

    enum SummaryPart { case sum, average }

    func copySummary(_ part: SummaryPart) {
        guard !calculating, let values = summaryValues else { return }
        pasteboard.clearContents()
        pasteboard.setString(part == .sum ? values.sum : values.average, forType: .string)
    }
}
