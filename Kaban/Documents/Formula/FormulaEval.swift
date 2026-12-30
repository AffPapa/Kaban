import Foundation

/// Действия и приведение значений. `array: true` — внутри функций, которым отдают целые диапазоны: «СУММПРОИЗВ((A1:A9="x")*B1:B9)».
extension FPass {
    func eval(_ node: FNode, array: Bool) -> FVal {
        switch node {
        case .value(let v): return v
        case .ref(let r): return r.isCell ? cell(r.sheet, r.r1, r.c1) : .range(r)
        case .chain(let first, let steps):
            var left = eval(first, array: array)
            if !array { left = settle(left) }
            for step in steps {
                var right = eval(step.node, array: array)
                if array, isMany(left) || isMany(right) {
                    left = spread([left, right]) { self.operate(step.op, $0[0], $0[1]) }
                } else {
                    if !array { right = settle(right) }
                    left = operate(step.op, left, right)
                }
                guard charge(1) else { return .error(.num) }
            }
            return left
        case .negate(let inner):
            return unary(eval(inner, array: array), array) { .number(-$0) }
        case .percent(let count, let inner):
            return unary(eval(inner, array: array), array) { n in
                var n = n
                for _ in 0..<count { n /= 100 }
                return .number(n)
            }
        case .call(let f, let args): return call(f, args, array)
        case .missing: return .empty
        case .unknown: sawUnknown = true; return .error(.name)
        }
    }

    private func unary(_ v: FVal, _ array: Bool, _ body: @escaping (Double) -> FVal) -> FVal {
        func one(_ v: FVal) -> FVal {
            var e: FErr?
            let n = number(v, &e)
            return e.map { .error($0) } ?? body(n)
        }
        return array && isMany(v) ? spread([v]) { one($0[0]) } : one(settle(v))
    }

    func isMany(_ v: FVal) -> Bool {
        switch v {
        case .range, .array: return true
        default: return false
        }
    }

    /// Одно значение из диапазона или массива: ячейка в той же строке или столбце, у массива — первая.
    func settle(_ v: FVal) -> FVal {
        switch v {
        case .range(let r):
            if r.isCell { return cell(r.sheet, r.r1, r.c1) }
            let at = formulas[current]
            if r.c1 == r.c2, at.row >= r.r1, at.row <= r.r2 { return cell(r.sheet, at.row, r.c1) }
            if r.r1 == r.r2, at.column >= r.c1, at.column <= r.c2 { return cell(r.sheet, r.r1, at.column) }
            return .error(.value)
        case .array(.matrix(let m)): return m.values.first ?? .error(.value)
        default: return v
        }
    }

    /// Прямоугольник значений из чего угодно.
    func matrix(_ v: FVal) -> FMatrix? {
        switch v {
        case .array(.matrix(let m)): return m
        case .range(let whole):
            let r = clipped(whole)
            guard r.rows * r.columns <= 5_000_000, charge(r.rows * r.columns) else { return nil }
            var m = FMatrix(rows: r.rows, columns: r.columns, values: [FVal](repeating: .empty, count: r.rows * r.columns))
            scan(r) { row, column, v in
                m.values[Int(row - r.r1) * m.columns + Int(column - r.c1)] = v
                return true
            }
            return m
        default: return FMatrix(rows: 1, columns: 1, values: [v])
        }
    }

    /// Действие над каждой парой ячеек; строка, столбец и одно значение растягиваются.
    func spread(_ parts: [FVal], _ body: ([FVal]) -> FVal) -> FVal {
        var ms: [FMatrix] = []
        for p in parts { guard let m = matrix(p) else { return .error(.num) }; ms.append(m) }
        let rows = ms.map(\.rows).max() ?? 1, columns = ms.map(\.columns).max() ?? 1
        guard rows * columns <= 5_000_000, charge(rows * columns) else { return .error(.num) }
        var out: [FVal] = []
        out.reserveCapacity(rows * columns)
        for r in 0..<rows {
            for c in 0..<columns {
                out.append(body(ms.map { m in
                    let y = m.rows == 1 ? 0 : r, x = m.columns == 1 ? 0 : c
                    return y < m.rows && x < m.columns ? m[y, x] : .error(.na)
                }))
            }
        }
        return .matrix(FMatrix(rows: rows, columns: columns, values: out))
    }

    // MARK: Действия

    func operate(_ op: FOp, _ a: FVal, _ b: FVal) -> FVal {
        if case .number(let x) = a, case .number(let y) = b { return arithmetic(op, x, y) }
        if case .error = a { return a }
        if case .error = b { return b }
        switch op {
        case .concat:
            var e: FErr?
            let s = text(a, &e), t = text(b, &e)
            if let e { return .error(e) }
            return joined(s, t)
        case .less, .lessEqual, .greater, .greaterEqual, .equal, .notEqual:
            if op == .equal || op == .notEqual, case .text(let s) = a, case .text(let t) = b { return .bool(FPass.sameText(s, t) == (op == .equal)) }
            return .bool(FPass.holds(op, FPass.compare(a, b)))
        default:
            var e: FErr?
            let x = number(a, &e), y = number(b, &e)
            if let e { return .error(e) }
            return arithmetic(op, x, y)
        }
    }

    func joined(_ s: String, _ t: String) -> FVal {
        guard s.utf16.count + t.utf16.count <= FText.maxLength else { return .error(.value) }
        charge((s.utf8.count + t.utf8.count) >> 4)
        return .text(s + t)
    }

    static func holds(_ op: FOp, _ c: Int) -> Bool {
        switch op {
        case .less: return c < 0
        case .lessEqual: return c <= 0
        case .greater: return c > 0
        case .greaterEqual: return c >= 0
        case .equal: return c == 0
        default: return c != 0
        }
    }

    private func arithmetic(_ op: FOp, _ x: Double, _ y: Double) -> FVal {
        switch op {
        case .plus: return .finite(FMath.add(x, y))
        case .minus: return .finite(FMath.add(x, -y))
        case .times: return .finite(x * y)
        case .divide: return y == 0 ? .error(.div0) : .finite(x / y)
        case .power: return FPass.power(x, y)
        case .concat: return joined(FText.string(x, russian: russian), FText.string(y, russian: russian))
        case .percent: return .number(x)
        default: return .bool(FPass.holds(op, FMath.same(x, y) ? 0 : (x < y ? -1 : 1)))
        }
    }

    static func power(_ x: Double, _ y: Double) -> FVal {
        if x == 0 { return y == 0 ? .error(.num) : (y < 0 ? .error(.div0) : .number(0)) }
        return .finite(pow(x, y))
    }

    /// Порядок Excel: числа, затем текст, затем ЛОЖЬ и ИСТИНА. Пустая ячейка подстраивается под соседа.
    static func compare(_ a: FVal, _ b: FVal) -> Int {
        switch (a, b) {
        case (.number(let x), .number(let y)): return FMath.same(x, y) ? 0 : (x < y ? -1 : 1)
        case (.text(let x), .text(let y)): return compareText(x, y)
        case (.bool(let x), .bool(let y)): return x == y ? 0 : (y ? -1 : 1)
        case (.empty, .empty): return 0
        case (.empty, .text(let y)): return y.isEmpty ? 0 : -1
        case (.text(let x), .empty): return x.isEmpty ? 0 : 1
        case (.empty, .number(let y)): return y == 0 ? 0 : (y > 0 ? -1 : 1)
        case (.number(let x), .empty): return x == 0 ? 0 : (x > 0 ? 1 : -1)
        case (.empty, .bool(let y)): return y ? -1 : 0
        case (.bool(let x), .empty): return x ? 1 : 0
        default: return rank(a) < rank(b) ? -1 : 1
        }
    }

    static func rank(_ v: FVal) -> Int {
        switch v {
        case .empty: return 0
        case .number: return 1
        case .text: return 2
        case .bool: return 3
        default: return 4
        }
    }

    static func sameText(_ a: String, _ b: String) -> Bool { a == b || a.lowercased() == b.lowercased() }

    static func compareText(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        return a.compare(b, options: [.caseInsensitive], locale: order).rawValue
    }
    /// Порядок букв один и тот же на любом Mac: «ё» рядом с «е», латиница перед кириллицей.
    private static let order = Locale(identifier: "ru_RU")

    // MARK: Приведение

    /// Число для действия: текст «5» годится, «abc» — `#VALUE!`. Первая встреченная ошибка остаётся в `e`.
    func number(_ v: FVal, _ e: inout FErr?) -> Double {
        switch v {
        case .number(let n): return n
        case .empty: return 0
        case .bool(let b): return b ? 1 : 0
        case .text(let s):
            if let n = FText.number(s, russian: russian) { return n }
            if e == nil { e = .value }
            return 0
        case .error(let x): if e == nil { e = x }; return 0
        case .range, .array: return number(settle(v), &e)
        }
    }

    func text(_ v: FVal, _ e: inout FErr?) -> String {
        switch v {
        case .text(let s): return s
        case .number(let n): return FText.string(n, russian: russian)
        case .empty: return ""
        case .bool(let b): return russian ? (b ? "ИСТИНА" : "ЛОЖЬ") : (b ? "TRUE" : "FALSE")
        case .error(let x): if e == nil { e = x }; return ""
        case .range, .array: return text(settle(v), &e)
        }
    }

    func truth(_ v: FVal, _ e: inout FErr?) -> Bool {
        switch v {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .empty: return false
        case .text(let s):
            switch s.uppercased() {
            case "TRUE", "ИСТИНА": return true
            case "FALSE", "ЛОЖЬ": return false
            default: if e == nil { e = .value }; return false
            }
        case .error(let x): if e == nil { e = x }; return false
        case .range, .array: return truth(settle(v), &e)
        }
    }
}
