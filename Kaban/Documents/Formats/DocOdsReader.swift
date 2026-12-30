import Foundation

/// Таблица OpenDocument (.ods: LibreOffice, OpenOffice, выгрузка Google) → `DocBook`. Только чтение; формулы не берутся —
/// остаются их итоги. Пустые строки и столбцы там записаны повтором («ещё миллион таких же»), места они не занимают.
enum DocOdsReader {
    static func read(_ data: Data, limits: XlsxLimits) throws -> (book: DocBook, loss: DocLoss) {
        let zip = try DocSheetFormats.archive(data, limits: limits)
        guard let content = try zip.read("content.xml") else { throw DocFileError.unsupported }
        if let m = try zip.read("META-INF/manifest.xml"), m.range(of: Data("encryption-data".utf8)) != nil { throw DocFileError.locked }
        let looks = Looks()
        if let d = try zip.read("styles.xml") { try DocXml.parse(d, looks) }
        let frozen = Settings()
        if let d = try zip.read("settings.xml") { try DocXml.parse(d, frozen) }
        let h = Content(looks: looks, limits: limits)
        try DocXml.parse(content, h)
        guard h.isSpreadsheet, !h.sheets.isEmpty else { throw DocFileError.unsupported }
        var loss = h.loss
        for i in h.sheets.indices {
            guard let f = frozen.tables[h.sheets[i].name] else { continue }
            if (1..<1000).contains(f.rows) { h.sheets[i].frozenRows = f.rows }
            loss.add(DocLossList.frozenColumns, if: f.columns > 0)
        }
        loss.add(DocLossList.macros, if: zip.entries.keys.contains { $0.hasPrefix("basic/") || $0.hasPrefix("scripts/") })
        return (DocBook(sheets: h.sheets), loss.loss)
    }

    // MARK: Виды

    /// Стили по именам: и общие (`styles.xml`), и собственные файла (`content.xml`).
    private class Looks: DocXml.Handler {
        struct Look {
            var style = DocCellStyle.plain
            var data: String?
            var parent: String?
            var hasBorder = false, hasFont = false, hidden = false
            var width: Double?
            var hasBold = false, hasItalic = false
        }
        var looks: [String: Look] = [:]
        private var formats: [String: DocNumberFormat.Kind] = [:]
        private var patterns: [String: String] = [:]
        private var current: String?
        private var format: (name: String, kind: DocNumberFormat.Kind, code: String)?
        private var resolved: [String: Look] = [:]

        static func key(_ family: String, _ name: String) -> String { family + "\n" + name }

        /// Элемент — часть описания стилей.
        func style(_ name: String, _ a: DocXml.Attributes) {
            switch name {
            case "style":
                guard let n = a["name"], let family = a["family"] else { return }
                let k = Self.key(family, n)
                current = k
                looks[k] = Look(data: a["data-style-name"], parent: a["parent-style-name"].map { Self.key(family, $0) })
            case "text-properties":
                guard let k = current else { return }
                if let w = a["font-weight"] { looks[k]?.style.bold = w == "bold" || (Int(w) ?? 0) >= 600; looks[k]?.hasBold = true }
                if let s = a["font-style"] { looks[k]?.style.italic = s != "normal"; looks[k]?.hasItalic = true }
                looks[k]?.style.color = a["color"].flatMap(DocColor.hex)
                if a["font-size"] != nil || a["font-name"] != nil || (a["text-underline-style"] ?? "none") != "none" { looks[k]?.hasFont = true }
            case "table-cell-properties":
                guard let k = current else { return }
                looks[k]?.style.fill = a["background-color"].flatMap(DocColor.hex)
                for b in ["border", "border-top", "border-bottom", "border-left", "border-right"] where (a[b] ?? "none") != "none" { looks[k]?.hasBorder = true }
            case "paragraph-properties":
                guard let k = current else { return }
                switch a["text-align"] {
                case "start", "left": looks[k]?.style.align = .left
                case "center": looks[k]?.style.align = .center
                case "end", "right": looks[k]?.style.align = .right
                default: break
                }
            case "table-column-properties": if let k = current { looks[k]?.width = a["column-width"].flatMap(Self.points) }
            case "table-properties": if let k = current { looks[k]?.hidden = a["display"] == "false" }
            case "number-style", "scientific-number", "fraction": if name == "number-style" { begin(a, .number) }
            case "percentage-style": begin(a, .percent)
            case "currency-style": begin(a, .money)
            case "date-style": begin(a, .date)
            case "time-style": begin(a, .dateTime)
            case "text-style": begin(a, .text)
            case "number": if format != nil { format?.kind.decimals = a.int("decimal-places").map { min(max($0, 0), 10) } }
            case "currency-symbol": wantsText = format != nil
            case "hours", "minutes", "seconds":
                guard let f = format else { return }
                if f.kind.format == .date { format?.kind.format = .dateTime }
                format?.code += (f.code.isEmpty ? "" : ":") + (name == "hours" ? "h" : name == "minutes" ? "mm" : "ss")
            default: break
            }
        }

        private func begin(_ a: DocXml.Attributes, _ f: DocCellStyle.Format) {
            guard let n = a["name"] else { return }
            format = (n, DocNumberFormat.Kind(format: f), "")
        }

        func endStyle(_ name: String) {
            switch name {
            case "style": current = nil
            case "currency-symbol": wantsText = false
            case "number-style", "percentage-style", "currency-style", "date-style", "time-style", "text-style":
                guard var f = format else { return }
                // «Обычный» вид чисел — тоже number-style, но без заданного числа знаков.
                if f.kind.format == .number, f.kind.decimals == nil { f.kind.format = .general }
                formats[f.name] = f.kind
                // Время суток без даты: другого способа сказать «показывать только часы» у модели нет.
                if name == "time-style", !f.code.isEmpty { patterns[f.name] = f.code }
                format = nil
            default: break
            }
        }

        func symbol(_ s: String) {
            guard var f = format else { return }
            f.kind.currency = (f.kind.currency ?? "") + s
            format = f
        }

        override func open(_ name: String, _ a: DocXml.Attributes) throws { style(name, a) }
        override func close(_ name: String) throws { endStyle(name) }
        override func text(_ s: String) throws { symbol(s) }

        /// Стиль вместе с тем, что он берёт у родителей.
        func look(_ family: String, _ name: String?) -> Look {
            guard let name else { return Look() }
            let k = Self.key(family, name)
            if let r = resolved[k] { return r }
            var out = looks[k] ?? Look()
            var next = out.parent, depth = 0
            while let p = next, let up = looks[p], depth < 20 {
                if !out.hasBold { out.style.bold = up.style.bold; out.hasBold = up.hasBold }
                if !out.hasItalic { out.style.italic = up.style.italic; out.hasItalic = up.hasItalic }
                out.style.color = out.style.color ?? up.style.color
                out.style.fill = out.style.fill ?? up.style.fill
                if out.style.align == .natural { out.style.align = up.style.align }
                out.data = out.data ?? up.data
                out.hasBorder = out.hasBorder || up.hasBorder
                next = up.parent; depth += 1
            }
            if let d = out.data, let f = formats[d] {
                out.style.format = f.format; out.style.decimals = f.decimals; out.style.currency = f.currency
                out.style.pattern = patterns[d]
            }
            DocColor.settle(&out.style)
            resolved[k] = out
            return out
        }

        /// «2.26cm», «0.8898in» → точки экрана (96 на дюйм).
        private static func points(_ s: String) -> Double? {
            let unit = s.suffix(2)
            guard let v = Double(s.dropLast(2)), v > 0, v.isFinite else { return nil }
            let perUnit: Double? = switch unit { case "cm": 96 / 2.54; case "mm": 96 / 25.4; case "in": 96; case "pt": 96 / 72; case "px": 1; default: nil }
            return perUnit.map { v * $0 }
        }
    }

    /// `settings.xml`: сколько строк и столбцов закреплено на каждом листе.
    private final class Settings: DocXml.Handler {
        var tables: [String: (rows: Int, columns: Int)] = [:]
        private var path: [String] = []
        private var item = "", value = "", frozenRows = false, frozenColumns = false, rows = 0, columns = 0

        override func open(_ name: String, _ a: DocXml.Attributes) {
            if name == "config-item-map-entry" { path.append(a["name"] ?? ""); frozenRows = false; frozenColumns = false; rows = 0; columns = 0 }
            if name == "config-item" { item = a["name"] ?? ""; value = ""; wantsText = true }
        }
        override func text(_ s: String) { value += s }
        override func close(_ name: String) {
            if name == "config-item" {
                wantsText = false
                switch item {
                case "VerticalSplitMode": frozenRows = value == "2"
                case "HorizontalSplitMode": frozenColumns = value == "2"
                case "VerticalSplitPosition": rows = Int(value) ?? 0
                case "HorizontalSplitPosition": columns = Int(value) ?? 0
                default: break
                }
            }
            if name == "config-item-map-entry", let table = path.popLast(), !table.isEmpty {
                tables[table] = (frozenRows ? rows : 0, frozenColumns ? columns : 0)
            }
        }
    }

    // MARK: Листы

    private final class Content: DocXml.Handler {
        var sheets: [DocSheet] = []
        var loss = DocLossList()
        var isSpreadsheet = false
        private let looks: Looks
        private var budget: DocBudget
        private var inBody = false, skipped: String?, skipDepth = 0
        private var sheet: DocSheet?
        private var row = 0, column = 0, rowTimes = 1, rowsWithData = 0
        private var cells: [(column: Int, times: Int, cell: DocCell)] = []
        private var defaults: [(last: Int, style: String?)] = [], columnCount = 0
        private var inCell = false, cellTimes = 1, cell = DocCell(), type = "", paragraphs = 0, words = "", paragraphDepth = 0

        init(looks: Looks, limits: XlsxLimits) { self.looks = looks; budget = DocBudget(limits) }

        /// Поддеревья, где бывают свои ячейки и слова: чужие таблицы, история правок, примечания, рисунки.
        private func skip(_ name: String) -> Bool {
            switch name {
            case "annotation": loss.add(DocLossList.notes)
            case "frame", "custom-shape", "line", "rect", "ellipse", "shapes", "control": loss.add(DocLossList.pictures)
            case "object": loss.add(DocLossList.charts)
            case "tracked-changes": loss.add(String(localized: "история правок"))
            case "dde-links", "table-source", "content-validations", "forms": break
            default: return false
            }
            return true
        }

        override func open(_ name: String, _ a: DocXml.Attributes) throws {
            if let s = skipped {
                if name == s { skipDepth += 1 }
                if name == "object" || name == "plugin" { loss.add(DocLossList.charts) }
                return
            }
            guard inBody else {
                if name == "spreadsheet" { inBody = true; isSpreadsheet = true } else if name == "body" { looks.wantsText = false } else { looks.style(name, a); wantsText = looks.wantsText }
                return
            }
            if skip(name) { skipped = name; skipDepth = 1; wantsText = false; return }
            switch name {
            case "table":
                // Таблица внутри ячейки (так бывает у текстов) — не лист.
                guard sheet == nil else { skipped = name; skipDepth = 1; return }
                sheet = DocSheet(name: a["name"] ?? "\(sheets.count + 1)")
                row = 0; rowsWithData = 0; defaults = []; columnCount = 0
                loss.add(DocLossList.hiddenSheets, if: looks.look("table", a["style-name"]).hidden)
                loss.add(String(localized: "защита листа"), if: a.flag("protected"))
            case "table-column":
                let times = Self.times(a["number-columns-repeated"])
                if let w = looks.look("table-column", a["style-name"]).width, times < 100 {
                    for i in columnCount..<(columnCount + times) { sheet?.widths[i] = w }
                }
                columnCount += times
                defaults.append((columnCount, a["default-cell-style-name"]))
                loss.add(DocLossList.hiddenRows, if: ["collapse", "filter"].contains(a["visibility"] ?? ""))
            case "table-row":
                column = 0; cells = []
                rowTimes = Self.times(a["number-rows-repeated"])
                loss.add(DocLossList.hiddenRows, if: ["collapse", "filter"].contains(a["visibility"] ?? ""))
            case "table-cell", "covered-table-cell":
                inCell = true
                cellTimes = Self.times(a["number-columns-repeated"])
                try begin(a)
            case "p", "h":
                guard inCell else { return }
                paragraphDepth += 1
                if paragraphs > 0 { try add("\n") }
                paragraphs += 1
                wantsText = true
            case "s":
                guard wantsText else { return }
                let n = min(max(a.int("c") ?? 1, 1), 10_000)
                try room(n)
                words += String(repeating: " ", count: n)
            case "tab": if wantsText { try add("\t") }
            case "line-break": if wantsText { try add("\n") }
            case "a": if wantsText { loss.add(DocLossList.links) }
            case "span": if wantsText, a["style-name"] != nil { loss.add(DocLossList.richText) }
            case "database-range": loss.add(String(localized: "фильтр по столбцам"), if: a.flag("display-filter-buttons"))
            case "data-pilot-table": loss.add(String(localized: "сводные таблицы: остались их значения"))
            case "calcext:conditional-format": loss.add(DocLossList.conditional)
            default: break
            }
        }

        override func text(_ s: String) throws {
            guard inBody else { return looks.symbol(s) }
            try add(s)
        }

        /// Весь текст ячейки — слова, пробелы `text:s`, табуляции, переводы строк — идёт через одну проверку, до выделения памяти.
        private func room(_ bytes: Int) throws {
            guard words.utf8.count + bytes <= budget.limits.cellBytes else { throw DocFileError.tooBig }
        }
        private func add(_ s: String) throws { try room(s.utf8.count); words += s }

        override func close(_ name: String) throws {
            if let s = skipped {
                if name == s { skipDepth -= 1 }
                if skipDepth == 0 { skipped = nil; wantsText = paragraphDepth > 0 }
                return
            }
            guard inBody else { looks.endStyle(name); wantsText = looks.wantsText; return }
            switch name {
            case "p", "h":
                guard inCell, paragraphDepth > 0 else { return }
                paragraphDepth -= 1
                wantsText = paragraphDepth > 0
            case "table-cell", "covered-table-cell":
                inCell = false
                end()
            case "table-row":
                try endRow()
            case "table":
                if let s = sheet { sheets.append(s) }
                sheet = nil
            case "spreadsheet": inBody = false
            default: break
            }
        }

        private static func times(_ s: String?) -> Int { min(max(s.flatMap { Int($0) } ?? 1, 1), 2_000_000) }

        private func begin(_ a: DocXml.Attributes) throws {
            words = ""; paragraphs = 0; paragraphDepth = 0; wantsText = false
            let look = looks.look("table-cell", a["style-name"] ?? defaults.first { column < $0.last }?.style)
            cell = DocCell(style: look.style)
            type = a["value-type"] ?? ""
            let failed = a["calcext:value-type"] == "error"
            switch type {
            case "float", "percentage", "currency":
                if let d = a["value"].flatMap({ DocNumberFormat.decimal($0) }) { cell.value = .number(d) }
                if type == "percentage", cell.style.format == .general { cell.style.format = .percent }
                if type == "currency", cell.style.format == .general || cell.style.format == .number { cell.style.format = .money }
                if cell.style.format == .money, cell.style.currency == nil { cell.style.currency = a["currency"] }
            case "boolean": cell.value = .bool(a.flag("boolean-value"))
            case "date":
                if let d = a["date-value"].flatMap(DocNumberFormat.iso) {
                    cell.value = .number(d.serial)
                    if cell.style.format != .date, cell.style.format != .dateTime { cell.style.format = d.time ? .dateTime : .date; cell.style.pattern = nil }
                } else { type = "string" }
            case "time":
                if let t = a["time-value"].flatMap(Self.duration) {
                    cell.value = .number(t)
                    if cell.style.format != .dateTime { cell.style.format = .dateTime; cell.style.pattern = "[h]:mm:ss" }
                } else { type = "string" }
            case "string":
                if let s = a["string-value"], !s.isEmpty {
                    guard s.utf8.count <= budget.limits.cellBytes else { throw DocFileError.tooBig }
                    cell.value = .text(s); type = ""
                }
            default: break
            }
            if failed { type = "error" }
            loss.add(String(localized: "формулы: остались их итоги"), if: a["formula"] != nil)
            loss.add(DocLossList.merged, if: (a.int("number-columns-spanned") ?? 1) > 1 || (a.int("number-rows-spanned") ?? 1) > 1)
            loss.add(DocLossList.validation, if: a["content-validation-name"] != nil)
            if type != "" {
                loss.add(String(localized: "рамки ячеек"), if: look.hasBorder)
                loss.add(String(localized: "шрифты, размер и подчёркивание текста"), if: look.hasFont)
            }
        }

        private func end() {
            if type == "error" { cell.value = .error(words.hasPrefix("#") ? words : "#VALUE!") }
            if type == "string", !words.isEmpty { cell.value = .text(words) }
            if !cell.isBlank { cells.append((column, cellTimes, cell)) }
            column += cellTimes
        }

        private func endRow() throws {
            defer { row += rowTimes }
            let full = cells.contains { $0.cell.value != .empty }
            if full {
                rowsWithData += rowTimes
                guard rowsWithData <= budget.limits.rows else { throw DocFileError.tooBig }
            }
            for c in cells {
                if c.cell.value == .empty {
                    guard budget.takeBlank(times: c.times * rowTimes) else { continue }
                } else {
                    try budget.take(c.cell, times: c.times * rowTimes)
                }
                guard c.column + c.times <= DocXlsxFormula.maxColumn, row + rowTimes <= DocXlsxFormula.maxRow else {
                    if c.cell.value == .empty { continue }
                    throw DocFileError.tooBig
                }
                for r in row..<(row + rowTimes) { for k in c.column..<(c.column + c.times) { sheet?.cells[CellRef(r, k)] = c.cell } }
            }
        }

        /// «PT14H30M05S», «P1DT2H» → доли суток.
        private static func duration(_ s: String) -> Double? {
            var t = Substring(s), sign = 1.0
            if t.hasPrefix("-") { sign = -1; t = t.dropFirst() }
            guard t.hasPrefix("P") else { return nil }
            var total = 0.0, number = "", isTime = false
            for c in t.dropFirst() {
                switch c {
                case "T": isTime = true
                case "0"..."9", ".": number.append(c)
                case "D", "H", "M", "S":
                    guard let v = Double(number), c != "M" || isTime else { return nil }
                    total += v * (c == "D" ? 86_400 : c == "H" ? 3600 : c == "M" ? 60 : 1)
                    number = ""
                default: return nil
                }
            }
            return sign * total / 86_400
        }
    }
}
