import Foundation

/// Условие СУММЕСЛИ, СЧЁТЕСЛИ и родственных: «>10», «*слово*», «<>», 5.
struct FCriterion {
    enum Kind {
        case number(FOp, Double)
        case bool(FOp, Bool)
        case error(FOp, FErr)
        /// Сравнение текста целиком (строчными).
        case text(FOp, String)
        case pattern(Bool, FText.Pattern)
        /// «» — пустые ячейки и пустой текст; «=» — только пустые; «<>» — всё, кроме пустых.
        case blankOrEmpty, blank, notBlank
    }
    let kind: Kind
    let russian: Bool

    init(_ v: FVal, russian: Bool) {
        self.russian = russian
        switch v {
        case .number(let n): kind = .number(.equal, n)
        case .bool(let b): kind = .bool(.equal, b)
        case .error(let e): kind = .error(.equal, e)
        case .text(let s): kind = FCriterion.read(s, russian)
        // Ссылка на пустую ячейку — это ноль.
        default: kind = .number(.equal, 0)
        }
    }

    private static func read(_ s: String, _ russian: Bool) -> Kind {
        if s.isEmpty { return .blankOrEmpty }
        var op = FOp.equal, rest = Substring(s), explicit = true
        if s.hasPrefix("<>") { op = .notEqual; rest = rest.dropFirst(2) }
        else if s.hasPrefix("<=") { op = .lessEqual; rest = rest.dropFirst(2) }
        else if s.hasPrefix(">=") { op = .greaterEqual; rest = rest.dropFirst(2) }
        else if s.hasPrefix("<") { op = .less; rest = rest.dropFirst() }
        else if s.hasPrefix(">") { op = .greater; rest = rest.dropFirst() }
        else if s.hasPrefix("=") { rest = rest.dropFirst() } else { explicit = false }
        let body = String(rest)
        if body.isEmpty, explicit {
            switch op {
            case .equal: return .blank
            case .notEqual: return .notBlank
            default: return .text(op, "")
            }
        }
        if let n = FText.number(body, russian: russian) { return .number(op, n) }
        switch body.uppercased() {
        case "TRUE", "ИСТИНА": return .bool(op, true)
        case "FALSE", "ЛОЖЬ": return .bool(op, false)
        default: break
        }
        if body.hasPrefix("#"), let e = FErr(rawValue: body.uppercased()) { return .error(op, e) }
        let low = body.lowercased()
        if op == .equal || op == .notEqual, FText.hasWildcard(low) { return .pattern(op == .equal, FText.Pattern(low)) }
        return .text(op, low)
    }

    /// Подходят ли пустые ячейки: тогда надо смотреть и на незанятые места.
    var takesBlank: Bool { matches(.empty) }

    /// Ключ для готового указателя, если условие — простое равенство.
    var key: FCaches.Key? {
        switch kind {
        case .number(.equal, let n): return .number(FMath.key(n))
        case .text(.equal, let s): return .text(s)
        case .bool(.equal, let b): return .bool(b)
        default: return nil
        }
    }

    func matches(_ v: FVal) -> Bool {
        switch kind {
        case .blankOrEmpty: if case .text(let s) = v { return s.isEmpty }; return v.isEmpty
        case .blank: return v.isEmpty
        case .notBlank: return !v.isEmpty
        case .number(let op, let n):
            if case .number(let x) = v { return FPass.holds(op, FMath.same(x, n) ? 0 : (x < n ? -1 : 1)) }
            // Текст «5» для «=5» — та же пятёрка; для «больше» и «меньше» текст не годится.
            if op == .equal || op == .notEqual {
                var same = false
                if case .text(let s) = v { same = FText.number(s, russian: russian) == n }
                return same == (op == .equal)
            }
            return false
        case .bool(let op, let b):
            if case .bool(let x) = v { return FPass.holds(op, x == b ? 0 : (b ? -1 : 1)) }
            return op == .notEqual
        case .error(let op, let e): return (v.error == e) == (op == .equal)
        case .text(let op, let s):
            guard case .text(let x) = v else { return op == .notEqual }
            if op == .equal || op == .notEqual { return (x.lowercased() == s) == (op == .equal) }
            return FPass.holds(op, FPass.compareText(x, s))
        case .pattern(let wanted, let p):
            guard case .text(let x) = v else { return !wanted }
            return p.matches(Array(x.lowercased())) == wanted
        }
    }
}

/// Указатели «значение → места» на время одного пересчёта: к моменту чтения все ячейки диапазона уже посчитаны и не меняются.
/// Без них десять тысяч ВПР по десяти тысячам строк — сто миллионов сравнений.
final class FCaches {
    enum Key: Hashable { case number(Double), text(String), bool(Bool) }
    struct TypedRect: Hashable { var rect: FRect; var rank: Int }
    var asked: [FRect: Int] = [:]
    var places: [FRect: [Key: [Int32]]] = [:]
    var sorted: [TypedRect: [Int32]] = [:]
}

extension FPass {
    static func key(_ v: FVal) -> FCaches.Key? {
        switch v {
        case .number(let n): return .number(FMath.key(n))
        case .text(let s): return .text(s.lowercased())
        case .bool(let b): return .bool(b)
        default: return nil
        }
    }

    /// Места значения в диапазоне (номер по порядку: строка × ширина + столбец) или nil, если указателя пока нет.
    /// Заводится со второго обращения к тому же диапазону.
    func places(_ r: FRect, _ key: FCaches.Key) -> [Int32]? {
        if let index = caches.places[r] { return index[key] ?? [] }
        let n = caches.asked[r, default: 0] + 1
        caches.asked[r] = n
        guard n >= 2, r.rows * r.columns >= 32, r.rows * r.columns < Int(Int32.max) else { return nil }
        var index: [FCaches.Key: [Int32]] = [:]
        scan(r) { row, column, v in
            let at = Int32(Int(row - r.r1) * r.columns + Int(column - r.c1))
            if let k = FPass.key(v) { index[k, default: []].append(at) }
            if case .text(let s) = v, let x = FText.number(s, russian: russian) { index[.number(FMath.key(x)), default: []].append(at) }
            return true
        }
        caches.places[r] = index
        return index[key] ?? []
    }

    /// Пройти по местам, где выполнены все условия. `body` — строка и столбец от угла диапазона.
    /// Возвращает, сколько ещё подходящих пустых мест лежит за занятой частью книги; ошибка — размеры не совпали.
    func filter(_ rects: [FRect], _ tests: [FCriterion], reach: FRect?, _ body: (Int32, Int32) -> Void) -> Int? {
        let first = rects[0]
        for r in rects where r.rows != first.rows || r.columns != first.columns { return nil }
        func passes(_ dr: Int32, _ dc: Int32, _ skip: Int) -> Bool {
            for k in rects.indices where k != skip {
                if !tests[k].matches(cell(rects[k].sheet, rects[k].r1 + dr, rects[k].c1 + dc)) { return false }
            }
            return true
        }
        // Простое равенство — по указателю.
        for k in rects.indices {
            guard let key = tests[k].key, let list = places(rects[k], key) else { continue }
            charge(list.count * rects.count)
            for at in list where stop == .none {
                let dr = at / Int32(first.columns), dc = at % Int32(first.columns)
                // Место проверяем и по этому условию: ключ «5» нашёл и текст, и число.
                if passes(dr, dc, -1) { body(dr, dc) }
            }
            return 0
        }
        // Хотя бы одно условие не берёт пустые — хватит занятых ячеек этого диапазона.
        if let k = tests.indices.first(where: { !tests[$0].takesBlank }) {
            scan(rects[k]) { row, column, v in
                if tests[k].matches(v) {
                    let dr = row - rects[k].r1, dc = column - rects[k].c1
                    if rects.count == 1 || passes(dr, dc, k) { body(dr, dc) }
                }
                return true
            }
            charge(first.rows > Int(usedRow) + 1 ? 0 : rects.count)
            return 0
        }
        // Все условия берут пустые: идём по всем местам занятой части.
        var rows = 0, columns = 0
        for r in rects + (reach.map { [$0] } ?? []) {
            rows = max(rows, Int(usedRow - r.r1) + 1); columns = max(columns, Int(usedColumn - r.c1) + 1)
        }
        rows = max(0, min(rows, first.rows)); columns = max(0, min(columns, first.columns))
        for dr in 0..<Int32(rows) {
            guard charge(columns * rects.count) else { return 0 }
            for dc in 0..<Int32(columns) where passes(dr, dc, -1) { body(dr, dc) }
        }
        return first.rows * first.columns - rows * columns
    }

    // MARK: Поиск

    /// Строка или столбец, в котором ищут.
    struct Line {
        var rect: FRect?
        var matrix: FMatrix?
        var count: Int
    }

    func line(_ v: FVal) -> Line? {
        switch v {
        case .range(let r):
            guard r.rows == 1 || r.columns == 1 else { return nil }
            return Line(rect: r, matrix: nil, count: max(r.rows, r.columns))
        case .array(.matrix(let m)):
            guard m.rows == 1 || m.columns == 1 else { return nil }
            return Line(rect: nil, matrix: m, count: m.values.count)
        default: return Line(rect: nil, matrix: FMatrix(rows: 1, columns: 1, values: [v]), count: 1)
        }
    }

    func at(_ l: Line, _ k: Int) -> FVal {
        if let m = l.matrix { return m.values[k] }
        guard let r = l.rect else { return .empty }
        return r.columns == 1 ? cell(r.sheet, r.r1 + Int32(k), r.c1) : cell(r.sheet, r.r1, r.c1 + Int32(k))
    }

    /// Занятые места по порядку.
    private func each(_ l: Line, _ body: (Int, FVal) -> Bool) {
        if let r = l.rect {
            scan(r) { row, column, v in body(Int(row - r.r1) + Int(column - r.c1), v) }
        } else if let m = l.matrix {
            charge(m.values.count)
            for (k, v) in m.values.enumerated() where !body(k, v) { return }
        }
    }

    /// Первое (или последнее) незанятое место ряда — для ПРОСМОТРX с пропущенным искомым значением.
    func blank(_ l: Line, last: Bool) -> Int? {
        var next = 0, found: Int?
        each(l) { k, v in
            if k > next, found == nil || last { found = last ? k - 1 : next }
            if case .empty = v, found == nil || last { found = k }
            next = k + 1
            return last || found == nil
        }
        if next < l.count, found == nil || last { found = last ? l.count - 1 : next }
        return found
    }

    /// Точное совпадение: первое (или последнее) место с нуля.
    func exact(_ l: Line, _ wanted: FVal, wildcard: Bool, last: Bool = false) -> Int? {
        var wanted = wanted
        if case .empty = wanted { wanted = .number(0) }
        if wildcard, case .text(let s) = wanted, FText.hasWildcard(s) {
            let p = FText.Pattern(s.lowercased())
            var found: Int?
            each(l) { k, v in
                guard case .text(let x) = v, p.matches(Array(x.lowercased())) else { return true }
                found = k
                return last
            }
            return found
        }
        guard let key = FPass.key(wanted) else { return nil }
        if let r = l.rect, let list = places(r, key) {
            // Среди мест могут быть тексты, похожие на число: они не подходят.
            let ok = { (k: Int32) in FPass.key(self.at(l, Int(k))) == key }
            return (last ? list.last(where: ok) : list.first(where: ok)).map(Int.init)
        }
        var found: Int?
        each(l) { k, v in
            guard FPass.rank(v) == FPass.rank(wanted), FPass.key(v) == key else { return true }
            found = k
            return last
        }
        return found
    }

    /// Последнее место, где значение не больше искомого; ряд должен идти по возрастанию.
    func nearest(_ l: Line, _ wanted: FVal) -> Int? {
        var wanted = wanted
        if case .empty = wanted { wanted = .number(0) }
        let rank = FPass.rank(wanted)
        // Пустые места и значения другого рода Excel пропускает.
        let same: [Int32]
        if let r = l.rect, let known = caches.sorted[FCaches.TypedRect(rect: r, rank: rank)] { same = known } else {
            var list: [Int32] = []
            each(l) { k, v in if FPass.rank(v) == rank { list.append(Int32(k)) }; return true }
            if let r = l.rect { caches.sorted[FCaches.TypedRect(rect: r, rank: rank)] = list }
            same = list
        }
        var lo = 0, hi = same.count
        while lo < hi {
            let m = (lo + hi) / 2
            if FPass.compare(at(l, Int(same[m])), wanted) <= 0 { lo = m + 1 } else { hi = m }
        }
        return lo == 0 ? nil : Int(same[lo - 1])
    }

    /// ПОИСКПОЗ с −1: ряд по убыванию, наименьшее значение не меньше искомого.
    func descending(_ l: Line, _ wanted: FVal) -> Int? {
        let rank = FPass.rank(wanted)
        var best: Int?
        each(l) { k, v in
            guard FPass.rank(v) == rank else { return true }
            let c = FPass.compare(v, wanted)
            if c < 0 { return false }
            best = k
            return c != 0
        }
        return best
    }

    /// Ближайшее меньшее или большее в ряду без порядка — для ПРОСМОТРX.
    func closest(_ l: Line, _ wanted: FVal, smaller: Bool, last: Bool) -> Int? {
        let rank = FPass.rank(wanted)
        var best: Int?, value = FVal.empty
        each(l) { k, v in
            guard FPass.rank(v) == rank, smaller ? FPass.compare(v, wanted) < 0 : FPass.compare(v, wanted) > 0 else { return true }
            let c = best == nil ? 1 : (smaller ? FPass.compare(v, value) : FPass.compare(value, v))
            if c > 0 || (c == 0 && last) { best = k; value = v }
            return true
        }
        return best
    }
}
