import Foundation

/// Переписывание формул по частям: язык записи, сдвиг при копировании, правка ссылок при вставке и удалении строк.
enum FRewrite {
    /// Где стоит часть: внутри фигурных или квадратных скобок знаки значат другое.
    struct Place { var brace = false; var bracket = 0 }

    /// Переписать части, для которых `change` дал новый текст; остальное — буква в букву.
    static func rewrite(_ formula: String, _ style: FLexStyle, _ change: (FToken, String, Place) -> String?) -> String {
        var copy = formula
        return copy.withUTF8 { p in
            var out = "", place = Place()
            out.reserveCapacity(p.count + 16)
            for t in FLexer.tokens(p, style) {
                let raw = FLexer.slice(p, t.start, t.end)
                switch t.kind {
                case .openBrace: place.brace = true
                case .closeBrace: place.brace = false
                case .other where raw == "[": place.bracket += 1
                case .other where raw == "]": place.bracket -= 1
                default: break
                }
                out += place.bracket > 0 ? raw : change(t, raw, place) ?? raw
            }
            return out
        }
    }

    // MARK: Ввод человека

    static func parse(_ typed: String, russian: Bool) -> String? {
        var body = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.hasPrefix("=") else { return nil }
        body.removeFirst()
        guard !body.isEmpty, body.utf8.count <= FParser.maxLength else { return nil }
        // macOS сама меняет кавычки на «умные».
        if !body.contains("\"") { for q in ["“", "”", "„", "«", "»"] { body = body.replacingOccurrences(of: q, with: "\"") } }
        let comma = commaIsDecimal(body)
        for decimal in [comma, !comma] {
            let out = toFile(body, commaDecimal: decimal, russian: russian)
            if let good = accepted(out) { return good }
        }
        return nil
    }

    /// Запись файла, если она верна; недостающие в конце скобки дописываем, как Excel.
    private static func accepted(_ formula: String) -> String? {
        if FParser.parse(formula, sheet: 0, sheets: [:]) != nil { return formula }
        var open = 0, foreign = false, broken = false
        var copy = formula
        copy.withUTF8 { p in
            for t in FLexer.tokens(p, .file) {
                switch t.kind {
                case .open: open += 1
                case .close: open -= 1; if open < 0 { broken = true }
                case .other: if p[t.start] == 34 || p[t.start] == 39 { broken = true } else { foreign = true }
                case .colon: foreign = true
                default: break
                }
            }
        }
        if broken { return nil }
        if open > 0, open <= FParser.maxDepth {
            let closed = formula + String(repeating: ")", count: open)
            if FParser.parse(closed, sheet: 0, sheets: [:]) != nil { return closed }
        }
        // Запись верна для Excel, но мы такого не считаем (таблицы, другой файл): не портим.
        return foreign && open == 0 ? formula : nil
    }

    /// Запятая между цифрами — дробь или разделитель? Спорные случаи — в записке DK4.
    private static func commaIsDecimal(_ body: String) -> Bool {
        var copy = body
        return copy.withUTF8 { p in
            var semicolon = false, dot = false, functions = 0, russianName = false, brace = false
            for t in FLexer.tokens(p, FLexStyle(typed: true, commaDecimal: false)) {
                switch t.kind {
                case .openBrace: brace = true
                case .closeBrace: brace = false
                case .semicolon: if !brace { semicolon = true }
                case .number: if p[t.start..<t.end].contains(46) { dot = true }
                case .function(let name): functions += 1; if FNames.isRussianName(name) { russianName = true }
                default: break
                }
            }
            if semicolon { return true }
            if dot { return false }
            return functions == 0 || russianName
        }
    }

    private static func toFile(_ body: String, commaDecimal: Bool, russian: Bool) -> String {
        let style = FLexStyle(typed: true, commaDecimal: commaDecimal)
        // «{1;2}»: по-русски это два столбца, по-английски — две строки.
        var braceComma = false, braceColon = false, outside = false, russianName = false, brace = false
        for t in FLexer.tokens(body, style) {
            switch t.kind {
            case .openBrace: brace = true
            case .closeBrace: brace = false
            case .comma: if brace { braceComma = true }
            case .colon: if brace { braceColon = true }
            case .semicolon: if !brace { outside = true }
            case .function(let name): if FNames.isRussianName(name) { russianName = true }
            default: break
            }
        }
        let russianBraces = !braceComma && (braceColon || outside || russianName || russian)
        return rewrite(body, style) { t, raw, place in
            switch t.kind {
            case .number: return raw.replacingOccurrences(of: ",", with: ".")
            case .function(let name): return FNames.forFile(name)
            case .bool(let b): return b ? "TRUE" : "FALSE"
            case .error(let e): return raw.hasPrefix("#") ? e.rawValue : nil
            case .ref(let r): return r.text
            case .space: return " "
            case .semicolon: return place.brace && !russianBraces ? ";" : ","
            case .colon: return place.brace ? ";" : nil
            default: return nil
            }
        }
    }

    // MARK: Показ

    static func display(_ formula: String, russian: Bool) -> String {
        "=" + rewrite(formula, .file) { t, raw, place in
            switch t.kind {
            case .function(let name):
                let bare = FNames.bare(name)
                return russian ? FNames.toRussian[bare] ?? bare : bare
            // «.5» по-русски — «0,5», а не «,5»: запятую в начале при правке приняли бы за пропущенный аргумент.
            case .number: return russian ? (raw.hasPrefix(".") ? "0" : "") + raw.replacingOccurrences(of: ".", with: ",") : nil
            case .bool(let b): return russian ? (b ? "ИСТИНА" : "ЛОЖЬ") : nil
            case .comma: return russian ? ";" : nil
            case .semicolon: return russian && place.brace ? ":" : nil
            default: return nil
            }
        }
    }

    // MARK: Ссылки

    private static func fits(_ row: Int32, _ column: Int32) -> Bool { row >= 0 && row <= FRect.maxRow && column >= 0 && column <= FRect.maxColumn }

    private static func broken(_ sheet: String?) -> String { (sheet.map { FRefText.quoted($0) + "!" } ?? "") + FErr.ref.rawValue }

    static func shifted(_ formula: String, rows: Int, columns: Int) -> String {
        guard rows != 0 || columns != 0 else { return formula }
        let limit = Int(FRect.maxRow) + 1
        let dr = Int32(max(-limit, min(limit, rows))), dc = Int32(max(-limit, min(limit, columns)))
        return rewrite(formula, .file) { t, _, _ in
            guard case .ref(var r) = t.kind else { return nil }
            func move(_ c: inout FCorner) {
                if r.shape != .columns, !c.rowFixed { c.row += dr }
                if r.shape != .rows, !c.columnFixed { c.column += dc }
            }
            var a = r.a, b = r.b
            move(&a); move(&b)
            r.a = a; r.b = b
            return fits(a.row, a.column) && fits(b.row, b.column) ? r.text : broken(r.sheet)
        }
    }

    /// Правка ссылок формулы, стоящей на листе `home`, после правки листа `target`. Имена листов сравниваются без регистра.
    static func adjusted(_ formula: String, home: String, target: String, _ edit: DocFormula.Edit) -> String {
        rewrite(formula, .file) { t, _, _ in
            guard case .ref(var r) = t.kind, (r.sheet ?? home).lowercased() == target.lowercased() else { return nil }
            switch edit {
            case .renamed(let new):
                guard r.sheet != nil else { return nil }
                r.sheet = new
                return r.text
            case .removed: return r.sheet == nil ? nil : FErr.ref.rawValue
            case .insertRows(let at, let count), .removeRows(let at, let count):
                if r.shape == .columns { return nil }
                guard let (x, y) = span(r.a.row, r.b.row, at, count, edit.inserts, FRect.maxRow) else { return broken(r.sheet) }
                r.a.row = x; r.b.row = y
            case .insertColumns(let at, let count), .removeColumns(let at, let count):
                if r.shape == .rows { return nil }
                guard let (x, y) = span(r.a.column, r.b.column, at, count, edit.inserts, FRect.maxColumn) else { return broken(r.sheet) }
                r.a.column = x; r.b.column = y
            }
            return r.text
        }
    }

    /// Куда переехали края отрезка; nil — от него ничего не осталось.
    private static func span(_ a: Int32, _ b: Int32, _ at: Int, _ count: Int, _ insert: Bool, _ limit: Int32) -> (Int32, Int32)? {
        guard count > 0, at >= 0 else { return (a, b) }
        let low = Int(min(a, b)), high = Int(max(a, b)), limit = Int(limit)
        var x = low, y = high
        if insert {
            if low >= at { x += count }
            if high >= at { y += count }
            // Диапазон, упёршийся в край листа, укорачивается; ячейка за краем пропадает.
            if low != high { y = min(y, limit) }
            if x > limit || y > limit { return nil }
        } else {
            let end = at + count
            if low >= at, high < end { return nil }
            if low >= end { x -= count } else if low >= at { x = at }
            if high >= end { y -= count } else if high >= at { y = at - 1 }
        }
        return a <= b ? (Int32(x), Int32(y)) : (Int32(y), Int32(x))
    }
}
