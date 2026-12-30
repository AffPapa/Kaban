import Foundation

/// Запись формулы в файле .xlsx: разбор на куски ради сдвига общих формул, приставок новых функций, переименованных
/// листов и проверки перед записью. Считает формулы `DocFormula`, здесь только текст.
enum DocXlsxFormula {
    enum Token: Equatable {
        /// `column` или `row` нет — это целая строка или целый столбец («A:A», «1:3»).
        case ref(column: Int?, absColumn: Bool, row: Int?, absRow: Bool)
        case sheet(String), function(String), name(String)
        /// Число, строка в кавычках, «#REF!», набор в фигурных скобках — как написано.
        case literal(String)
        case op(String)
        case space(String)
        /// То, чего в формуле Excel без других частей файла быть не может: «[1]», «Таблица[Столбец]», «|».
        case alien(String)
    }

    static let maxRow = 1_048_576, maxColumn = 16_384

    // MARK: Куски

    static func tokens(_ formula: String) -> [Token] {
        let u = Array(formula.unicodeScalars)
        var out: [Token] = []
        var i = 0
        func text(_ a: Int, _ b: Int) -> String { var s = String.UnicodeScalarView(); s.append(contentsOf: u[a..<b]); return String(s) }
        func isWord(_ s: Unicode.Scalar) -> Bool {
            s == "_" || s == "." || s == "$" || s == "\\" || s == "?" || s.properties.isAlphabetic || (s.value >= 48 && s.value <= 57)
        }
        while i < u.count {
            let c = u[i], start = i
            switch c {
            case "\"":
                i += 1
                var closed = false
                while i < u.count {
                    if u[i] == "\"" {
                        if i + 1 < u.count, u[i + 1] == "\"" { i += 2; continue }
                        closed = true; i += 1; break
                    }
                    i += 1
                }
                out.append(closed ? .literal(text(start, i)) : .alien(text(start, i)))
            case "'":
                i += 1
                var name = String.UnicodeScalarView(), closed = false
                while i < u.count {
                    if u[i] == "'" {
                        if i + 1 < u.count, u[i + 1] == "'" { name.append("'"); i += 2; continue }
                        closed = true; i += 1; break
                    }
                    name.append(u[i]); i += 1
                }
                if closed, i < u.count, u[i] == "!", !name.contains("[") {
                    i += 1
                    out.append(.sheet(String(name)))
                } else {
                    out.append(.alien(text(start, i)))
                }
            case "{":
                var quoted = false
                while i < u.count { if u[i] == "\"" { quoted.toggle() }; i += 1; if u[i - 1] == "}", !quoted { break } }
                out.append(u[i - 1] == "}" ? .literal(text(start, i)) : .alien(text(start, i)))
            case "#":
                let rest = text(i, min(u.count, i + 14))
                if let e = errors.first(where: rest.hasPrefix) { i += e.unicodeScalars.count; out.append(.literal(e)) } else { i += 1; out.append(.alien("#")) }
            case " ", "\n", "\r", "\t":
                while i < u.count, " \n\r\t".unicodeScalars.contains(u[i]) { i += 1 }
                out.append(.space(text(start, i)))
            case "<", ">":
                i += 1
                if i < u.count, u[i] == "=" || (c == "<" && u[i] == ">") { i += 1 }
                out.append(.op(text(start, i)))
            case "+", "-", "*", "/", "^", "&", "=", "(", ")", ",", ":", "%":
                i += 1
                out.append(.op(String(Character(c))))
            case "0"..."9", ".":
                while i < u.count, (u[i].value >= 48 && u[i].value <= 57) || u[i] == "." { i += 1 }
                if i + 1 < u.count, u[i] == "E" || u[i] == "e" {
                    let k = u[i + 1] == "+" || u[i + 1] == "-" ? i + 2 : i + 1
                    if k < u.count, u[k].value >= 48, u[k].value <= 57 {
                        i = k
                        while i < u.count, u[i].value >= 48, u[i].value <= 57 { i += 1 }
                    }
                }
                out.append(.literal(text(start, i)))
            default:
                guard isWord(c) else { i += 1; out.append(.alien(String(Character(c)))); continue }
                while i < u.count, isWord(u[i]) { i += 1 }
                let word = text(start, i)
                if i < u.count, u[i] == "!" {
                    i += 1
                    out.append(.sheet(word))
                } else if i < u.count, u[i] == "(" {
                    out.append(.function(word))
                } else {
                    out.append(cell(word) ?? .name(word))
                }
            }
        }
        // «A:C» и «1:3»: по отдельности это имя и число, вместе — целые столбцы и строки.
        var k = 0
        while k + 2 < out.count {
            if out[k + 1] == .op(":"), let a = line(out[k]), let b = line(out[k + 2]) {
                if case .ref(let c1, _, _, _) = a, case .ref(let c2, _, _, _) = b, (c1 == nil) == (c2 == nil) { out[k] = a; out[k + 2] = b; k += 2 }
            }
            k += 1
        }
        return out
    }

    private static let errors = ["#DIV/0!", "#GETTING_DATA", "#NAME?", "#NULL!", "#NUM!", "#N/A", "#REF!", "#VALUE!", "#SPILL!", "#CALC!"]

    private static func split(_ word: String) -> (absColumn: Bool, letters: Substring, absRow: Bool, digits: Substring)? {
        var s = Substring(word)
        var first = false, second = false
        if s.first == "$" { first = true; s = s.dropFirst() }
        let letters = s.prefix { $0.isASCII && $0.isLetter }
        s = s.dropFirst(letters.count)
        if s.first == "$" { second = true; s = s.dropFirst() }
        guard letters.count <= 3, s.count <= 7, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return (first, letters, second, s)
    }

    private static func cell(_ word: String) -> Token? {
        guard let p = split(word), !p.letters.isEmpty, let row = Int(p.digits), row >= 1, row <= maxRow,
              let c = XlsxReader.column(String(p.letters)), c < maxColumn else { return nil }
        return .ref(column: c, absColumn: p.absColumn, row: row - 1, absRow: p.absRow)
    }

    private static func line(_ t: Token) -> Token? {
        let word: String
        switch t {
        case .name(let s), .literal(let s): word = s
        default: return nil
        }
        guard let p = split(word) else { return nil }
        if p.digits.isEmpty, !p.letters.isEmpty, !p.absRow, let c = XlsxReader.column(String(p.letters)), c < maxColumn {
            return .ref(column: c, absColumn: p.absColumn, row: nil, absRow: false)
        }
        if p.letters.isEmpty, !p.absRow || !p.absColumn, let r = Int(p.digits), r >= 1, r <= maxRow {
            return .ref(column: nil, absColumn: false, row: r - 1, absRow: p.absColumn || p.absRow)
        }
        return nil
    }

    static func text(_ tokens: [Token]) -> String {
        var s = ""
        for t in tokens {
            switch t {
            case .ref(let c, let ac, let r, let ar):
                if let c { s += (ac ? "$" : "") + DocShow.column(c) }
                if let r { s += (ar ? "$" : "") + String(r + 1) }
            case .sheet(let n): s += quoted(n) + "!"
            case .function(let x), .name(let x), .literal(let x), .op(let x), .space(let x), .alien(let x): s += x
            }
        }
        return s
    }

    /// Имя листа в формуле: простое — как есть, остальное — в апострофах.
    private static func quoted(_ name: String) -> String {
        let simple = name.unicodeScalars.allSatisfy { $0 == "_" || $0.properties.isAlphabetic || ($0.value >= 48 && $0.value <= 57) }
            && !(name.unicodeScalars.first.map { $0.value >= 48 && $0.value <= 57 } ?? true) && split(name) == nil
        return simple ? name : "'" + name.replacingOccurrences(of: "'", with: "''") + "'"
    }

    // MARK: Чтение

    /// Общая формула: первая ячейка держит запись, остальные — её же со сдвигом. nil — ссылка ушла за край листа.
    static func shift(_ tokens: [Token], rows: Int, columns: Int) -> [Token]? {
        var out = tokens
        for (i, t) in tokens.enumerated() {
            guard case .ref(let c, let ac, let r, let ar) = t else { continue }
            let nc = c.map { ac ? $0 : $0 + columns }, nr = r.map { ar ? $0 : $0 + rows }
            if let nc, nc < 0 || nc >= maxColumn { return nil }
            if let nr, nr < 0 || nr >= maxRow { return nil }
            out[i] = .ref(column: nc, absColumn: ac, row: nr, absRow: ar)
        }
        return out
    }

    enum Unusable { case otherFile, table, google, name }

    /// Подставить имена диапазонов; приставки новых функций (`_xlfn.`) остаются, как в файле. `problem` — почему формулу нельзя оставить:
    /// без других частей файла (их мы не храним) она сломалась бы, поэтому остаётся сохранённый итог.
    static func adopt(_ tokens: [Token], names: [String: String]) -> (tokens: [Token], problem: Unusable?) {
        adopt(tokens, names: Names(names))
    }

    /// Имена диапазонов листа. Определение разбирается один раз, при первой встрече, а не на каждое появление имени.
    final class Names {
        private let texts: [String: String]
        private var bodies: [String: [Token]?] = [:]
        init(_ texts: [String: String]) { self.texts = texts }

        var isEmpty: Bool { texts.isEmpty }
        /// Куски определения. Имени нет — nil; есть, но подставить его нельзя (не неподвижный диапазон, длиннее формулы) — `.some(nil)`.
        func body(_ name: String) -> [Token]?? {
            if let known = bodies[name] { return .some(known) }
            guard let text = texts[name] else { return nil }
            var body: [Token]?
            if text.utf16.count <= DocXlsxFormula.maxAdopted {
                let t = DocXlsxFormula.tokens(text)
                let fixed = t.allSatisfy {
                    switch $0 {
                    case .ref(let c, let ac, let r, let ar): (c == nil || ac) && (r == nil || ar)
                    case .sheet, .op(":"): true
                    default: false
                    }
                }
                if fixed, !t.isEmpty { body = t }
            }
            bodies[name] = body
            return .some(body)
        }
    }

    /// Предел длины формулы в Excel — 8192 знака: больше кусков подстановка имён добавить не может.
    static let maxAdopted = 8192

    static func adopt(_ tokens: [Token], names: Names) -> (tokens: [Token], problem: Unusable?) {
        var out: [Token] = []
        var added = 0
        for (i, t) in tokens.enumerated() {
            switch t {
            case .alien(let s):
                return (tokens, s.contains("[") && !isTable(tokens, i) ? .otherFile : .table)
            case .function(let f):
                if f.contains("__xludf.") { return (tokens, .google) }
                out.append(t)
            case .name(let n):
                guard !names.isEmpty, let found = names.body(n.lowercased()) else { out.append(t); continue }
                if i > 0, case .sheet = tokens[i - 1] { return (tokens, .name) }
                // Короткое имя с длинным определением, повторённое тысячи раз, раздуло бы формулу до гигабайтов.
                guard let body = found, added + body.count <= maxAdopted else { return (tokens, .name) }
                added += body.count
                out += body
            default: out.append(t)
            }
        }
        return (out, nil)
    }

    /// Перед «[» стоит имя — это столбец «умной» таблицы; иначе — номер другого файла.
    private static func isTable(_ t: [Token], _ i: Int) -> Bool {
        guard i > 0 else { return false }
        if case .name = t[i - 1] { return true }
        return false
    }

    // MARK: Запись

    /// Запись для файла; nil — Excel счёл бы её порчей файла (незакрытая скобка, лист, которого нет, посторонний знак).
    static func forFile(_ formula: String, sheets: [String: String]) -> String? {
        guard formula.utf16.count <= 8000 else { return nil }
        var t = tokens(formula)
        guard isSound(t) else { return nil }
        for i in t.indices {
            if case .sheet(let n) = t[i] {
                guard let real = sheets[n.lowercased()] else { return nil }
                t[i] = .sheet(real)
            } else if case .function(let f) = t[i], newFunctions.contains(f.uppercased()) {
                let up = f.uppercased()
                t[i] = .function((up == "FILTER" || up == "SORT" ? "_xlfn._xlws." : "_xlfn.") + up)
            }
        }
        return text(t)
    }

    /// Правильно ли составлена формула: операнды и действия чередуются, скобки закрыты.
    static func isSound(_ tokens: [Token]) -> Bool {
        var needOperand = true, afterOpen = false, inFunction: [Bool] = []
        let t = tokens.filter { if case .space = $0 { false } else { true } }
        for (i, x) in t.enumerated() {
            let opened = afterOpen
            afterOpen = false
            switch x {
            case .alien: return false
            case .literal, .name, .ref:
                guard needOperand else { return false }
                needOperand = false
            case .sheet:
                guard needOperand, i + 1 < t.count else { return false }
                switch t[i + 1] {
                case .ref, .name, .literal("#REF!"): break
                default: return false
                }
            case .function:
                guard needOperand, i + 1 < t.count, t[i + 1] == .op("(") else { return false }
            case .space: break
            case .op(let o):
                switch o {
                case "(":
                    guard needOperand else { return false }
                    var call = false
                    if i > 0, case .function = t[i - 1] { call = true }
                    inFunction.append(call)
                    afterOpen = call
                case ")":
                    guard let call = inFunction.popLast(), !needOperand || (call && (opened || t[i - 1] == .op(","))) else { return false }
                    needOperand = false
                case ",":
                    guard let call = inFunction.last, call || !needOperand else { return false }
                    if needOperand, !opened, i > 0, t[i - 1] != .op(",") { return false }
                    needOperand = true
                case "+", "-": needOperand = true
                case "%": if needOperand { return false }
                default:
                    guard !needOperand else { return false }
                    needOperand = true
                }
            }
        }
        return !needOperand && inFunction.isEmpty
    }

    /// Функции моложе 2007 года: в файле они обязаны стоять с приставкой `_xlfn.`, иначе Excel покажет «#ИМЯ?».
    /// `DocFormula.parse` ставит её сам, здесь — запас для имён без неё; второй раз она не добавляется.
    static let newFunctions: Set<String> = [
        "IFS", "SWITCH", "MAXIFS", "MINIFS", "TEXTJOIN", "CONCAT", "XLOOKUP", "XMATCH", "FILTER", "SORT", "SORTBY", "UNIQUE", "SEQUENCE",
        "RANDARRAY", "DAYS", "IFNA", "XOR", "ISOWEEKNUM", "NUMBERVALUE", "UNICODE", "UNICHAR", "ISFORMULA", "FORMULATEXT", "SHEET", "SHEETS",
        "TEXTBEFORE", "TEXTAFTER", "TEXTSPLIT", "VSTACK", "HSTACK", "TOCOL", "TOROW", "TAKE", "DROP", "CHOOSECOLS", "CHOOSEROWS", "EXPAND",
        "WRAPCOLS", "WRAPROWS", "BASE", "DECIMAL", "ARABIC", "COMBINA", "PERMUTATIONA", "PDURATION", "RRI", "WEBSERVICE", "FILTERXML", "ENCODEURL",
        "IMAGE", "STDEV.S", "STDEV.P", "VAR.S", "VAR.P", "RANK.EQ", "RANK.AVG", "PERCENTILE.INC", "PERCENTILE.EXC", "QUARTILE.INC", "QUARTILE.EXC",
        "MODE.SNGL", "MODE.MULT", "FORECAST.LINEAR", "BITAND", "BITOR", "BITXOR", "BITLSHIFT", "BITRSHIFT",
        "PERCENTRANK.INC", "PERCENTRANK.EXC", "NORM.DIST", "NORM.INV", "NORM.S.DIST", "NORM.S.INV", "COVARIANCE.P", "COVARIANCE.S",
    ]
}
