import Foundation

/// Разбор записи формулы на части. Каждая часть помнит свой кусок исходного текста: переписывая ссылки или имена
/// функций, остальное оставляем как было.

/// Одна сторона ссылки: строка и столбец с нуля, «$» — закреплено.
struct FCorner: Equatable, Sendable {
    var row: Int32 = 0
    var column: Int32 = 0
    var rowFixed = false
    var columnFixed = false
}

struct FRefText: Equatable, Sendable {
    enum Shape: Sendable { case cell, area, columns, rows }
    /// Имя листа без кавычек; nil — тот же лист.
    var sheet: String?
    var shape: Shape
    var a: FCorner
    var b: FCorner

    /// Прямоугольник без оглядки на то, в каком порядке названы углы.
    func rect(sheet: Int) -> FRect {
        let s = Int32(sheet)
        switch shape {
        case .cell: return FRect(sheet: s, r1: a.row, c1: a.column, r2: a.row, c2: a.column)
        case .area: return FRect(sheet: s, r1: min(a.row, b.row), c1: min(a.column, b.column), r2: max(a.row, b.row), c2: max(a.column, b.column))
        case .columns: return FRect(sheet: s, r1: 0, c1: min(a.column, b.column), r2: FRect.maxRow, c2: max(a.column, b.column))
        case .rows: return FRect(sheet: s, r1: min(a.row, b.row), c1: 0, r2: max(a.row, b.row), c2: FRect.maxColumn)
        }
    }

    /// Запись ссылки, как в файле: «'Мой лист'!$A$1:B2».
    var text: String {
        var out = sheet.map { FRefText.quoted($0) + "!" } ?? ""
        switch shape {
        case .cell: out += FRefText.name(a)
        case .area: out += FRefText.name(a) + ":" + FRefText.name(b)
        case .columns: out += FRefText.column(a) + ":" + FRefText.column(b)
        case .rows: out += FRefText.row(a) + ":" + FRefText.row(b)
        }
        return out
    }

    static func name(_ c: FCorner) -> String { column(c) + row(c) }
    static func column(_ c: FCorner) -> String { (c.columnFixed ? "$" : "") + DocShow.column(Int(c.column)) }
    static func row(_ c: FCorner) -> String { (c.rowFixed ? "$" : "") + String(c.row + 1) }

    /// Имя листа в кавычках, если без них запись читалась бы иначе.
    static func quoted(_ sheet: String) -> String {
        var plain = !sheet.isEmpty
        for (i, u) in sheet.unicodeScalars.enumerated() {
            let letter = u == "_" || u.properties.isAlphabetic
            if !(letter || (i > 0 && (u == "." || (u.value >= 48 && u.value <= 57)))) { plain = false; break }
        }
        if plain, looksLikeCell(sheet) { plain = false }
        return plain ? sheet : "'" + sheet.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private static func looksLikeCell(_ s: String) -> Bool {
        let bytes = Array(s.utf8)
        return bytes.withUnsafeBufferPointer { p in
            if let (_, end) = FLexer.corner(p, 0), end == p.count { return true }
            return s.uppercased() == "R" || s.uppercased() == "C" || s.uppercased() == "RC"
        }
    }
}

enum FOp: UInt8, Sendable {
    case less, lessEqual, greater, greaterEqual, equal, notEqual, concat, plus, minus, times, divide, power, percent
    /// Больше — раньше. Минус перед числом и процент сильнее степени: −2^2 = 4.
    var rank: Int {
        switch self {
        case .less, .lessEqual, .greater, .greaterEqual, .equal, .notEqual: return 1
        case .concat: return 2
        case .plus, .minus: return 3
        case .times, .divide: return 4
        case .power: return 5
        case .percent: return 6
        }
    }
}

struct FToken: Sendable {
    enum Kind: Sendable {
        case number(Double)
        case text(String)
        case bool(Bool)
        case error(FErr)
        case ref(FRefText)
        /// Имя функции, как написано; за ним сразу идёт «(».
        case function(String)
        /// Имя диапазона, таблицы и прочее, чего не считаем.
        case name(String)
        case op(FOp)
        case open, close, openBrace, closeBrace
        /// «,» и «;» и «:» — смысл зависит от языка записи и от того, внутри ли фигурных скобок.
        case comma, semicolon, colon
        case space
        /// Чужой знак: «[», «@», «#» и другое. Такую формулу не считаем.
        case other
    }
    var kind: Kind
    var start: Int
    var end: Int
}

/// Как читать запись.
struct FLexStyle: Sendable {
    /// Запись человека, а не файла: русские буквы в «А1», пробел перед скобкой, русские ошибки.
    var typed = false
    /// Запятая между цифрами — десятичная.
    var commaDecimal = false
    static let file = FLexStyle()
}

enum FLexer {
    typealias Bytes = UnsafeBufferPointer<UInt8>

    static func tokens(_ formula: String, _ style: FLexStyle = .file) -> [FToken] {
        var copy = formula
        return copy.withUTF8 { tokens($0, style) }
    }

    static func tokens(_ p: Bytes, _ style: FLexStyle) -> [FToken] {
        var out: [FToken] = []
        out.reserveCapacity(p.count / 2 + 2)
        let n = p.count
        var i = 0, braced = false
        while i < n {
            let start = i
            let b = p[i]
            var kind: FToken.Kind
            i += 1
            switch b {
            case 32, 9, 10, 13:
                while i < n, p[i] == 32 || p[i] == 9 || p[i] == 10 || p[i] == 13 { i += 1 }
                kind = .space
            case 40: kind = .open
            case 41: kind = .close
            case 43: kind = .op(.plus)
            case 45: kind = .op(.minus)
            case 42: kind = .op(.times)
            case 47: kind = .op(.divide)
            case 94: kind = .op(.power)
            case 38: kind = .op(.concat)
            case 37: kind = .op(.percent)
            case 61: kind = .op(.equal)
            case 44: kind = .comma
            case 59: kind = .semicolon
            case 58: kind = .colon
            case 123: kind = .openBrace; braced = true
            case 125: kind = .closeBrace; braced = false
            case 60:
                if i < n, p[i] == 62 { i += 1; kind = .op(.notEqual) }
                else if i < n, p[i] == 61 { i += 1; kind = .op(.lessEqual) }
                else { kind = .op(.less) }
            case 62:
                if i < n, p[i] == 61 { i += 1; kind = .op(.greaterEqual) } else { kind = .op(.greater) }
            case 34:
                if let (s, end) = string(p, i, quote: 34) { kind = .text(s); i = end } else { kind = .other; i = n }
            case 35:
                if let (e, end) = errorLiteral(p, start, style) { kind = .error(e); i = end } else { kind = .other }
            case 39:
                if let (name, end) = string(p, i, quote: 39), end < n, p[end] == 33 {
                    (kind, i) = afterSheet(p, name, end + 1, style)
                } else { kind = .other; i = n }
            case 48...57, 46:
                if !braced, let (r, end) = rowRange(p, start) { kind = .ref(r); i = end }
                else if let (v, end) = number(p, start, style) { kind = .number(v); i = end }
                else { kind = .other }
            case 65...90, 97...122, 36, 95, 92, 128...255:
                // Неразрывный пробел — обычный пробел: его приносит вставка со страниц.
                if b == 0xC2, i < n, p[i] == 0xA0 { i += 1; kind = .space; break }
                (kind, i) = word(p, start, style)
            default: kind = .other
            }
            out.append(FToken(kind: kind, start: start, end: i))
        }
        return out
    }

    // MARK: Части

    static func slice(_ p: Bytes, _ a: Int, _ b: Int) -> String { String(decoding: p[a..<b], as: UTF8.self) }

    /// Текст в кавычках; удвоенная кавычка внутри — одна. `from` — сразу после открывающей.
    private static func string(_ p: Bytes, _ from: Int, quote: UInt8) -> (String, Int)? {
        var i = from, doubled = false
        while i < p.count {
            if p[i] == quote {
                if i + 1 < p.count, p[i + 1] == quote { doubled = true; i += 2; continue }
                let raw = slice(p, from, i)
                guard doubled else { return (raw, i + 1) }
                let q = quote == 34 ? "\"" : "'"
                return (raw.replacingOccurrences(of: q + q, with: q), i + 1)
            }
            i += 1
        }
        return nil
    }

    private static func errorLiteral(_ p: Bytes, _ from: Int, _ style: FLexStyle) -> (FErr, Int)? {
        func matches(_ s: String) -> Bool {
            let u = Array(s.utf8)
            guard from + u.count <= p.count else { return false }
            return slice(p, from, from + u.count).uppercased() == s
        }
        for e in FErr.allCases where matches(e.rawValue) { return (e, from + e.rawValue.utf8.count) }
        if style.typed { for (s, e) in FNames.russianErrors where matches(s) { return (e, from + s.utf8.count) } }
        return nil
    }

    /// Число: «12», «1.5», «1E-3». Запятая между цифрами — десятичная, только если так велено.
    private static func number(_ p: Bytes, _ from: Int, _ style: FLexStyle) -> (Double, Int)? {
        var i = from, value = 0.0, digits = 0, simple = true
        while i < p.count, isDigit(p[i]) { value = value * 10 + Double(p[i] - 48); digits += 1; i += 1 }
        var point = -1
        if i < p.count, p[i] == 46 || (style.commaDecimal && p[i] == 44 && i + 1 < p.count && isDigit(p[i + 1])) {
            point = i; i += 1; simple = false
            while i < p.count, isDigit(p[i]) { digits += 1; i += 1 }
        }
        guard digits > 0 else { return nil }
        if i < p.count, p[i] == 69 || p[i] == 101 {
            var j = i + 1
            if j < p.count, p[j] == 43 || p[j] == 45 { j += 1 }
            if j < p.count, isDigit(p[j]) {
                while j < p.count, isDigit(p[j]) { j += 1 }
                i = j; simple = false
            }
        }
        if simple, digits <= 15 { return (value, i) }
        var s = slice(p, from, i)
        if point >= 0, p[point] == 44 { s = s.replacingOccurrences(of: ",", with: ".") }
        if s.hasPrefix(".") { s = "0" + s }
        s = s.replacingOccurrences(of: ".E", with: ".0E").replacingOccurrences(of: ".e", with: ".0e")
        if s.hasSuffix(".") { s += "0" }
        guard let v = Double(s), v.isFinite else { return nil }
        return (digits > 15 ? FMath.digits15(v) : v, i)
    }

    @inline(__always) static func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
    @inline(__always) static func isLetter(_ b: UInt8) -> Bool { (b >= 65 && b <= 90) || (b >= 97 && b <= 122) }
    @inline(__always) static func isWord(_ b: UInt8) -> Bool {
        isLetter(b) || isDigit(b) || b == 95 || b == 46 || b == 36 || b == 92 || b == 63 || b >= 128
    }

    /// «$AB$12» с места `from`: угол и где кончился. За ним не должно быть продолжения слова.
    static func corner(_ p: Bytes, _ from: Int) -> (FCorner, Int)? {
        var c = FCorner(), i = from
        guard let next = columnPart(p, i, &c) else { return nil }
        i = next
        guard let end = rowPart(p, i, &c) else { return nil }
        if end < p.count, isWord(p[end]) || p[end] == 33 || p[end] == 40 { return nil }
        return (c, end)
    }

    private static func columnPart(_ p: Bytes, _ from: Int, _ c: inout FCorner) -> Int? {
        var i = from
        if i < p.count, p[i] == 36 { c.columnFixed = true; i += 1 }
        var n: Int32 = 0, count = 0
        while i < p.count, isLetter(p[i]) {
            count += 1
            if count > 3 { return nil }
            n = n * 26 + Int32((p[i] & 0xDF) - 64); i += 1
        }
        guard count > 0, n - 1 <= FRect.maxColumn else { return nil }
        c.column = n - 1
        return i
    }

    private static func rowPart(_ p: Bytes, _ from: Int, _ c: inout FCorner) -> Int? {
        var i = from
        if i < p.count, p[i] == 36 { c.rowFixed = true; i += 1 }
        var n: Int32 = 0, count = 0
        while i < p.count, isDigit(p[i]) {
            count += 1
            if count > 7 { return nil }
            n = n * 10 + Int32(p[i] - 48); i += 1
        }
        guard count > 0, n >= 1, n - 1 <= FRect.maxRow else { return nil }
        c.row = n - 1
        return i
    }

    private static func endsWord(_ p: Bytes, _ i: Int) -> Bool { i >= p.count || !(isWord(p[i]) || p[i] == 33 || p[i] == 40) }

    /// «A1», «A1:B2», «A:C», «1:3» — без имени листа.
    private static func reference(_ p: Bytes, _ from: Int) -> (FRefText, Int)? {
        if let (a, end) = corner(p, from) {
            if end < p.count, p[end] == 58, let (b, end2) = corner(p, end + 1) {
                return (FRefText(sheet: nil, shape: .area, a: a, b: b), end2)
            }
            // «A1 : A3» — тот же диапазон: Excel пробелы у двоеточия допускает. Раздельно это были две ссылки,
            // и удаление строки давало «#REF! : A2».
            var colon = end
            while colon < p.count, p[colon] == 32 { colon += 1 }
            if colon < p.count, p[colon] == 58 {
                var next = colon + 1
                while next < p.count, p[next] == 32 { next += 1 }
                if next > colon + 1 || colon > end, let (b, end2) = corner(p, next) {
                    return (FRefText(sheet: nil, shape: .area, a: a, b: b), end2)
                }
            }
            return (FRefText(sheet: nil, shape: .cell, a: a, b: a), end)
        }
        var a = FCorner(), b = FCorner()
        if let m = columnPart(p, from, &a), m < p.count, p[m] == 58, let e = columnPart(p, m + 1, &b), endsWord(p, e) {
            return (FRefText(sheet: nil, shape: .columns, a: a, b: b), e)
        }
        return rowRange(p, from)
    }

    private static func rowRange(_ p: Bytes, _ from: Int) -> (FRefText, Int)? {
        var a = FCorner(), b = FCorner()
        guard let m = rowPart(p, from, &a), m < p.count, p[m] == 58, let e = rowPart(p, m + 1, &b), endsWord(p, e) else { return nil }
        return (FRefText(sheet: nil, shape: .rows, a: a, b: b), e)
    }

    /// Что стоит после «Лист!».
    private static func afterSheet(_ p: Bytes, _ sheet: String, _ from: Int, _ style: FLexStyle) -> (FToken.Kind, Int) {
        // «[1]Лист» — ячейка из другого файла: чужих файлов не открываем.
        if sheet.contains("[") { return (.other, from) }
        if let (r, end) = reference(p, from) {
            var r = r
            r.sheet = sheet
            return (.ref(r), end)
        }
        if from < p.count, p[from] == 35, let (e, end) = errorLiteral(p, from, style) { return (.error(e), end) }
        if style.typed, let (r, end) = cyrillicReference(p, from) {
            var r = r
            r.sheet = sheet
            return (.ref(r), end)
        }
        return (.other, from)
    }

    private static func word(_ p: Bytes, _ from: Int, _ style: FLexStyle) -> (FToken.Kind, Int) {
        if p[from] < 128, let (r, end) = reference(p, from) { return (.ref(r), end) }
        var i = from
        while i < p.count, isWord(p[i]) {
            if p[i] == 0xC2, i + 1 < p.count, p[i + 1] == 0xA0 { break }
            i += 1
        }
        if i < p.count, p[i] == 33 { return afterSheet(p, slice(p, from, i), i + 1, style) }
        var paren = i
        if style.typed { while paren < p.count, p[paren] == 32 { paren += 1 } }
        let name = slice(p, from, i)
        if paren < p.count, p[paren] == 40 { return (.function(name), paren) }
        if style.typed, let (r, end) = cyrillicReference(p, from) { return (.ref(r), end) }
        let upper = name.uppercased()
        if upper == "TRUE" || (style.typed && upper == "ИСТИНА") { return (.bool(true), i) }
        if upper == "FALSE" || (style.typed && upper == "ЛОЖЬ") { return (.bool(false), i) }
        return (.name(name), i)
    }

    /// «А1:С5» русскими буквами, похожими на латинские: человек не видит разницы.
    private static func cyrillicReference(_ p: Bytes, _ from: Int) -> (FRefText, Int)? {
        var i = from
        var latin: [UInt8] = []
        while i < p.count {
            if p[i] >= 128, i + 1 < p.count {
                guard let l = FNames.lookalike[UInt16(p[i]) << 8 | UInt16(p[i + 1])] else { return nil }
                latin.append(l); i += 2
            } else if isWord(p[i]) || p[i] == 58 { latin.append(p[i]); i += 1 } else { break }
        }
        return latin.withUnsafeBufferPointer { q in
            guard let (r, end) = reference(q, 0), end == q.count else { return nil }
            return (r, i)
        }
    }
}
