import Foundation

/// Таблица Excel (.xlsx) → строки и столбцы, такие же, как даёт разбор CSV (`CsvCodec.parse`).
/// Файл .xlsx — это ZIP с XML: книга (`xl/workbook.xml`), общие строки (`xl/sharedStrings.xml`), листы.
/// Берётся первый видимый лист, в котором есть данные. Оформление, формулы и стили не разбираются:
/// у формулы берётся сохранённое значение, дата остаётся числом (дату создания импорт всё равно не загружает).
enum XlsxReader {
    /// Файл похож на таблицу Excel: ZIP (.xlsx) или составной документ (.xls, .xlsx под паролем).
    static func looksLikeSpreadsheet(_ head: Data) -> Bool { XlsxZip.isZip(head) || XlsxZip.isCompoundDocument(head) }

    static func rows(_ data: Data, limits: XlsxLimits = .standard) throws -> [[String]] {
        let zip = try XlsxZip(data, limits: limits)
        // Два файла под одним именем: какой из двух листов «настоящий», решить нельзя — такой архив не читаем.
        guard !zip.repeated else { throw XlsxError.damaged }
        guard zip.has("xl/workbook.xml") else { throw XlsxError.notSpreadsheet }
        let relations = RelationsHandler()
        if let d = try zip.read("xl/_rels/workbook.xml.rels") { try run(d, relations) }
        var strings: [String] = []
        if let d = try zip.read(sharedStringsPath(zip, relations)) {
            let h = SharedStringsHandler(limits: limits)
            try run(d, h)
            strings = h.strings
        }
        for path in try sheetPaths(zip, relations) {
            guard let d = try zip.read(path) else { continue }
            let h = SheetHandler(strings: strings, limits: limits)
            try run(d, h)
            if !h.rows.isEmpty { return h.rows }
        }
        return []
    }

    // MARK: Книга

    /// Пути листов по порядку книги, без скрытых. Имя файла листа берётся из связей книги, а не угадывается.
    private static func sheetPaths(_ zip: XlsxZip, _ r: RelationsHandler) throws -> [String] {
        var paths: [String] = []
        var listed = false, hidden = false
        if let book = try zip.read("xl/workbook.xml") {
            let b = WorkbookHandler()
            try run(book, b)
            listed = b.sheets.contains { r.targets[$0.relation] != nil }
            hidden = b.sheets.contains(where: \.hidden)
            paths = b.sheets.filter { !$0.hidden }.compactMap { r.targets[$0.relation] }.map(normalize).filter(zip.has)
        }
        // Книга не называет ни одного листа со связью — берём листы по именам файлов (скрытые так не вытащить).
        if paths.isEmpty && !listed {
            // Книга объявила скрытый лист, а связи листов с файлами потеряны: по именам файлов скрытый от видимого
            // не отличить, и в импорт ушёл бы лист, который человек не видел.
            guard !hidden else { throw XlsxError.damaged }
            paths = zip.entries.keys.filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") && !$0.contains("_rels/") }
                .sorted { $0.count != $1.count ? $0.count < $1.count : $0 < $1 }
        }
        return paths
    }

    private static func sharedStringsPath(_ zip: XlsxZip, _ r: RelationsHandler) -> String {
        if let t = r.sharedStrings.map(normalize), zip.has(t) { return t }
        return "xl/sharedStrings.xml"
    }

    /// Путь из связи книги: относительный (`worksheets/sheet1.xml`) или от корня (`/xl/worksheets/sheet1.xml`).
    static func normalize(_ target: String) -> String {
        let raw = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
        var parts: [Substring] = []
        for p in raw.split(separator: "/") where p != "." {
            if p == ".." { _ = parts.popLast() } else { parts.append(p) }
        }
        return parts.joined(separator: "/")
    }

    // MARK: XML

    private static func run(_ data: Data, _ handler: XmlHandler) throws {
        // В частях книги Excel объявлений типа документа не бывает; с ними XML умеет «раздуваться» при разборе.
        if data.range(of: Data("<!DOCTYPE".utf8)) != nil { throw XlsxError.damaged }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = handler
        let ok = parser.parse()
        if let f = handler.failure { throw f }
        if !ok { throw XlsxError.damaged }
    }

    /// Что стоит в ячейке, чьё содержимое было, но не прочиталось (формула без сохранённого результата, ссылка
    /// на несуществующую общую строку, ошибка без кода). Не пусто нарочно: пустая ячейка прокси значит «без прокси».
    static let lostValue = "#N/A"

    /// Число из ячейки: целое печатается без «.0» и без экспоненты (порт 8080, номер 79991234567), остальное — как в файле.
    static func number(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }), let d = Double(t), d.isFinite,
              d == d.rounded(), abs(d) <= 9_007_199_254_740_992 else { return t }
        return String(Int64(d))
    }

    /// Excel записывает перевод строки, табуляцию и подобное внутри текста как `_x000A_`; `_x005F_` — сам знак «_».
    static func unescape(_ s: String) -> String {
        guard s.utf8.contains(95), s.contains("_x") else { return s }
        let u = Array(s.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < u.count {
            if i + 6 < u.count, u[i] == "_", u[i + 1] == "x", u[i + 6] == "_",
               let code = UInt32(String(String.UnicodeScalarView(u[(i + 2)..<(i + 6)])), radix: 16), let scalar = Unicode.Scalar(code) {
                out.append(scalar)
                i += 7
            } else {
                out.append(u[i])
                i += 1
            }
        }
        return String(out)
    }

    /// Номер столбца из адреса ячейки: «A1» → 0, «C5» → 2, «AA7» → 26. Адреса нет или он непонятен — nil.
    static func column(_ reference: String) -> Int? {
        var n = 0, letters = 0
        for s in reference.unicodeScalars {
            let v = s.value
            let k: UInt32
            if v >= 65 && v <= 90 { k = v - 64 } else if v >= 97 && v <= 122 { k = v - 96 } else { break }
            n = n * 26 + Int(k)
            letters += 1
            if letters > 3 { return nil }
        }
        return letters > 0 ? n - 1 : nil
    }
}

/// Общий делегат разбора: имя элемента без префикса пространства имён, отказ на объявлениях сущностей.
private class XmlHandler: NSObject, XMLParserDelegate {
    var failure: XlsxError?

    static func local(_ name: String) -> Substring {
        guard let i = name.lastIndex(of: ":") else { return Substring(name) }
        return name[name.index(after: i)...]
    }

    func fail(_ parser: XMLParser, _ e: XlsxError) {
        if failure == nil { failure = e }
        parser.abortParsing()
    }

    func open(_ parser: XMLParser, _ name: Substring, _ attributes: [String: String]) {}
    func close(_ parser: XMLParser, _ name: Substring) {}
    func text(_ parser: XMLParser, _ string: String) {}

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        open(parser, Self.local(elementName), attributeDict)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        close(parser, Self.local(elementName))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text(parser, string) }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { fail(parser, .damaged) }

    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
        fail(parser, .damaged)
    }
}

/// `xl/workbook.xml`: листы по порядку, со связью на файл и признаком «скрыт».
private final class WorkbookHandler: XmlHandler {
    var sheets: [(relation: String, hidden: Bool)] = []

    override func open(_ parser: XMLParser, _ name: Substring, _ a: [String: String]) {
        guard name == "sheet" else { return }
        let rel = a.first { $0.key == "r:id" || $0.key.hasSuffix(":id") }?.value ?? a["id"] ?? ""
        let state = a["state"] ?? ""
        sheets.append((rel, state == "hidden" || state == "veryHidden"))
    }
}

/// `xl/_rels/workbook.xml.rels`: связь → путь к листу; отдельно — путь к общим строкам.
private final class RelationsHandler: XmlHandler {
    var targets: [String: String] = [:]
    var sharedStrings: String?

    override func open(_ parser: XMLParser, _ name: Substring, _ a: [String: String]) {
        guard name == "Relationship", let id = a["Id"], let target = a["Target"], a["TargetMode"] != "External" else { return }
        let type = a["Type"] ?? ""
        if type.hasSuffix("/sharedStrings") { sharedStrings = target }
        if type.isEmpty || type.hasSuffix("/worksheet") { targets[id] = target }
    }
}

/// `xl/sharedStrings.xml`: каждая `<si>` — одна строка; текст — склейка всех `<t>`, включая куски с оформлением
/// (`<r><t>`); фонетические подсказки `<rPh>` пропускаются.
private final class SharedStringsHandler: XmlHandler {
    var strings: [String] = []
    private let limit: Int
    private let cellBytes: Int
    private var current = ""
    private var inText = false
    private var phonetic = 0

    init(limits: XlsxLimits) { limit = limits.sharedStrings; cellBytes = limits.cellBytes }

    override func open(_ parser: XMLParser, _ name: Substring, _ a: [String: String]) {
        switch name {
        case "si": current = ""
        case "rPh": phonetic += 1
        case "t": inText = phonetic == 0
        default: break
        }
    }

    override func close(_ parser: XMLParser, _ name: Substring) {
        switch name {
        case "si":
            guard strings.count < limit else { return fail(parser, .tooBig) }
            strings.append(XlsxReader.unescape(current))
        case "rPh": phonetic = max(0, phonetic - 1)
        case "t": inText = false
        default: break
        }
    }

    override func text(_ parser: XMLParser, _ string: String) {
        guard inText else { return }
        current += string
        if current.utf8.count > cellBytes { fail(parser, .tooBig) }
    }
}

/// Лист: строки с данными (пустые не попадают), ячейки ставятся по адресу — пропущенные дополняются пустыми.
private final class SheetHandler: XmlHandler {
    var rows: [[String]] = []
    private let strings: [String]
    private let limits: XlsxLimits
    private var row: [String] = []
    private var cells = 0
    private var textBytes = 0
    private var column = 0
    private var type = ""
    private var value = ""
    private var inline = ""
    private var inValue = false
    private var inInlineText = false
    private var inInline = false
    private var phonetic = 0
    private var inCell = false
    private var hasFormula = false

    init(strings: [String], limits: XlsxLimits) {
        self.strings = strings
        self.limits = limits
    }

    override func open(_ parser: XMLParser, _ name: Substring, _ a: [String: String]) {
        switch name {
        case "row":
            row = []
        case "c":
            // Адреса нет — ячейка идёт следом за предыдущей.
            column = a["r"].flatMap(XlsxReader.column) ?? row.count
            guard column < limits.columns else { return fail(parser, .tooBig) }
            type = a["t"] ?? "n"
            value = ""; inline = ""; inCell = true; hasFormula = false
        case "f": if inCell { hasFormula = true }
        case "v": inValue = inCell
        case "is": inInline = inCell
        case "rPh": phonetic += 1
        case "t": inInlineText = inInline && phonetic == 0
        default: break
        }
    }

    override func close(_ parser: XMLParser, _ name: Substring) {
        switch name {
        case "v": inValue = false
        case "t": inInlineText = false
        case "is": inInline = false
        case "rPh": phonetic = max(0, phonetic - 1)
        case "c":
            inCell = false
            let text = cellText()
            // Общая строка может стоять в тысячах ячеек: объём считается по ячейкам, а не по файлу.
            textBytes += text.utf8.count
            guard textBytes <= limits.textBytes else { return fail(parser, .tooBig) }
            if column < row.count {
                row[column] = text
            } else {
                cells += column - row.count + 1
                guard cells <= limits.cells else { return fail(parser, .tooBig) }
                if column > row.count { row.append(contentsOf: repeatElement("", count: column - row.count)) }
                row.append(text)
            }
        case "row":
            guard row.contains(where: { !$0.isEmpty }) else { return }
            guard rows.count < limits.rows else { return fail(parser, .tooBig) }
            rows.append(row)
            row = []
        default: break
        }
    }

    override func text(_ parser: XMLParser, _ string: String) {
        if inValue { value += string } else if inInlineText { inline += string } else { return }
        if value.utf8.count + inline.utf8.count > limits.cellBytes { fail(parser, .tooBig) }
    }

    private func cellText() -> String {
        switch type {
        case "s":
            let ref = value.trimmingCharacters(in: .whitespacesAndNewlines)
            // Ссылка на общую строку, которой в книге нет, — не пустая ячейка: содержимое было и потерялось.
            guard let i = Int(ref), strings.indices.contains(i) else { return ref.isEmpty ? "" : XlsxReader.lostValue }
            return strings[i]
        case "inlineStr": return XlsxReader.unescape(inline)
        case "str", "d": return value.isEmpty && hasFormula ? XlsxReader.lostValue : XlsxReader.unescape(value)
        case "b": return value.trimmingCharacters(in: .whitespacesAndNewlines) == "1" ? "TRUE" : "FALSE"
        // Ошибка Excel («#N/A», «#REF!») остаётся текстом ошибки: пустая ячейка прокси значила бы «без прокси»,
        // и профиль вышел бы в сеть напрямую. С таким текстом прокси не распознаётся, и строка пропускается.
        case "e":
            let code = XlsxReader.unescape(value).trimmingCharacters(in: .whitespacesAndNewlines)
            return code.isEmpty ? XlsxReader.lostValue : code
        default:
            // Ячейка без типа, но с текстом внутри `<is>` — так пишут некоторые программы.
            if value.isEmpty, !inline.isEmpty { return XlsxReader.unescape(inline) }
            // Формула без сохранённого результата: что в ячейке, неизвестно — это не «пусто».
            if value.isEmpty, hasFormula { return XlsxReader.lostValue }
            return XlsxReader.number(value)
        }
    }
}
