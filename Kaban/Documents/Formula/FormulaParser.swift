import Foundation

/// Разобранная формула. Действия одного приоритета лежат цепочкой, а не лесенкой: «1+1+…» на восемь тысяч знаков
/// не углубляет ни разбор, ни расчёт.
indirect enum FNode: Sendable {
    struct Step: Sendable { var op: FOp; var node: FNode }
    case value(FVal)
    case ref(FRect)
    case negate(FNode)
    /// Сколько знаков «%» подряд.
    case percent(Int, FNode)
    case chain(FNode, [Step])
    case call(Fn, [FNode])
    /// Пропущенный аргумент: «ЕСЛИ(A1;;2)».
    case missing
    /// Незнакомая функция. Аргументы нужны только ради зависимостей.
    case unknown
}

struct FParsed: Sendable {
    var node: FNode
    /// Все ссылки формулы, в том числе внутри незнакомых функций.
    var refs: [FRect]
    /// Есть то, чего не считаем: функция, имя диапазона, таблица, другой файл.
    var hasUnknown: Bool
    /// TODAY, NOW: пересчитываются всегда.
    var volatile: Bool
}

struct FParser {
    /// Вложенность скобок и функций. В Excel предел — 64 функции друг в друге.
    static let maxDepth = 100
    static let maxLength = 32_768

    private var tokens: [FToken]
    private var i = 0
    private var depth = 0
    private let sheet: Int
    private let sheets: [String: Int]
    private var refs: [FRect] = []
    private var hasUnknown = false
    private var volatile = false

    /// nil — запись не разбирается. `sheets` — имена листов строчными → номер.
    static func parse(_ formula: String, sheet: Int, sheets: [String: Int], style: FLexStyle = .file) -> FParsed? {
        guard formula.utf8.count <= maxLength else { return nil }
        var p = FParser(tokens: FLexer.tokens(formula, style), sheet: sheet, sheets: sheets)
        guard let node = p.expression(), p.i == p.tokens.count else { return nil }
        return FParsed(node: node, refs: p.refs, hasUnknown: p.hasUnknown, volatile: p.volatile)
    }

    private init(tokens: [FToken], sheet: Int, sheets: [String: Int]) {
        self.tokens = tokens; self.sheet = sheet; self.sheets = sheets
    }

    private mutating func skipSpaces() {
        while i < tokens.count, case .space = tokens[i].kind { i += 1 }
    }

    private mutating func expression() -> FNode? {
        depth += 1
        defer { depth -= 1 }
        guard depth <= FParser.maxDepth, let first = operand() else { return nil }
        guard let op1 = binary() else { return first }
        // Одно действие — самый частый случай: без стопок.
        guard var right = operand() else { return nil }
        guard var next = binary() else { return .chain(first, [FNode.Step(op: op1, node: right)]) }
        var values = [Link(first: first)], ops = [op1]
        while true {
            values.append(Link(first: right))
            while let top = ops.last, top.rank >= next.rank { FParser.reduce(&values, &ops) }
            ops.append(next)
            guard let r = operand() else { return nil }
            right = r
            guard let n = binary() else { break }
            next = n
        }
        values.append(Link(first: right))
        while !ops.isEmpty { FParser.reduce(&values, &ops) }
        return values[0].node
    }

    /// Недособранная цепочка: дописывается на месте, без копий.
    private struct Link {
        var first: FNode
        var steps: [FNode.Step] = []
        var node: FNode { steps.isEmpty ? first : .chain(first, steps) }
    }

    private static func reduce(_ values: inout [Link], _ ops: inout [FOp]) {
        let right = values.removeLast().node, op = ops.removeLast(), k = values.count - 1
        if let head = values[k].steps.first, head.op.rank != op.rank { values[k] = Link(first: values[k].node) }
        values[k].steps.append(FNode.Step(op: op, node: right))
    }

    /// Знак действия между двумя величинами, если он здесь есть.
    private mutating func binary() -> FOp? {
        skipSpaces()
        guard i < tokens.count, case .op(let op) = tokens[i].kind, op != .percent else { return nil }
        i += 1
        return op
    }

    private mutating func operand() -> FNode? {
        var minuses = 0
        skipSpaces()
        while i < tokens.count, case .op(let op) = tokens[i].kind, op == .plus || op == .minus {
            if op == .minus { minuses += 1 }
            i += 1
            skipSpaces()
        }
        guard i < tokens.count else { return nil }
        let token = tokens[i]
        i += 1
        var node: FNode
        switch token.kind {
        case .number(let n): node = .value(.number(n))
        case .text(let t): node = .value(.text(t))
        case .bool(let b): node = .value(.bool(b))
        case .error(let e): node = .value(.error(e))
        case .ref(let r):
            var at = sheet
            if let name = r.sheet {
                // Листа с таким именем нет: ссылка сломана.
                guard let s = sheets[name.lowercased()] else { node = .value(.error(.ref)); break }
                at = s
            }
            let rect = r.rect(sheet: at)
            refs.append(rect)
            node = .ref(rect)
        case .open:
            guard let inner = expression() else { return nil }
            skipSpaces()
            guard i < tokens.count, case .close = tokens[i].kind else { return nil }
            i += 1
            node = inner
        case .openBrace:
            guard let m = matrix() else { return nil }
            node = .value(.matrix(m))
        case .function(let name):
            i += 1   // «(»
            guard let args = arguments() else { return nil }
            if let f = FNames.function(name) {
                guard let info = FNames.info[f], args.count >= info.min, args.count <= info.max else { return nil }
                if f == .TODAY || f == .NOW { volatile = true }
                // Диапазон сумм растягивается до размера диапазона условия: формула зависит и от ячеек, которых в записи нет.
                if f == .SUMIF || f == .AVERAGEIF, args.count > 2, case .ref(let r) = args[0], case .ref(let v) = args[2] {
                    let real = v.stretched(like: r)
                    if real != v { refs.append(real) }
                }
                node = .call(f, args)
            } else {
                hasUnknown = true
                node = .unknown
            }
        case .name:
            hasUnknown = true
            node = .unknown
        default: return nil
        }
        var percents = 0
        while true {
            skipSpaces()
            guard i < tokens.count, case .op(.percent) = tokens[i].kind else { break }
            percents += 1; i += 1
        }
        if percents > 0 { node = .percent(percents, node) }
        if minuses > 0 {
            // «--A1» делает из текста число, поэтому два минуса — не ничего.
            node = .negate(node)
            if minuses % 2 == 0 { node = .negate(node) }
        }
        return node
    }

    private mutating func arguments() -> [FNode]? {
        var out: [FNode] = []
        skipSpaces()
        if i < tokens.count, case .close = tokens[i].kind { i += 1; return out }
        while true {
            skipSpaces()
            guard i < tokens.count else { return nil }
            switch tokens[i].kind {
            case .comma: out.append(.missing); i += 1
                // «ЕСЛИ(A1;)» — последний аргумент тоже пропущен.
                skipSpaces()
                if i < tokens.count, case .close = tokens[i].kind { out.append(.missing); i += 1; return out }
                continue
            case .close: return nil
            default: break
            }
            guard let e = expression() else { return nil }
            out.append(e)
            skipSpaces()
            guard i < tokens.count else { return nil }
            switch tokens[i].kind {
            case .close: i += 1; return out
            case .comma:
                i += 1
                skipSpaces()
                if i < tokens.count, case .close = tokens[i].kind { out.append(.missing); i += 1; return out }
            default: return nil
            }
        }
    }

    /// «{1,2;3,4}»: запятая — следующий столбец, точка с запятой — следующая строка.
    private mutating func matrix() -> FMatrix? {
        var values: [FVal] = [], columns = 0, inRow = 0, rows = 1
        while i < tokens.count {
            skipSpaces()
            var minus = false
            if i < tokens.count, case .op(let op) = tokens[i].kind, op == .minus || op == .plus { minus = op == .minus; i += 1 }
            guard i < tokens.count else { return nil }
            switch tokens[i].kind {
            case .number(let n): values.append(.number(minus ? -n : n))
            case .text(let t) where !minus: values.append(.text(t))
            case .bool(let b) where !minus: values.append(.bool(b))
            case .error(let e) where !minus: values.append(.error(e))
            default: return nil
            }
            inRow += 1; i += 1
            skipSpaces()
            guard i < tokens.count else { return nil }
            switch tokens[i].kind {
            case .comma: i += 1
            case .semicolon, .closeBrace:
                if columns == 0 { columns = inRow }
                guard inRow == columns else { return nil }
                if case .closeBrace = tokens[i].kind { i += 1; return FMatrix(rows: rows, columns: columns, values: values) }
                inRow = 0; rows += 1; i += 1
            default: return nil
            }
        }
        return nil
    }
}
