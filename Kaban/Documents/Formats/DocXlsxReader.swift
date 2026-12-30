import Foundation

/// Книга Excel (.xlsx) → `DocBook`: все листы, значения, формулы с их итогами, вид ячеек. Чего модель не хранит —
/// словами в потери. Импорт профилей читает таблицы по-своему (`XlsxReader`): ему нужен один лист и только текст.
enum DocXlsxReader {
    static func read(_ data: Data, limits: XlsxLimits) throws -> (book: DocBook, loss: DocLoss) {
        let zip = try DocSheetFormats.archive(data, limits: limits)
        guard zip.has("xl/workbook.xml") else { throw DocFileError.unsupported }
        let relations = Relations()
        if let d = try zip.read("xl/_rels/workbook.xml.rels") { try DocXml.parse(d, relations) }
        let info = Workbook()
        if let d = try zip.read("xl/workbook.xml") { try DocXml.parse(d, info) }

        let theme = DocXlsxTheme()
        if let d = try zip.read(relations.path("theme") ?? "xl/theme/theme1.xml") { try DocXml.parse(d, theme) }
        let styles = DocXlsxStyles(theme: theme)
        if let d = try zip.read(relations.path("styles") ?? "xl/styles.xml") { try DocXml.parse(d, styles) }
        let strings = Strings(limits: limits)
        if let d = try zip.read(relations.path("sharedStrings") ?? "xl/sharedStrings.xml") { try DocXml.parse(d, strings) }

        var loss = DocLossList()
        var budget = DocBudget(limits)
        var book = DocBook(sheets: [])
        var parts: [(name: String, path: String, index: Int)] = []
        for (i, s) in info.sheets.enumerated() {
            // Лист объявлен, а связи с его частью нет: открываем остальное и говорим об этом словами.
            guard let r = relations.all[s.relation], !r.external else { loss.add(String(localized: "листы, которых нет в файле: пропущены")); continue }
            guard r.kind == "worksheet" || r.kind.isEmpty else { loss.add(DocLossList.charts, if: r.kind == "chartsheet"); continue }
            guard zip.has(r.path) else { throw DocFileError.damaged }
            loss.add(DocLossList.hiddenSheets, if: s.hidden)
            parts.append((s.name, r.path, i))
        }
        for p in parts {
            guard let d = try zip.read(p.path) else { throw DocFileError.damaged }
            let names = info.names.filter { $0.sheet == nil || $0.sheet == p.index }
                .reduce(into: [String: String]()) { if $1.sheet != nil || $0[$1.name] == nil { $0[$1.name] = $1.text } }
            let h = Sheet(name: p.name.isEmpty ? "\(book.sheets.count + 1)" : p.name, strings: strings, styles: styles, names: DocXlsxFormula.Names(names),
                          shift: info.from1904 ? 1462 : 0, budget: budget, loss: loss)
            try DocXml.parse(d, h)
            h.finish()
            budget = h.budget
            loss = h.loss
            book.sheets.append(h.sheet)
        }
        guard !book.sheets.isEmpty else { throw DocFileError.damaged }
        // Сдвигаются только ячейки с видом даты: число без такого вида остаётся как в файле, и формула, где оно
        // встречается с датой, даст другой итог, чем в Excel.
        loss.add(String(localized: "отсчёт дат от 1904 года: даты пересчитаны, числа без вида даты остались как в файле"), if: info.from1904)

        func any(_ prefix: String) -> Bool { zip.entries.keys.contains { $0.hasPrefix(prefix) } }
        loss.add(DocLossList.charts, if: any("xl/charts/"))
        loss.add(String(localized: "сводные таблицы: остались их значения"), if: any("xl/pivottables/"))
        // Google кладёт пустой рисунок к каждому листу: считаются только те, где что-то закреплено.
        let drawn = try zip.entries.keys.contains {
            guard $0.hasPrefix("xl/drawings/drawing"), !any("xl/charts/"), let d = try zip.read($0) else { return false }
            return d.range(of: Data("Anchor".utf8)) != nil
        }
        loss.add(DocLossList.pictures, if: drawn || any("xl/media/"))
        loss.add(DocLossList.macros, if: any("xl/vbaproject.bin") || any("xl/macrosheets/"))
        loss.add(DocLossList.notes, if: any("xl/comments") || any("xl/threadedcomments"))
        loss.add(String(localized: "оформление «умных» таблиц"), if: any("xl/tables/"))
        return (book, loss.loss)
    }

    /// Связи книги: номер → путь, вид («worksheet») и «ведёт наружу».
    private final class Relations: DocXml.Handler {
        var all: [String: (path: String, kind: String, external: Bool)] = [:]

        override func open(_ name: String, _ a: DocXml.Attributes) {
            guard name == "Relationship", let id = a["Id"], let target = a["Target"] else { return }
            let kind = (a["Type"] ?? "").split(separator: "/").last.map(String.init) ?? ""
            all[id] = (XlsxReader.normalize(target), kind, a["TargetMode"] == "External")
        }
        func path(_ kind: String) -> String? { all.values.first { $0.kind == kind && !$0.external }?.path }
    }

    private final class Workbook: DocXml.Handler {
        var sheets: [(name: String, relation: String, hidden: Bool)] = []
        var names: [(name: String, sheet: Int?, text: String)] = []
        var from1904 = false

        override func open(_ name: String, _ a: DocXml.Attributes) {
            switch name {
            case "sheet": sheets.append((a["name"] ?? "", a["id"] ?? "", ["hidden", "veryHidden"].contains(a["state"] ?? "")))
            case "workbookPr": from1904 = a.flag("date1904")
            case "definedName":
                names.append(((a["name"] ?? "").lowercased(), a.int("localSheetId"), ""))
                wantsText = true
            default: break
            }
        }
        override func close(_ name: String) { if name == "definedName" { wantsText = false } }
        override func text(_ s: String) { if let k = names.indices.last { names[k].text += s } }
    }

    /// Общие строки: склейка кусков `<t>`; фонетические подсказки `<rPh>` пропускаются.
    final class Strings: DocXml.Handler {
        private(set) var all: [(text: String, rich: Bool)] = []
        private let limits: XlsxLimits
        private var current = "", rich = false, phonetic = 0

        init(limits: XlsxLimits) { self.limits = limits }

        override func open(_ name: String, _ a: DocXml.Attributes) {
            switch name {
            case "si": current = ""; rich = false
            case "rPr": rich = true
            case "rPh": phonetic += 1
            case "t": wantsText = phonetic == 0
            default: break
            }
        }
        override func close(_ name: String) throws {
            switch name {
            case "si":
                guard all.count < limits.sharedStrings else { throw DocFileError.tooBig }
                all.append((XlsxReader.unescape(current), rich))
            case "rPh": phonetic -= 1
            case "t": wantsText = false
            default: break
            }
        }
        override func text(_ s: String) throws {
            current += s
            if current.utf8.count > limits.cellBytes { throw DocFileError.tooBig }
        }
    }

    private final class Sheet: DocXml.Handler {
        var sheet: DocSheet
        var budget: DocBudget
        var loss: DocLossList
        private let strings: Strings, styles: DocXlsxStyles, names: DocXlsxFormula.Names, shift: Double
        private var columns: [(first: Int, last: Int, width: Double)] = []
        /// Сколько столбцов уже покрыто описаниями ширины. В настоящем файле отрезки не пересекаются — не больше одного
        /// листа; тысячи описаний «на весь лист» заняли бы процессор на минуты.
        private var columnWork = 0
        static let maxColumnWork = 2 * DocXlsxFormula.maxColumn
        private var shared: [Int: (tokens: [DocXlsxFormula.Token], at: CellRef)] = [:]
        private var row = -1, column = -1, rowsWithData = 0, rowCounted = false
        private var look = DocXlsxStyles.Look()
        private var inCell = false, inInline = false, phonetic = 0, skipped = 0
        private var type = "n", value = "", inline = "", formula = ""
        private var hasFormula = false, formulaKind = "", formulaIndex: Int?
        /// В ячейке был сохранённый итог (`<v>`), пусть и пустой.
        private var sawValue = false
        private var target = Target.value
        private enum Target { case value, inline, formula }

        init(name: String, strings: Strings, styles: DocXlsxStyles, names: DocXlsxFormula.Names, shift: Double, budget: DocBudget, loss: DocLossList) {
            sheet = DocSheet(name: name)
            self.strings = strings; self.styles = styles; self.names = names; self.shift = shift; self.budget = budget; self.loss = loss
        }

        override func open(_ name: String, _ a: DocXml.Attributes) throws {
            if skipped > 0 { if name == "extLst" { skipped += 1 }; return }
            switch name {
            case "c":
                column += 1
                if let r = a["r"] {
                    guard let ref = Self.address(r) else { throw DocFileError.damaged }
                    column = ref.column
                    if ref.row != row { row = ref.row; rowCounted = false }
                }
                guard row >= 0, row < DocXlsxFormula.maxRow, column < DocXlsxFormula.maxColumn else { throw DocFileError.damaged }
                look = a.int("s").map(styles.look) ?? styles.look(0)
                type = a["t"] ?? "n"
                value = ""; inline = ""; formula = ""
                hasFormula = false; formulaKind = ""; formulaIndex = nil; sawValue = false
                inCell = true
            case "v" where inCell: target = .value; wantsText = true; sawValue = true
            case "f" where inCell:
                hasFormula = true
                formulaKind = a["t"] ?? ""; formulaIndex = a.int("si")
                target = .formula; wantsText = true
            case "is" where inCell: inInline = true
            case "rPh": phonetic += 1
            case "rPr" where inInline: loss.add(DocLossList.richText)
            case "t" where inInline && phonetic == 0: target = .inline; wantsText = true
            case "row":
                // Номер строки из файла — только в пределах листа: иначе арифметика с ним переполняется.
                if let r = a.int("r") {
                    guard 1...DocXlsxFormula.maxRow ~= r else { throw DocFileError.damaged }
                    row = r - 1
                } else {
                    guard row < DocXlsxFormula.maxRow else { throw DocFileError.damaged }
                    row += 1
                }
                column = -1; rowCounted = false
                loss.add(DocLossList.hiddenRows, if: a.flag("hidden"))
                loss.add(String(localized: "высота строк"), if: a.flag("customHeight"))
            case "col":
                guard let first = a.int("min"), let last = a.int("max"), first >= 1, last >= first else { return }
                if a.flag("hidden") { return loss.add(DocLossList.hiddenRows) }
                guard let w = a["width"].flatMap(Double.init), w.isFinite, w > 0, w <= 255, first <= DocXlsxFormula.maxColumn else { return }
                let span = min(last, DocXlsxFormula.maxColumn) - first + 1
                guard columnWork + span <= Self.maxColumnWork else { return loss.add(String(localized: "ширина части столбцов")) }
                columnWork += span
                columns.append((first - 1, last - 1, w * DocXlsxReader.pointsPerChar))
            case "pane":
                guard a["state"] == "frozen" || a["state"] == "frozenSplit" else { return }
                if let y = a["ySplit"].flatMap(Double.init), y >= 1, y < 1000 { sheet.frozenRows = Int(y) }
                loss.add(DocLossList.frozenColumns, if: (a["xSplit"].flatMap(Double.init) ?? 0) > 0)
            case "mergeCell": loss.add(DocLossList.merged)
            case "conditionalFormatting": loss.add(DocLossList.conditional)
            case "dataValidation": loss.add(DocLossList.validation)
            case "hyperlink": loss.add(DocLossList.links)
            case "autoFilter": loss.add(String(localized: "фильтр по столбцам"))
            case "sheetProtection": loss.add(String(localized: "защита листа"))
            case "extLst": skipped = 1
            default: break
            }
        }

        override func close(_ name: String) throws {
            if skipped > 0 { if name == "extLst" { skipped -= 1 }; return }
            switch name {
            case "v", "f", "t": wantsText = false
            case "is": inInline = false
            case "rPh": phonetic -= 1
            case "c": inCell = false; try put()
            default: break
            }
        }

        override func text(_ s: String) throws {
            switch target {
            case .value: value = value.isEmpty ? s : value + s
            case .inline: inline += s
            case .formula: formula = formula.isEmpty ? s : formula + s
            }
            if value.utf8.count + inline.utf8.count + formula.utf8.count > budget.limits.cellBytes { throw DocFileError.tooBig }
        }

        private func put() throws {
            let ref = CellRef(row, column)
            var cell = DocCell(formula: nil, value: result(), style: look.style)
            if hasFormula {
                cell.formula = keep(ref)
                // Формулу оставить нельзя, а итога в файле нет. Пустая ячейка стала бы нулём для всех, кто на неё
                // ссылается, и их сохранённые итоги молча сменились бы при первом пересчёте.
                let dropped = !formula.isEmpty || !(formulaKind.isEmpty || formulaKind == "normal")
                if cell.formula == nil, dropped, !sawValue, cell.value == .empty {
                    cell.value = .error(FErr.na.rawValue)
                    loss.add(String(localized: "формулы без сохранённого итога: на их месте ошибка #N/A"))
                }
            }
            if cell.isBlank { return }
            if cell.value == .empty, cell.formula == nil {
                if budget.takeBlank() { sheet.cells[ref] = cell }
                return
            }
            loss.add(String(localized: "рамки ячеек"), if: look.hasBorder)
            loss.add(String(localized: "шрифты, размер и подчёркивание текста"), if: look.hasFont)
            loss.add(String(localized: "слишком длинные числовые форматы: показан обычный вид"), if: look.lostFormat)
            if !rowCounted {
                rowCounted = true
                rowsWithData += 1
                guard rowsWithData <= budget.limits.rows else { throw DocFileError.tooBig }
            }
            try budget.take(cell)
            sheet.cells[ref] = cell
        }

        private func result() -> DocValue {
            switch type {
            case "s":
                guard let i = Int(value), strings.all.indices.contains(i) else {
                    // Номер строки есть, а самой строки в словаре файла нет — это потеря, а не пустая ячейка.
                    loss.add(String(localized: "текст части ячеек: в файле его нет, ячейки пустые"), if: !value.isEmpty)
                    return .empty
                }
                let s = strings.all[i]
                if s.rich { loss.add(DocLossList.richText) }
                // Пустая общая строка — это пустой текст (так его записал апостроф), а не пустая ячейка: СЧЁТЗ считает её.
                return .text(s.text)
            case "inlineStr": return Self.words(inline)
            case "str": return Self.words(value)
            case "b": return value.isEmpty ? .empty : .bool(value == "1" || value == "true")
            case "e": return value.isEmpty ? .empty : .error(value)
            case "d":
                guard let d = DocNumberFormat.iso(value) else { return Self.words(value) }
                if look.style.format != .date, look.style.format != .dateTime { look.style.format = d.time ? .dateTime : .date; look.style.pattern = nil }
                return .number(d.serial)
            default:
                if value.isEmpty { return Self.words(inline) }
                // Почти всегда число записано без пробелов по краям: обрезка через Foundation на миллионе ячеек — заметная доля чтения.
                let u = value.utf8, tight = u.first.map { $0 > 32 && $0 < 128 } == true && u.last.map { $0 > 32 && $0 < 128 } == true
                guard let d = DocNumberFormat.decimal(tight ? value : value.trimmingCharacters(in: .whitespacesAndNewlines)) else { return Self.words(value) }
                return .number(look.isDay ? d + shift : d)
            }
        }

        private static func words(_ s: String) -> DocValue { s.isEmpty ? .empty : .text(XlsxReader.unescape(s)) }

        /// Запись формулы, которую можно хранить; nil — остаётся один итог, причина уходит в потери.
        private func keep(_ ref: CellRef) -> String? {
            var tokens: [DocXlsxFormula.Token]
            switch formulaKind {
            case "", "normal":
                guard !formula.isEmpty else { return nil }
                tokens = DocXlsxFormula.tokens(formula)
            case "shared":
                if !formula.isEmpty {
                    tokens = DocXlsxFormula.tokens(formula)
                    if let i = formulaIndex { shared[i] = (tokens, ref) }
                } else if let s = formulaIndex.flatMap({ shared[$0] }),
                          let t = DocXlsxFormula.shift(s.tokens, rows: ref.row - s.at.row, columns: ref.column - s.at.column) {
                    tokens = t
                } else {
                    loss.add(String(localized: "часть общих формул: остались их итоги"))
                    return nil
                }
            default:
                loss.add(String(localized: "формулы массива: остались их итоги"))
                return nil
            }
            let r = DocXlsxFormula.adopt(tokens, names: names)
            switch r.problem {
            case nil: return DocXlsxFormula.text(r.tokens)
            case .otherFile: loss.add(String(localized: "формулы со ссылками на другие файлы: остались их итоги"))
            case .table: loss.add(String(localized: "формулы «умных» таблиц: остались их итоги"))
            case .google: loss.add(String(localized: "формулы, которые есть только в таблицах Google: остались их итоги"))
            case .name: loss.add(String(localized: "формулы с именованными значениями: остались их итоги"))
            }
            return nil
        }

        /// Ширины приходят отрезками, иногда на все 16 384 столбца: длинный хвост правее занятой части не нужен.
        func finish() {
            let used = sheet.used.columns
            for c in columns where c.first < DocXlsxFormula.maxColumn {
                let last = c.last - c.first < 100 ? c.last : min(c.last, used - 1)
                if last >= c.first { for i in c.first...min(last, DocXlsxFormula.maxColumn - 1) { sheet.widths[i] = c.width } }
            }
        }

        private static func address(_ s: String) -> CellRef? {
            var column = 0, row = 0
            for c in s.utf8 {
                switch c {
                case 65...90 where row == 0: column = column * 26 + Int(c) - 64
                case 97...122 where row == 0: column = column * 26 + Int(c) - 96
                case 48...57: row = row * 10 + Int(c) - 48
                default: return nil
                }
                if column > DocXlsxFormula.maxColumn || row > DocXlsxFormula.maxRow { return nil }
            }
            return column > 0 && row > 0 ? CellRef(row - 1, column - 1) : nil
        }
    }

    /// Ширина в файле — в «знаках» обычного шрифта Excel, это 7 точек экрана вместе с полями.
    static let pointsPerChar = 7.0
}
