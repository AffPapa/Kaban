import Foundation

/// Функции. Простые (одно значение на входе и выходе) — в `plain`, остальные берут диапазоны и считают нужное сами.
extension FPass {
    func call(_ f: Fn, _ args: [FNode], _ array: Bool) -> FVal {
        switch f {
        case .IF, .IFS, .IFERROR, .IFNA, .CHOOSE: return choice(f, args, array)
        case .AND, .OR: return logic(f, args)
        case .SUM, .AVERAGE, .MIN, .MAX, .COUNT, .PRODUCT: return total(f, args)
        case .COUNTA:
            var n = 0
            for a in args {
                let v = eval(a, array: true)
                each(v) { x in if !x.isEmpty { n += 1 }; return true }
                // Пропущенный аргумент в Excel считается за один.
                if case .missing = a { n += 1 }
            }
            return .number(Double(n))
        case .COUNTBLANK:
            guard case .range(let r) = area(args[0]) else { return .error(.value) }
            var filled = 0
            scan(r) { _, _, v in
                if case .text(let s) = v, s.isEmpty { return true }
                if !v.isEmpty { filled += 1 }
                return true
            }
            return .number(Double(r.rows * r.columns - filled))
        case .MEDIAN, .LARGE, .SMALL: return ranked(f, args)
        case .SUMPRODUCT: return sumProduct(args)
        case .SUMIF, .COUNTIF, .AVERAGEIF: return one(f, args)
        case .SUMIFS, .COUNTIFS, .AVERAGEIFS, .MAXIFS, .MINIFS: return several(f, args)
        case .VLOOKUP, .HLOOKUP: return lookup(f, args, array)
        case .XLOOKUP: return crossLookup(args, array)
        case .MATCH: return position(args, array)
        case .INDEX: return index(args)
        case .ROW, .COLUMN, .ROWS, .COLUMNS: return shape(f, args)
        case .ISBLANK:
            // Одна ячейка в скобках — тоже ячейка; пустой текст пустым не считается.
            return simple(f, args, array)
        case .CONCAT, .CONCATENATE, .TEXTJOIN: return join(f, args)
        case .TODAY: return .number(clock.rounded(.down))
        case .NOW: return .number(clock)
        case .PI: return .number(Double.pi)
        case .TRUE: return .bool(true)
        case .FALSE: return .bool(false)
        case .NA: return .error(.na)
        default: return simple(f, args, array)
        }
    }

    private func scalar(_ node: FNode) -> FVal { settle(eval(node, array: false)) }

    /// Аргумент как диапазон: одна ячейка остаётся ссылкой.
    private func area(_ node: FNode) -> FVal {
        if case .ref(let r) = node { return .range(r) }
        return eval(node, array: true)
    }

    /// Простая функция; внутри СУММПРОИЗВ и подобных — над каждой ячейкой.
    private func simple(_ f: Fn, _ args: [FNode], _ array: Bool) -> FVal {
        if array {
            let v = args.map { eval($0, array: true) }
            if v.contains(where: isMany) { return spread(v) { self.plain(f, $0) } }
            return plain(f, v)
        }
        return plain(f, args.map(scalar))
    }

    private func each(_ v: FVal, _ body: (FVal) -> Bool) {
        switch v {
        case .range(let r): scan(r) { _, _, x in body(x) }
        case .array(.matrix(let m)):
            charge(m.values.count)
            for x in m.values where !body(x) { return }
        default: _ = body(v)
        }
    }

    // MARK: Выбор

    private func choice(_ f: Fn, _ args: [FNode], _ array: Bool) -> FVal {
        /// Выбранная ветка: ссылка на диапазон проходит насквозь.
        func branch(_ k: Int) -> FVal { eval(args[k], array: array) }
        // Первый аргумент считается один раз: второй счёт на каждом уровне «ЕСЛИОШИБКА(ЕСЛИОШИБКА(…))» удваивал работу.
        var head: FVal?
        if array {
            let h = eval(args[0], array: true)
            if isMany(h) { return spread([h] + args.dropFirst().map { eval($0, array: true) }) { self.pick(f, $0) } }
            head = h
        }
        func first() -> FVal { head ?? scalar(args[0]) }
        var e: FErr?
        switch f {
        case .IF:
            let yes = truth(first(), &e)
            if let e { return .error(e) }
            if yes { return branch(1) }
            return args.count > 2 ? branch(2) : .bool(false)
        case .IFS:
            guard args.count % 2 == 0 else { return .error(.na) }
            var k = 0
            while k < args.count {
                let yes = truth(k == 0 ? first() : scalar(args[k]), &e)
                if let e { return .error(e) }
                if yes { return branch(k + 1) }
                k += 2
            }
            return .error(.na)
        case .CHOOSE:
            let n = number(first(), &e)
            if let e { return .error(e) }
            guard n >= 1, n < Double(args.count) else { return .error(.value) }
            return branch(Int(n))
        default:
            let v = head ?? settle(branch(0))
            if let x = v.error, f == .IFERROR || x == .na { return branch(1) }
            return v
        }
    }

    /// То же над готовыми значениями одной ячейки.
    private func pick(_ f: Fn, _ v: [FVal]) -> FVal {
        var e: FErr?
        switch f {
        case .IF:
            let yes = truth(v[0], &e)
            return e.map { .error($0) } ?? (yes ? v[1] : v.count > 2 ? v[2] : .bool(false))
        case .IFS:
            for k in stride(from: 0, to: v.count - 1, by: 2) {
                let yes = truth(v[k], &e)
                if let e { return .error(e) }
                if yes { return v[k + 1] }
            }
            return .error(.na)
        case .CHOOSE:
            let n = number(v[0], &e)
            if let e { return .error(e) }
            return n >= 1 && n < Double(v.count) ? v[Int(n)] : .error(.value)
        default:
            if let x = v[0].error, f == .IFERROR || x == .na { return v[1] }
            return v[0]
        }
    }

    private func logic(_ f: Fn, _ args: [FNode]) -> FVal {
        var seen = false, result = f == .AND, e: FErr?
        for a in args {
            let v = eval(a, array: true), many = isMany(v)
            var direct = !many
            if case .ref = a { direct = false }
            each(v) { x in
                // Текст и пустое из ячеек не участвуют.
                if !direct { switch x { case .text, .empty: return true; default: break } }
                let b = truth(x, &e)
                seen = true
                result = f == .AND ? result && b : result || b
                return e == nil
            }
            if let e { return .error(e) }
        }
        return seen ? .bool(result) : .error(.value)
    }

    // MARK: Итоги

    struct Tally {
        var sum = 0.0, product = 1.0, count = 0, low = Double.infinity, high = -Double.infinity
        mutating func add(_ n: Double) {
            sum = FMath.add(sum, n); product *= n; count += 1
            if n < low { low = n }
            if n > high { high = n }
        }
        func result(_ f: Fn) -> FVal {
            switch f {
            case .SUM, .SUMIF, .SUMIFS: return .finite(sum)
            case .COUNT, .COUNTIF, .COUNTIFS: return .number(Double(count))
            case .AVERAGE, .AVERAGEIF, .AVERAGEIFS: return count == 0 ? .error(.div0) : .finite(sum / Double(count))
            case .MIN, .MINIFS: return .number(count == 0 ? 0 : low)
            case .MAX, .MAXIFS: return .number(count == 0 ? 0 : high)
            default: return .finite(count == 0 ? 0 : product)
            }
        }
    }

    /// Числа аргументов. Из ячеек и массивов берутся только числа; написанное прямо в формуле приводится к числу.
    private func numbers(_ args: [FNode], lenient: Bool = false, _ body: (Double) -> Void) -> FErr? {
        var e: FErr?
        for a in args {
            let v = eval(a, array: true)
            var direct = !isMany(v)
            if case .ref = a { direct = false }
            if direct {
                var bad: FErr?
                let n = number(v, &bad)
                if bad == nil { body(n) } else if !lenient { return bad }
            } else {
                each(v) { x in
                    if case .number(let n) = x { body(n) } else if case .error(let x) = x, !lenient { e = x; return false }
                    return true
                }
                if let e { return e }
            }
        }
        return nil
    }

    private func total(_ f: Fn, _ args: [FNode]) -> FVal {
        var t = Tally()
        if let e = numbers(args, lenient: f == .COUNT, { t.add($0) }) { return .error(e) }
        return t.result(f)
    }

    private func ranked(_ f: Fn, _ args: [FNode]) -> FVal {
        var list: [Double] = []
        if let e = numbers(f == .MEDIAN ? args : [args[0]], { list.append($0) }) { return .error(e) }
        guard !list.isEmpty, charge(list.count * 8) else { return .error(.num) }
        list.sort()
        if f == .MEDIAN {
            let m = list.count / 2
            return .number(list.count % 2 == 1 ? list[m] : (list[m - 1] + list[m]) / 2)
        }
        var e: FErr?
        let k = number(scalar(args[1]), &e).rounded(.up)
        if let e { return .error(e) }
        guard k >= 1, k <= Double(list.count) else { return .error(.num) }
        return .number(f == .SMALL ? list[Int(k) - 1] : list[list.count - Int(k)])
    }

    private func sumProduct(_ args: [FNode]) -> FVal {
        var ms: [FMatrix] = [], sizes: [(Int, Int)] = []   // размеры диапазонов, как они записаны
        for a in args {
            let v = eval(a, array: true)
            guard let m = matrix(v) else { return .error(.num) }
            // Размеры сверяются как записаны: «A:A» и «B1:B2» разные, сколько бы строк книги ни было занято.
            if case .range(let r) = v { sizes.append((r.rows, r.columns)) }
            ms.append(m)
        }
        for s in sizes where s != sizes[0] { return .error(.value) }
        for m in ms where m.rows != ms[0].rows || m.columns != ms[0].columns { return .error(.value) }
        guard charge(ms[0].values.count * ms.count) else { return .error(.num) }
        var sum = 0.0
        for k in ms[0].values.indices {
            var p = 1.0
            for m in ms {
                switch m.values[k] {
                case .number(let n): p *= n
                case .error(let e): return .error(e)
                default: p = 0   // Текст и ЛОЖЬ/ИСТИНА — ноль.
                }
            }
            sum = FMath.add(sum, p)
        }
        return .finite(sum)
    }

    // MARK: По условию

    /// СУММЕСЛИ, СРЗНАЧЕСЛИ, СЧЁТЕСЛИ: одно условие, диапазон сумм подгоняется под диапазон условия.
    private func one(_ f: Fn, _ args: [FNode]) -> FVal {
        let where_ = area(args[0])
        // Ошибка вместо диапазона (удалённый «#REF!») остаётся собой, а не становится «#VALUE!».
        if case .error = where_ { return where_ }
        guard case .range(let r) = where_ else { return .error(.value) }
        var values: FRect?
        if f != .COUNTIF {
            values = r
            if args.count > 2 {
                guard case .range(let v) = area(args[2]) else { return .error(.value) }
                values = v.stretched(like: r)
            }
        }
        return gather(f, [r], [FCriterion(scalar(args[1]), russian: russian)], values)
    }

    private func several(_ f: Fn, _ args: [FNode]) -> FVal {
        var k = 0, values: FRect?
        if f != .COUNTIFS {
            let what = area(args[0])
            if case .error = what { return what }
            guard case .range(let v) = what else { return .error(.value) }
            values = v; k = 1
        }
        guard (args.count - k) % 2 == 0 else { return .error(.value) }
        var rects: [FRect] = [], tests: [FCriterion] = []
        while k < args.count {
            let where_ = area(args[k])
            if case .error = where_ { return where_ }
            guard case .range(let r) = where_ else { return .error(.value) }
            rects.append(r); tests.append(FCriterion(scalar(args[k + 1]), russian: russian))
            k += 2
        }
        if let v = values, v.rows != rects[0].rows || v.columns != rects[0].columns { return .error(.value) }
        return gather(f, rects, tests, values)
    }

    private func gather(_ f: Fn, _ rects: [FRect], _ tests: [FCriterion], _ values: FRect?) -> FVal {
        var t = Tally(), found = 0, e: FErr?
        let beyond = filter(rects, tests, reach: values) { dr, dc in
            found += 1
            guard let v = values, e == nil else { return }
            switch cell(v.sheet, v.r1 + dr, v.c1 + dc) {
            case .number(let n): t.add(n)
            case .error(let x): e = x
            default: break
            }
        }
        guard let beyond else { return .error(.value) }
        if values == nil { return .number(Double(found + beyond)) }
        return e.map { .error($0) } ?? t.result(f)
    }

    // MARK: Поиск

    /// Искомое значение может быть массивом: тогда ответ на каждое.
    private func overWanted(_ node: FNode, _ array: Bool, _ body: @escaping (FVal) -> FVal) -> FVal {
        let v = eval(node, array: array)
        if array, isMany(v) { return spread([v]) { body($0[0]) } }
        return body(settle(v))
    }

    private func lookup(_ f: Fn, _ args: [FNode], _ array: Bool) -> FVal {
        let table = area(args[1])
        var e: FErr?
        let n = number(scalar(args[2]), &e).rounded(.down)
        let near = args.count > 3 ? truth(scalar(args[3]), &e) : true
        if let e { return .error(e) }
        let vertical = f == .VLOOKUP
        guard let (rows, columns) = size(table) else { return .error(table.error ?? .value) }
        guard n >= 1 else { return .error(.value) }
        guard n <= Double(vertical ? columns : rows) else { return .error(.ref) }
        let first: Line?
        switch table {
        case .range(var r):
            if vertical { r.c2 = r.c1 } else { r.r2 = r.r1 }
            first = line(.range(r))
        case .array(.matrix(let m)):
            first = line(.matrix(vertical ? FMatrix(rows: m.rows, columns: 1, values: (0..<m.rows).map { m[$0, 0] })
                                          : FMatrix(rows: 1, columns: m.columns, values: Array(m.values[0..<m.columns]))))
        default: first = line(table)
        }
        guard let first else { return .error(.value) }
        return overWanted(args[0], array) { wanted in
            if case .error = wanted { return wanted }
            guard let k = near ? self.nearest(first, wanted) : self.exact(first, wanted, wildcard: true) else { return .error(.na) }
            return vertical ? self.item(table, k, Int(n) - 1) : self.item(table, Int(n) - 1, k)
        }
    }

    private func size(_ v: FVal) -> (Int, Int)? {
        switch v {
        case .range(let r): return (r.rows, r.columns)
        case .array(.matrix(let m)): return (m.rows, m.columns)
        case .error: return nil
        default: return (1, 1)
        }
    }

    private func item(_ v: FVal, _ row: Int, _ column: Int) -> FVal {
        switch v {
        case .range(let r): return cell(r.sheet, r.r1 + Int32(row), r.c1 + Int32(column))
        case .array(.matrix(let m)): return m[row, column]
        default: return v
        }
    }

    private func position(_ args: [FNode], _ array: Bool) -> FVal {
        let list = area(args[1])
        if case .error = list { return list }
        guard let l = line(list) else { return .error(.na) }
        var e: FErr?
        let kind = args.count > 2 ? number(scalar(args[2]), &e) : 1
        if let e { return .error(e) }
        return overWanted(args[0], array) { wanted in
            if case .error = wanted { return wanted }
            let k = kind == 0 ? self.exact(l, wanted, wildcard: true) : kind > 0 ? self.nearest(l, wanted) : self.descending(l, wanted)
            return k.map { .number(Double($0 + 1)) } ?? .error(.na)
        }
    }

    private func crossLookup(_ args: [FNode], _ array: Bool) -> FVal {
        let list = area(args[1]), back = area(args[2])
        if case .error = list { return list }
        if case .error = back { return back }
        guard let l = line(list), let (rows, columns) = size(back), let (lr, lc) = size(list) else { return .error(.value) }
        var e: FErr?
        func option(_ k: Int, _ usual: Double) -> Double {
            guard args.count > k else { return usual }
            if case .missing = args[k] { return usual }
            return number(scalar(args[k]), &e)
        }
        let mode = option(4, 0), search = option(5, 1)
        if let e { return .error(e) }
        guard [-1, 0, 1, 2].contains(mode), [-2, -1, 1, 2].contains(search) else { return .error(.value) }
        // Ряд поиска — столбец: ответ берём строкой, и наоборот.
        let vertical = lc == 1 && (lr > 1 || rows == 1)
        guard vertical ? rows == l.count : columns == l.count else { return .error(.value) }
        return overWanted(args[0], array) { wanted in
            if case .error = wanted { return wanted }
            var k: Int?
            // Искомое пропущено («=ПРОСМОТРX(;A:A;B:B)») — ищется пустая ячейка, а не ноль.
            if case .missing = args[0] { k = self.blank(l, last: search == -1) } else { k = self.exact(l, wanted, wildcard: mode == 2, last: search == -1) }
            if k == nil, abs(mode) == 1 { k = self.closest(l, wanted, smaller: mode == -1, last: search == -1) }
            guard let k else {
                if args.count > 3 { if case .missing = args[3] {} else { return self.eval(args[3], array: array) } }
                return .error(.na)
            }
            if vertical ? columns == 1 : rows == 1 { return vertical ? self.item(back, k, 0) : self.item(back, 0, k) }
            switch back {
            case .range(let r):
                let d = Int32(k)
                return .range(vertical ? FRect(sheet: r.sheet, r1: r.r1 + d, c1: r.c1, r2: r.r1 + d, c2: r.c2)
                                       : FRect(sheet: r.sheet, r1: r.r1, c1: r.c1 + d, r2: r.r2, c2: r.c1 + d))
            case .array(.matrix(let m)):
                return .matrix(vertical ? FMatrix(rows: 1, columns: columns, values: (0..<columns).map { m[k, $0] })
                                        : FMatrix(rows: rows, columns: 1, values: (0..<rows).map { m[$0, k] }))
            default: return back
            }
        }
    }

    private func index(_ args: [FNode]) -> FVal {
        let v = area(args[0])
        guard let (rows, columns) = size(v) else { return v }
        var e: FErr?
        var r = number(scalar(args[1]), &e).rounded(.down)
        var c = args.count > 2 ? number(scalar(args[2]), &e).rounded(.down) : 0
        if let e { return .error(e) }
        // У одной строки единственный номер — это столбец.
        if args.count == 2 { if rows == 1 { c = r; r = columns == 1 ? r : 1 } else if columns == 1 { c = 1 } }
        guard r >= 0, c >= 0 else { return .error(.value) }
        guard r <= Double(rows), c <= Double(columns) else { return .error(.ref) }
        if rows == 1, r == 0 { r = 1 }
        if columns == 1, c == 0 { c = 1 }
        // Из диапазона — ссылка на ячейку, а не её значение: СТРОКА(ИНДЕКС(…)) и СЧЁТЕСЛИ(ИНДЕКС(…);…) знают адрес.
        if r > 0, c > 0, case .range(let x) = v {
            let row = x.r1 + Int32(r) - 1, column = x.c1 + Int32(c) - 1
            return .range(FRect(sheet: x.sheet, r1: row, c1: column, r2: row, c2: column))
        }
        if r > 0, c > 0 { return item(v, Int(r) - 1, Int(c) - 1) }
        // Ноль — вся строка или весь столбец.
        switch v {
        case .range(var x):
            if r > 0 { x.r1 += Int32(r) - 1; x.r2 = x.r1 }
            if c > 0 { x.c1 += Int32(c) - 1; x.c2 = x.c1 }
            return .range(x)
        case .array(.matrix(let m)):
            if r > 0 { return .matrix(FMatrix(rows: 1, columns: columns, values: (0..<columns).map { m[Int(r) - 1, $0] })) }
            if c > 0 { return .matrix(FMatrix(rows: rows, columns: 1, values: (0..<rows).map { m[$0, Int(c) - 1] })) }
            return v
        default: return v
        }
    }

    private func shape(_ f: Fn, _ args: [FNode]) -> FVal {
        guard let a = args.first else { return .number(Double(f == .ROW ? formulas[current].row + 1 : formulas[current].column + 1)) }
        let v = area(a)
        guard let (rows, columns) = size(v) else { return v }
        switch f {
        case .ROWS: return .number(Double(rows))
        case .COLUMNS: return .number(Double(columns))
        default:
            guard case .range(let r) = v else { return .error(.value) }
            let first = f == .ROW ? r.r1 : r.c1, n = f == .ROW ? clipped(r).rows : clipped(r).columns
            if n == 1 { return .number(Double(first + 1)) }
            guard charge(n) else { return .error(.num) }
            let list = (0..<n).map { FVal.number(Double(Int(first) + $0 + 1)) }
            return .matrix(f == .ROW ? FMatrix(rows: n, columns: 1, values: list) : FMatrix(rows: 1, columns: n, values: list))
        }
    }

    // MARK: Склейка

    private func join(_ f: Fn, _ args: [FNode]) -> FVal {
        var e: FErr?, out = "", length = 0, first = true
        var mark = "", skip = false, rest = args[...]
        if f == .TEXTJOIN {
            mark = text(scalar(args[0]), &e); skip = truth(scalar(args[1]), &e)
            rest = args.dropFirst(2)
        }
        for a in rest {
            if let e { return .error(e) }
            // СЦЕПИТЬ диапазонов не берёт: из них — ячейка той же строки.
            let v = f == .CONCATENATE ? scalar(a) : eval(a, array: true)
            guard let m = matrix(v) else { return .error(.value) }
            for x in m.values {
                let s = text(x, &e)
                if let e { return .error(e) }
                if skip, s.isEmpty { continue }
                length += s.utf16.count + (first ? 0 : mark.utf16.count)
                guard length <= FText.maxLength else { return .error(.value) }
                if !first { out += mark }
                out += s; first = false
            }
        }
        charge(length >> 4)
        return e.map { .error($0) } ?? .text(out)
    }

    // MARK: Простые

    private func plain(_ f: Fn, _ v: [FVal]) -> FVal {
        switch f {
        case .ISBLANK: return .bool(v[0].isEmpty)
        case .ISNUMBER: if case .number = v[0] { return .bool(true) }; return .bool(false)
        case .ISTEXT: if case .text = v[0] { return .bool(true) }; return .bool(false)
        case .ISERROR: return .bool(v[0].error != nil)
        case .ISNA: return .bool(v[0].error == .na)
        case .NOT, .ABS, .INT, .SQRT, .SIGN, .ROUND, .ROUNDUP, .ROUNDDOWN, .TRUNC, .MOD, .POWER: return math(f, v)
        case .DATE, .YEAR, .MONTH, .DAY, .DAYS, .WEEKDAY, .EDATE, .EOMONTH, .TIME, .HOUR, .MINUTE, .SECOND: return date(f, v)
        default: return words(f, v)
        }
    }

    private func math(_ f: Fn, _ v: [FVal]) -> FVal {
        var e: FErr?
        if f == .NOT {
            let b = truth(v[0], &e)
            return e.map { .error($0) } ?? .bool(!b)
        }
        let x = number(v[0], &e), y = v.count > 1 ? number(v[1], &e) : 0
        if let e { return .error(e) }
        switch f {
        case .ABS: return .number(abs(x))
        case .INT: return .number(x.rounded(.down))
        case .SQRT: return x < 0 ? .error(.num) : .number(x.squareRoot())
        case .SIGN: return .number(x == 0 ? 0 : (x < 0 ? -1 : 1))
        case .ROUND: return .finite(FMath.round(x, y, .half))
        case .ROUNDUP: return .finite(FMath.round(x, y, .up))
        case .ROUNDDOWN, .TRUNC: return .finite(FMath.round(x, y, .down))
        case .POWER: return FPass.power(x, y)
        default:
            // ОСТАТ: знак как у делителя.
            if y == 0 { return .error(.div0) }
            var r = fmod(x, y)
            if r != 0, (r < 0) != (y < 0) { r += y }
            return .number(r)
        }
    }

    private func date(_ f: Fn, _ v: [FVal]) -> FVal {
        var e: FErr?
        let n = v.map { number($0, &e) }
        if let e { return .error(e) }
        switch f {
        case .DATE: return FDates.serial(n[0], n[1], n[2]).map { .number($0) } ?? .error(.num)
        case .DAYS: return .number(n[0].rounded(.down) - n[1].rounded(.down))
        case .TIME:
            let s = n[0].rounded(.towardZero) * 3600 + n[1].rounded(.towardZero) * 60 + n[2].rounded(.towardZero)
            guard s >= 0, n.allSatisfy({ abs($0) <= 32_767 }) else { return .error(.num) }
            return .number(fmod(s, 86_400) / 86_400)
        default: break
        }
        guard let p = FDates.parts(n[0]) else { return .error(.num) }
        switch f {
        // Дата без времени: 23:59:59,9 — ещё тот же день.
        case .YEAR, .MONTH, .DAY:
            let d = FDates.parts(n[0].rounded(.down)) ?? p
            return .number(Double(f == .YEAR ? d.year : f == .MONTH ? d.month : d.day))
        case .HOUR: return .number(Double(p.hour))
        case .MINUTE: return .number(Double(p.minute))
        case .SECOND: return .number(Double(p.second))
        case .WEEKDAY:
            let day = FDates.weekday(n[0])
            switch v.count > 1 ? n[1].rounded(.down) : 1 {
            case 1, 17: return .number(Double(day))
            case 2, 11: return .number(Double((day + 5) % 7 + 1))
            case 3: return .number(Double((day + 5) % 7))
            case let k where k >= 12 && k <= 16: return .number(Double((day - Int(k) + 16) % 7 + 1))
            default: return .error(.num)
            }
        default:
            // ДАТАМЕС и КОНМЕСЯЦА: дня, которого в месяце нет, — последний день месяца.
            // Время суток отбрасывается: 31 января 23:59:59,9 — ещё январь, а округление до секунды переносило день.
            let p = FDates.parts(n[0].rounded(.down)) ?? p
            let shift = n[1].rounded(.towardZero)
            guard abs(shift) < 120_000 else { return .error(.num) }
            let months = p.year * 12 + p.month - 1 + Int(shift)
            let year = months / 12, month = months % 12 + 1
            guard year >= 1900, year <= 9999 else { return .error(.num) }
            let end = FDates.daysInMonth(year, month)
            return FDates.serial(Double(year), Double(month), Double(f == .EOMONTH ? end : min(p.day, end))).map { .number($0) } ?? .error(.num)
        }
    }

    private func words(_ f: Fn, _ v: [FVal]) -> FVal {
        var e: FErr?
        if f == .TEXT {
            if case .error = v[0] { return v[0] }
            let mask = text(v[1], &e)
            if let e { return .error(e) }
            if case .bool(let b) = v[0] { return .text(text(.bool(b), &e)) }
            if case .text(let s) = v[0], FText.number(s, russian: russian) == nil {
                guard let out = FText.formatText(s, mask) else { return .error(.value) }
                charge(out.utf8.count >> 4)
                return .text(out)
            }
            let n = number(v[0], &e)
            if mask.isEmpty { return .text("") }
            return FText.format(n, mask, russian: russian).map { .text($0) } ?? .error(.value)
        }
        if f == .VALUE {
            if case .bool = v[0] { return .error(.value) }
            let n = number(v[0], &e)
            return e.map { .error($0) } ?? .number(n)
        }
        let s = text(v[0], &e)
        func count(_ k: Int, _ usual: Double) -> Double { v.count > k ? number(v[k], &e).rounded(.down) : usual }
        charge(s.utf8.count >> 4)
        // Excel считает длину в единицах UTF-16; режем так же, но не посреди знака.
        switch f {
        case .LEN: return e.map { .error($0) } ?? .number(Double(s.utf16.count))
        case .UPPER: return e.map { .error($0) } ?? .text(s.uppercased())
        case .LOWER: return e.map { .error($0) } ?? .text(s.lowercased())
        case .PROPER: return e.map { .error($0) } ?? .text(proper(s))
        case .TRIM: return e.map { .error($0) } ?? .text(s.split(separator: " ").joined(separator: " "))
        case .LEFT, .RIGHT:
            let n = count(1, 1)
            if let e { return .error(e) }
            guard n >= 0 else { return .error(.value) }
            let length = s.utf16.count, take = Int(min(n, Double(length)))
            return .text(f == .LEFT ? cut(s, 0, take) : cut(s, length - take, take))
        case .MID:
            let from = count(1, 1), n = count(2, 0)
            if let e { return .error(e) }
            guard from >= 1, n >= 0 else { return .error(.value) }
            let length = Double(s.utf16.count)
            guard from <= length else { return .text("") }
            return .text(cut(s, Int(from) - 1, Int(min(n, length - from + 1))))
        case .REPT:
            let n = count(1, 0)
            if let e { return .error(e) }
            guard n >= 0, Double(s.utf16.count) * n <= Double(FText.maxLength) else { return .error(.value) }
            charge(s.utf8.count * Int(s.isEmpty ? 0 : n) >> 4)
            return .text(s.isEmpty ? "" : String(repeating: s, count: Int(n)))
        case .EXACT:
            let t = text(v[1], &e)
            return e.map { .error($0) } ?? .bool(s == t)
        case .REPLACE:
            let from = count(1, 1), n = count(2, 0), t = text(v[3], &e)
            if let e { return .error(e) }
            guard from >= 1, n >= 0 else { return .error(.value) }
            let length = s.utf16.count, a = Int(min(from - 1, Double(length))), b = Int(min(Double(a) + n, Double(length)))
            return joined(cut(s, 0, a) + t, cut(s, b, length - b))
        case .SUBSTITUTE:
            let old = text(v[1], &e), new = text(v[2], &e), nth = count(3, 0)
            if let e { return .error(e) }
            if v.count > 3, nth < 1 { return .error(.value) }
            return substitute(s, old, new, nth: Int(min(nth, 1e6)))
        case .FIND, .SEARCH:
            // Здесь первый аргумент — что искать.
            let whole = text(v[1], &e), from = count(2, 1)
            if let e { return .error(e) }
            guard from >= 1, from <= Double(whole.utf16.count) + 1 else { return .error(.value) }
            charge(whole.utf8.count >> 2)
            return find(s, whole, Int(from) - 1, exact: f == .FIND).map { .number(Double($0 + 1)) } ?? .error(.value)
        default: return .error(.value)
        }
    }

    private func cut(_ s: String, _ from: Int, _ count: Int) -> String {
        let u = s.utf16, a = u.index(u.startIndex, offsetBy: from), b = u.index(a, offsetBy: count)
        return String(decoding: u[a..<b], as: UTF16.self)
    }

    private func proper(_ s: String) -> String {
        var out = "", start = true
        for c in s { out += start ? c.uppercased() : c.lowercased(); start = !c.isLetter }
        return out
    }

    private func substitute(_ s: String, _ old: String, _ new: String, nth: Int) -> FVal {
        guard !old.isEmpty else { return .text(s) }
        var out = "", rest = s.startIndex, seen = 0
        while let r = s.range(of: old, options: .literal, range: rest..<s.endIndex) {
            seen += 1
            out += s[rest..<r.lowerBound]
            out += nth == 0 || seen == nth ? new : old
            rest = r.upperBound
            guard out.utf8.count <= FText.maxLength * 4 else { return .error(.value) }
            if seen == nth { break }
        }
        out += s[rest...]
        return out.utf16.count <= FText.maxLength ? .text(out) : .error(.value)
    }

    /// НАЙТИ различает регистр, ПОИСК — нет и понимает «*», «?», «~». Место — в единицах UTF-16.
    private func find(_ what: String, _ whole: String, _ from: Int, exact: Bool) -> Int? {
        if what.isEmpty { return from }
        let u = whole.utf16, start = u.index(u.startIndex, offsetBy: from)
        if exact || !FText.hasWildcard(what) {
            guard let r = whole.range(of: what, options: exact ? .literal : .caseInsensitive, range: start..<whole.endIndex) else { return nil }
            return u.distance(from: u.startIndex, to: r.lowerBound)
        }
        let p = FText.Pattern(what.lowercased()), letters = Array(whole[start...]).map { Character($0.lowercased()) }
        guard charge(letters.count) else { return nil }
        return p.first(in: letters).map { from + String(whole[start...].prefix($0)).utf16.count }
    }
}
