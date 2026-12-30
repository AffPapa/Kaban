import Foundation

/// `DocBook` → книга Excel (.xlsx). У каждой формулы пишется её итог: просмотр системой и простые программы сами не считают.
enum DocXlsxWriter {
    static func write(_ book: DocBook) throws -> (data: Data, loss: DocLoss) {
        guard !book.sheets.isEmpty else { throw DocFileError.unsupported }
        var loss = DocLossList()
        let titles = sheetNames(book.sheets.map(\.name))
        loss.add(String(localized: "названия листов: Excel не принимает такие, они изменены"), if: titles != book.sheets.map(\.name))
        var known: [String: String] = [:]
        for (s, t) in zip(book.sheets, titles) where known[s.name.lowercased()] == nil { known[s.name.lowercased()] = t }

        var styles = Styles(), strings = SharedStrings()
        var parts: [Data] = []
        var hasFormulas = false
        for (i, s) in book.sheets.enumerated() {
            parts.append(try sheet(s, first: i == 0, sheets: known, styles: &styles, strings: &strings, hasFormulas: &hasFormulas, loss: &loss))
        }

        var zip = DocZipWriter()
        let numbers = parts.indices.map { $0 + 1 }
        try zip.add("[Content_Types].xml", xml("""
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
            <Default Extension="xml" ContentType="application/xml"/>\
            <Override PartName="/xl/workbook.xml" ContentType="\(spreadsheet).sheet.main+xml"/>\
            \(numbers.map { "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"\(spreadsheet).worksheet+xml\"/>" }.joined())\
            <Override PartName="/xl/styles.xml" ContentType="\(spreadsheet).styles+xml"/>\
            <Override PartName="/xl/sharedStrings.xml" ContentType="\(spreadsheet).sharedStrings+xml"/></Types>
            """))
        try zip.add("_rels/.rels", xml("""
            <Relationships xmlns="\(packageRelations)"><Relationship Id="rId1" Type="\(relations)/officeDocument" Target="xl/workbook.xml"/></Relationships>
            """))
        try zip.add("xl/workbook.xml", xml("""
            <workbook xmlns="\(main)" xmlns:r="\(relations)"><bookViews><workbookView/></bookViews><sheets>\
            \(zip2(numbers, titles).map { "<sheet name=\"\(DocXml.escape($1))\" sheetId=\"\($0)\" r:id=\"rId\($0)\"/>" }.joined())\
            </sheets>\(hasFormulas ? "<calcPr calcId=\"191029\" fullCalcOnLoad=\"1\"/>" : "")</workbook>
            """))
        let n = parts.count
        try zip.add("xl/_rels/workbook.xml.rels", xml("""
            <Relationships xmlns="\(packageRelations)">\
            \(numbers.map { "<Relationship Id=\"rId\($0)\" Type=\"\(relations)/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>" }.joined())\
            <Relationship Id="rId\(n + 1)" Type="\(relations)/styles" Target="styles.xml"/>\
            <Relationship Id="rId\(n + 2)" Type="\(relations)/sharedStrings" Target="sharedStrings.xml"/></Relationships>
            """))
        try zip.add("xl/styles.xml", xml(styles.text))
        try zip.add("xl/sharedStrings.xml", strings.data)
        for (i, p) in parts.enumerated() { try zip.add("xl/worksheets/sheet\(i + 1).xml", p) }
        return (zip.finish(), loss.loss)
    }

    private static let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let relations = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let packageRelations = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let spreadsheet = "application/vnd.openxmlformats-officedocument.spreadsheetml"
    private static let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
    private static func xml(_ body: String) -> Data { Data((head + body).utf8) }
    private static func zip2(_ a: [Int], _ b: [String]) -> [(Int, String)] { Array(zip(a, b)) }

    // MARK: Лист

    private static func sheet(_ s: DocSheet, first: Bool, sheets: [String: String], styles: inout Styles, strings: inout SharedStrings,
                              hasFormulas: inout Bool, loss: inout DocLossList) throws -> Data {
        let used = s.used
        guard used.rows <= DocXlsxFormula.maxRow, used.columns <= DocXlsxFormula.maxColumn else { throw DocFileError.tooBig }
        loss.add(String(localized: "связь строк с профилями"), if: !s.profiles.isEmpty)
        let letters = (0..<max(used.columns, 1)).map(DocShow.column)
        var out = Data()
        func put(_ t: String) { out.append(contentsOf: t.utf8) }

        put(head + "<worksheet xmlns=\"\(main)\"><dimension ref=\"A1:\(letters[max(used.columns, 1) - 1])\(max(used.rows, 1))\"/>")
        put("<sheetViews><sheetView\(first ? " tabSelected=\"1\"" : "") workbookViewId=\"0\">")
        if s.frozenRows > 0 {
            let top = "A\(s.frozenRows + 1)"
            put("<pane ySplit=\"\(s.frozenRows)\" topLeftCell=\"\(top)\" activePane=\"bottomLeft\" state=\"frozen\"/>")
            put("<selection pane=\"bottomLeft\" activeCell=\"\(top)\" sqref=\"\(top)\"/>")
        }
        put("</sheetView></sheetViews><sheetFormatPr defaultRowHeight=\"15\"/>")
        let widths = s.widths.filter { $0.key >= 0 && $0.key < DocXlsxFormula.maxColumn && $0.value > 0 && $0.value.isFinite }.sorted { $0.key < $1.key }
        if !widths.isEmpty {
            put("<cols>")
            for (c, w) in widths { put("<col min=\"\(c + 1)\" max=\"\(c + 1)\" width=\"\(min(w / DocXlsxReader.pointsPerChar, 255))\" customWidth=\"1\"/>") }
            put("</cols>")
        }
        put("<sheetData>")
        var row = -1, count = 0
        for ref in s.cells.keys.sorted() where ref.row >= 0 && ref.column >= 0 {
            guard let cell = s.cells[ref], !cell.isBlank else { continue }
            count += 1
            if count & 0xFFF == 0, Task.isCancelled { throw CancellationError() }
            if ref.row != row {
                if row >= 0 { put("</row>") }
                row = ref.row
                put("<row r=\"\(row + 1)\">")
            }
            var text: String?
            if case .text(let t) = cell.value { text = t }
            let style = styles.index(cell, wrap: text?.utf8.contains(10) == true)
            put("<c r=\"\(letters[ref.column])\(row + 1)\"" + (style > 0 ? " s=\"\(style)\"" : ""))
            var formula = ""
            if let f = cell.formula {
                if let f = DocXlsxFormula.forFile(f, sheets: sheets) {
                    formula = "<f>" + DocXml.escape(SharedStrings.clean(f)) + "</f>"
                    hasFormulas = true
                } else {
                    loss.add(String(localized: "формулы, которых Excel не поймёт: записаны их итоги"))
                }
            }
            loss.add(String(localized: "флажки: станут словами ИСТИНА и ЛОЖЬ"), if: cell.style.format == .checkbox)
            switch cell.value {
            case .empty: put(formula.isEmpty ? "/>" : ">" + formula + "</c>")
            case .number(let d):
                if let n = DocNumberFormat.plain(d) { put(">\(formula)<v>\(n)</v></c>") } else { put(" t=\"e\">\(formula)<v>#NUM!</v></c>") }
            case .bool(let b): put(" t=\"b\">\(formula)<v>\(b ? 1 : 0)</v></c>")
            // Круговой ссылки как ошибки в Excel нет: он найдёт её сам, когда пересчитает.
            case .error("#CIRC!") where !formula.isEmpty: put(">\(formula)</c>")
            case .error(let e): put(" t=\"e\">\(formula)<v>\(DocXml.escape(errors.contains(e) ? e : "#VALUE!"))</v></c>")
            case .text(let t):
                let short = SharedStrings.short(t)
                loss.add(String(localized: "текст длиннее 32 767 знаков в ячейке: конец отрезан"), if: short != nil)
                if formula.isEmpty {
                    put(" t=\"s\"><v>\(strings.index(short ?? t))</v></c>")
                } else {
                    put(" t=\"str\">\(formula)<v>\(DocXml.escape(SharedStrings.escape(short ?? t)))</v></c>")
                }
            }
        }
        if row >= 0 { put("</row>") }
        put("</sheetData></worksheet>")
        return out
    }

    /// Других ошибок в файле быть не может: Excel счёл бы его повреждённым.
    private static let errors: Set<String> = ["#DIV/0!", "#N/A", "#NAME?", "#NULL!", "#NUM!", "#REF!", "#VALUE!"]

    /// Имена листов по правилам Excel: до 31 знака, без `: \ / ? * [ ]`, без апострофа по краям, без повторов.
    static func sheetNames(_ names: [String]) -> [String] {
        var taken: Set<String> = []
        return names.enumerated().map { i, raw in
            func cut(_ s: String, _ n: Int) -> String { var t = s; while t.utf16.count > n { t.removeLast() }; return t }
            var s = String(String.UnicodeScalarView(SharedStrings.clean(raw).unicodeScalars.map { ":\\/?*[]\n\r\t".unicodeScalars.contains($0) ? "_" : $0 }))
            s = cut(s, 31)
            while s.hasPrefix("'") { s.removeFirst() }
            while s.hasSuffix("'") { s.removeLast() }
            if s.trimmingCharacters(in: .whitespaces).isEmpty { s = "\(i + 1)" }
            // «History» Excel держит за собой.
            if s.lowercased() == "history" { s += "_" }
            var name = s, n = 2
            while !taken.insert(name.lowercased()).inserted { name = cut(s, 26) + " (\(n))"; n += 1 }
            return name
        }
    }

    // MARK: Общие строки и стили

    struct SharedStrings {
        /// Строки сверяются по знакам как есть: одинаковые на вид, но набранные по-разному («é» и «e» с ударением)
        /// в файл идут каждая своей.
        private struct Exact: Hashable {
            var text: String
            static func == (a: Exact, b: Exact) -> Bool { a.text.utf8.elementsEqual(b.text.utf8) }
            func hash(into h: inout Hasher) { h.combine(text) }
        }
        private var order: [String] = [], index: [Exact: Int] = [:]

        mutating func index(_ s: String) -> Int {
            let s = Exact(text: s), text = s.text
            if let i = index[s] { return i }
            index[s] = order.count
            order.append(text)
            return order.count - 1
        }

        fileprivate var data: Data {
            var d = Data((head + "<sst xmlns=\"\(main)\" uniqueCount=\"\(order.count)\">").utf8)
            for s in order { d.append(contentsOf: "<si><t xml:space=\"preserve\">\(DocXml.escape(Self.escape(s)))</t></si>".utf8) }
            d.append(contentsOf: "</sst>".utf8)
            return d
        }

        /// Больше Excel в ячейку не берёт и считает файл испорченным. nil — длина в порядке.
        static func short(_ s: String) -> String? {
            guard s.utf16.count > 32_767 else { return nil }
            var out = "", n = 0
            for c in s { n += c.utf16.count; if n > 32_767 { break }; out.append(c) }
            return out
        }

        /// Знаки, которых в XML быть не может, Excel пишет как `_x0001_`; само такое сочетание в тексте — через `_x005F_`.
        static func escape(_ s: String) -> String {
            guard s.utf8.contains(where: { ($0 < 32 && $0 != 10 && $0 != 9) || $0 == 95 || $0 == 0xEF }) else { return s }
            let u = Array(s.unicodeScalars)
            var out = String.UnicodeScalarView()
            for (i, c) in u.enumerated() {
                if c.value < 32, c != "\n", c != "\t" {
                    let hex = String(c.value, radix: 16, uppercase: true)
                    out.append(contentsOf: ("_x" + String(repeating: "0", count: 4 - hex.count) + hex + "_").unicodeScalars)
                } else if c == "_", i + 6 < u.count, u[i + 1] == "x", u[i + 6] == "_", u[(i + 2)..<(i + 6)].allSatisfy(\.properties.isASCIIHexDigit) {
                    out.append(contentsOf: "_x005F_".unicodeScalars)
                } else if c.value != 0xFFFE, c.value != 0xFFFF {
                    out.append(c)
                }
            }
            return String(out)
        }

        /// То же для мест, где обозначений `_x0001_` нет (имена листов, формулы): запрещённые знаки выбрасываются.
        static func clean(_ s: String) -> String {
            let ok = { (c: Unicode.Scalar) in (c.value >= 32 || c == "\n" || c == "\t" || c == "\r") && c.value != 0xFFFE && c.value != 0xFFFF }
            guard !s.unicodeScalars.allSatisfy(ok) else { return s }
            return String(String.UnicodeScalarView(s.unicodeScalars.filter(ok)))
        }
    }

    struct Styles {
        private struct Key: Hashable { var style: DocCellStyle; var code: String; var wrap: Bool }
        private var known: [Key: Int] = [Key(style: .plain, code: "General", wrap: false): 0]
        private var xfs = ["<xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\" xfId=\"0\"/>"]
        private var fonts = [Self.font(.plain)]
        private var fills = ["<fill><patternFill patternType=\"none\"/></fill>", "<fill><patternFill patternType=\"gray125\"/></fill>"]
        private var codes: [String] = []
        private static let ids = ["General": 0, "@": 49, DocNumberFormat.dateCode: 14, DocNumberFormat.dateTimeCode: 22, "0": 1, "0.00": 2,
                                  "#,##0": 3, "#,##0.00": 4, "0%": 9, "0.00%": 10]

        private static func font(_ s: DocCellStyle) -> String {
            "<font>\(s.bold ? "<b/>" : "")\(s.italic ? "<i/>" : "")<sz val=\"11\"/>"
                + (s.color.flatMap(DocColor.hex).map { "<color rgb=\"FF\($0)\"/>" } ?? "") + "<name val=\"Calibri\"/><family val=\"2\"/></font>"
        }

        private static func place(_ s: String, in list: inout [String]) -> Int {
            if let i = list.firstIndex(of: s) { return i }
            list.append(s)
            return list.count - 1
        }

        fileprivate mutating func index(_ cell: DocCell, wrap: Bool) -> Int {
            let s = cell.style
            if s == .plain, !wrap { return 0 }
            let code = DocNumberFormat.code(s, value: cell.value)
            let key = Key(style: s, code: code, wrap: wrap)
            if let i = known[key] { return i }
            let format = Self.ids[code] ?? 164 + Self.place(code, in: &codes)
            let font = Self.place(Self.font(s), in: &fonts)
            var fill = 0
            if let c = s.fill.flatMap(DocColor.hex) {
                fill = Self.place("<fill><patternFill patternType=\"solid\"><fgColor rgb=\"FF\(c)\"/><bgColor indexed=\"64\"/></patternFill></fill>", in: &fills)
            }
            var align = s.align == .natural ? "" : " horizontal=\"\(s.align.rawValue)\""
            if wrap { align += " vertical=\"top\" wrapText=\"1\"" }
            xfs.append("<xf numFmtId=\"\(format)\" fontId=\"\(font)\" fillId=\"\(fill)\" borderId=\"0\" xfId=\"0\""
                + (format > 0 ? " applyNumberFormat=\"1\"" : "") + (font > 0 ? " applyFont=\"1\"" : "") + (fill > 0 ? " applyFill=\"1\"" : "")
                + (align.isEmpty ? "/>" : " applyAlignment=\"1\"><alignment\(align)/></xf>"))
            known[key] = xfs.count - 1
            return xfs.count - 1
        }

        fileprivate var text: String {
            func list(_ name: String, _ items: [String]) -> String { "<\(name) count=\"\(items.count)\">\(items.joined())</\(name)>" }
            let formats = codes.enumerated().map { "<numFmt numFmtId=\"\(164 + $0)\" formatCode=\"\(DocXml.escape(SharedStrings.clean($1)))\"/>" }
            return "<styleSheet xmlns=\"\(main)\">" + (formats.isEmpty ? "" : list("numFmts", formats)) + list("fonts", fonts) + list("fills", fills)
                + "<borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders>"
                + "<cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs>" + list("cellXfs", xfs)
                + "<cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles></styleSheet>"
        }
    }
}
