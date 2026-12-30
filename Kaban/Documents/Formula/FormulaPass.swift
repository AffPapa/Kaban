import Foundation

/// Один пересчёт книги: ячейки раскладываются по столбцам, формулы считаются в порядке зависимостей.
/// Своей рекурсии по ячейкам нет — цепочка любой длины не трогает стек.
final class FPass {
    /// Столбец листа: какие строки заняты и где лежат значения.
    final class Column {
        /// Сплошная раскладка: место = строка − `base`. Пусто — тогда строки в `rows` по возрастанию.
        var base: Int32 = 0
        var dense: [Int32] = []
        var rows: [Int32] = []
        var slots: [Int32] = []
        var last: Int32 = -1
        /// Формулы, которые надо посчитать: строки по возрастанию и их номера.
        var formulaRows: [Int32] = []
        var formulas: [Int32] = []
        /// Все формулы до этого места уже посчитаны.
        var pending = 0

        func slot(_ row: Int32) -> Int32 {
            if !dense.isEmpty {
                let k = Int(row - base)
                return k >= 0 && k < dense.count ? dense[k] : -1
            }
            let k = FPass.lower(rows, row)
            return k < rows.count && rows[k] == row ? slots[k] : -1
        }

        func seal() {
            guard let low = rows.min(), let high = rows.max() else { return }
            last = high
            if Int(high - low) < rows.count * 4 + 64 {
                base = low
                dense = [Int32](repeating: -1, count: Int(high - low) + 1)
                for k in 0..<rows.count { dense[Int(rows[k] - low)] = slots[k] }
                rows = []; slots = []
            } else {
                let order = rows.indices.sorted { rows[$0] < rows[$1] }
                rows = order.map { rows[$0] }; slots = order.map { slots[$0] }
            }
        }
    }

    struct Formula {
        var parsed: FParsed?
        var slot: Int32
        var sheet: Int32
        var row: Int32
        var column: Int32
    }

    private struct Frame {
        var f: Int32
        var ref = 0
        /// Столбец внутри ссылки; −1 — ссылку ещё не начинали.
        var column: Int32 = -1
        var at = 0
    }

    var columns: [[Column?]] = []
    var values: [FVal] = []
    var formulas: [Formula] = []
    /// Ячейка → номер формулы или −1.
    private var formulaAt: [Int32] = []
    private var place: [(sheet: Int32, row: Int32, column: Int32)] = []
    private var state: [UInt8] = []   // 0 — не трогали, 1 — в работе, 2 — готово
    private var order: [Int32] = [], low: [Int32] = []
    private var looped: [Bool] = []
    private var changedSlots: [Int32] = []
    private var checked: Set<FRect> = []

    let clock: Double
    let russian: Bool
    private let limit: Int
    private let isCancelled: () -> Bool
    private(set) var work = 0
    /// Сколько записей «диапазон → столбец» построил поиск зависимых.
    private(set) var indexEntries = 0
    private var nextLook = 1 << 16
    private(set) var stop = DocFormula.Report.Stop.none
    /// Формула, которую считаем сейчас; встретилась незнакомая функция.
    var current = 0
    var sawUnknown = false
    /// Последняя занятая строка и столбец во всей книге: «A:A» дальше не читаем.
    var usedRow: Int32 = 0, usedColumn: Int32 = 0
    let caches = FCaches()

    /// `cache` — запомненные разборы формул; nil — разбирать всё заново.
    init(book: DocBook, clock: Double, russian: Bool, limit: Int, cache: FParseCache? = nil, isCancelled: @escaping () -> Bool) {
        self.clock = clock; self.russian = russian; self.limit = limit; self.isCancelled = isCancelled
        var names: [String: Int] = [:]
        for (i, s) in book.sheets.enumerated() where names[s.name.lowercased()] == nil { names[s.name.lowercased()] = i }
        let session = cache?.open(names)
        var fresh: [FParseCache.Key: FParseCache.Entry] = [:], hits = 0
        let total = book.sheets.reduce(0) { $0 + $1.cells.count }
        values.reserveCapacity(total); formulaAt.reserveCapacity(total); place.reserveCapacity(total)
        for (i, s) in book.sheets.enumerated() {
            columns.append([])
            for (ref, cell) in s.cells {
                guard ref.row >= 0, ref.row <= Int(FRect.maxRow), ref.column >= 0, ref.column <= Int(FRect.maxColumn) else { continue }
                if cell.formula == nil, case .empty = cell.value { continue }
                let slot = add(i, ref, FVal(cell.value))
                if let text = cell.formula {
                    formulaAt[slot] = Int32(formulas.count)
                    let parsed: FParsed?
                    if let session {
                        let key = FParseCache.Key(scope: session.scope, sheet: i, text: text)
                        if let e = session.known[key] { parsed = e.parsed; hits += 1 } else if let e = fresh[key] { parsed = e.parsed } else {
                            parsed = FParser.parse(text, sheet: i, sheets: names)
                            fresh[key] = FParseCache.Entry(parsed: parsed)
                        }
                    } else { parsed = FParser.parse(text, sheet: i, sheets: names) }
                    formulas.append(Formula(parsed: parsed, slot: Int32(slot), sheet: Int32(i), row: Int32(ref.row), column: Int32(ref.column)))
                }
            }
        }
        if let session { cache?.add(fresh, to: session, hits: hits) }
    }

    private func add(_ sheet: Int, _ ref: CellRef, _ value: FVal) -> Int {
        let slot = values.count, c = ref.column
        values.append(value); formulaAt.append(-1)
        place.append((Int32(sheet), Int32(ref.row), Int32(c)))
        while columns[sheet].count <= c { columns[sheet].append(nil) }
        let column: Column
        if let k = columns[sheet][c] { column = k } else { column = Column(); columns[sheet][c] = column }
        column.rows.append(Int32(ref.row)); column.slots.append(Int32(slot))
        usedRow = max(usedRow, Int32(ref.row)); usedColumn = max(usedColumn, Int32(c))
        return slot
    }

    /// Первое место в возрастающем списке, где значение не меньше `x`.
    static func lower(_ a: [Int32], _ x: Int32) -> Int {
        var lo = 0, hi = a.count
        while lo < hi { let m = (lo + hi) / 2; if a[m] < x { lo = m + 1 } else { hi = m } }
        return lo
    }

    // MARK: Ход расчёта

    /// Правленые ячейки листа `seedSheet`; `whole` — считать всю книгу.
    private var seedRefs: [CellRef] = [], seedSheet = 0, whole = true

    func run(_ book: inout DocBook, sheet: Int, changed: Set<CellRef>?) -> DocFormula.Report {
        seed(book, sheet: sheet, changed: changed)
        let done = count()
        for (s, list) in done.values {
            // Словарь забираем из книги на время правки, чтобы он не копировался.
            var cells = book.sheets[s].cells
            book.sheets[s].cells = [:]
            for (ref, value) in list { cells[ref]?.value = value }
            book.sheets[s].cells = cells
        }
        return done.report
    }

    /// Первая половина расчёта: учесть, что правили. После неё книга проходу больше не нужна — её можно отпустить.
    func seed(_ book: DocBook, sheet: Int, changed: Set<CellRef>?) {
        whole = changed == nil
        guard !formulas.isEmpty, let changed, book.sheets.indices.contains(sheet) else { return }
        seedSheet = sheet
        seedRefs = changed.filter { $0.row >= 0 && $0.row <= Int(FRect.maxRow) && $0.column >= 0 && $0.column <= Int(FRect.maxColumn) }
        for ref in seedRefs {
            // Очищенной ячейки в книге уже нет, а зависимые есть.
            if let c = book.sheets[sheet].cells[ref], c.formula != nil || c.value != .empty { continue }
            _ = add(sheet, ref, .empty)
        }
    }

    /// Вторая половина: сам счёт. Итоги — по листам: место и новое значение; в книгу их пишет тот, кто звал.
    func count() -> DocFormula.Results {
        var done = DocFormula.Results()
        guard !formulas.isEmpty else { return done }
        // Отмену спрашиваем и до начала: маленькая книга до первой проверки в `charge` не доходила и менялась после отмены.
        if isCancelled() { stop = .cancelled; done.report.stop = stop; return done }
        for list in columns { for column in list { column?.seal() } }
        let seeds = seedRefs.map { slot(Int32(seedSheet), Int32($0.row), Int32($0.column)) }
        var dirty = whole ? nil : dependents(of: seeds)
        // Предел кончился ещё на поиске зависимых: кого касается правка, неизвестно — недосчитанными считаются все формулы.
        if stop == .limit { dirty = nil }
        prepare(dirty)
        walk(dirty)
        done.report.stop = stop
        guard stop != .cancelled else { return done }
        collect(&done)
        return done
    }

    /// Формулы, которых касается правка: сами правленые, все зависимые и TODAY/NOW.
    private func dependents(of seeds: [Int32]) -> [Int32] {
        // Кто смотрит на одну ячейку — списком от ячейки; кто на диапазон — по столбцам, одинаковые диапазоны вместе.
        var head = [Int32](repeating: -1, count: values.count)
        var next: [Int32] = [], who: [Int32] = []
        var areas: [FRect: Int] = [:], watchers: [[Int32]] = [], rects: [FRect] = []
        var queue: [Int32] = [], marked = [Bool](repeating: false, count: formulas.count), out: [Int32] = []
        func mark(_ f: Int32) {
            guard !marked[Int(f)] else { return }
            marked[Int(f)] = true
            out.append(f); queue.append(formulas[Int(f)].slot)
        }
        for f in formulas.indices {
            guard let p = formulas[f].parsed else { continue }
            for r in p.refs {
                if r.isCell {
                    let s = slot(r.sheet, r.r1, r.c1)
                    guard s >= 0 else { continue }
                    who.append(Int32(f)); next.append(head[Int(s)]); head[Int(s)] = Int32(who.count - 1)
                } else if let k = areas[r] { watchers[k].append(Int32(f)) } else {
                    areas[r] = rects.count; rects.append(r); watchers.append([Int32(f)])
                }
            }
            if p.volatile { mark(Int32(f)) }
        }
        var byColumn: [[[Int32]]] = columns.map { [[Int32]](repeating: [], count: $0.count) }
        // Диапазон записывается только в занятые столбцы: правка приходит лишь из них. Иначе десять тысяч сумм
        // «по всей строке» на листе с одной ячейкой в XFD1 заняли бы сотни мегабайт пустыми столбцами.
        let occupied: [[Int32]] = columns.map { list in list.indices.compactMap { list[$0] == nil ? nil : Int32($0) } }
        // Низкие диапазоны («A5:B5» в каждой строке) лежат по блокам в 64 строки: правка смотрит только свой блок.
        // Раньше каждая правленая ячейка обходила все диапазоны столбца — вставка тысячи строк в лист на сто тысяч
        // формул шла секундами. Высокие («A1:A100000») — по-прежнему списком на столбец.
        var blocks: [UInt64: [Int32]] = [:]
        func block(_ sheet: Int32, _ column: Int32, _ row: Int32) -> UInt64 { UInt64(UInt32(sheet)) << 32 | UInt64(UInt32(column)) << 16 | UInt64(UInt32(row) >> 6) }
        for (k, r) in rects.enumerated() {
            let s = Int(r.sheet), list = occupied[s]
            let from = FPass.lower(list, r.c1)
            var i = from
            if r.rows <= 64 {
                let two = r.r1 >> 6 != r.r2 >> 6
                while i < list.count, list[i] <= r.c2 {
                    blocks[block(r.sheet, list[i], r.r1), default: []].append(Int32(k))
                    if two { blocks[block(r.sheet, list[i], r.r2), default: []].append(Int32(k)) }
                    i += 1
                }
            } else {
                while i < list.count, list[i] <= r.c2 { byColumn[s][Int(list[i])].append(Int32(k)); i += 1 }
            }
            indexEntries += i - from
            guard charge(i - from) else { return out }
        }
        var fired = [Bool](repeating: false, count: rects.count)
        for s in seeds {
            queue.append(s)
            if formulaAt[Int(s)] >= 0 { mark(formulaAt[Int(s)]) }
        }
        var i = 0
        while i < queue.count {
            let s = Int(queue[i]); i += 1
            var e = head[s]
            head[s] = -1
            while e >= 0 { mark(who[Int(e)]); e = next[Int(e)] }
            let p = place[s]
            if let near = blocks[block(p.sheet, p.column, p.row)] {
                guard charge(near.count) else { return out }
                for k in near where !fired[Int(k)] && p.row >= rects[Int(k)].r1 && p.row <= rects[Int(k)].r2 {
                    fired[Int(k)] = true
                    for f in watchers[Int(k)] { mark(f) }
                }
            }
            let list = byColumn[Int(p.sheet)][Int(p.column)]
            guard !list.isEmpty else { continue }
            guard charge(list.count) else { return out }
            // Сработавшие диапазоны из списка уходят; не сработал ни один — список не трогаем (и не копируем).
            var hit = false
            for k in list where !fired[Int(k)] && p.row >= rects[Int(k)].r1 && p.row <= rects[Int(k)].r2 {
                fired[Int(k)] = true
                hit = true
                for f in watchers[Int(k)] { mark(f) }
            }
            if hit { byColumn[Int(p.sheet)][Int(p.column)] = list.filter { !fired[Int($0)] } }
        }
        return out
    }

    /// Разложить по столбцам формулы, которые будем считать; остальные считаются готовыми.
    private func prepare(_ dirty: [Int32]?) {
        let n = formulas.count
        state = [UInt8](repeating: dirty == nil ? 0 : 2, count: n)
        order = [Int32](repeating: 0, count: n); low = order
        looped = [Bool](repeating: false, count: n)
        if let dirty { for f in dirty { state[Int(f)] = 0 } }
        for list in columns {
            for case let column? in list {
                func take(_ row: Int32, _ slot: Int32) {
                    guard slot >= 0 else { return }
                    let f = formulaAt[Int(slot)]
                    guard f >= 0, state[Int(f)] == 0 else { return }
                    column.formulaRows.append(row); column.formulas.append(f)
                }
                if column.dense.isEmpty { for k in 0..<column.rows.count { take(column.rows[k], column.slots[k]) } }
                else { for k in 0..<column.dense.count { take(column.base + Int32(k), column.dense[k]) } }
            }
        }
    }

    /// Обход зависимостей с поиском кругов (сильно связанные части): всё, что ссылается само на себя, получает ошибку круга.
    private func walk(_ dirty: [Int32]?) {
        var frames: [Frame] = [], open: [Int32] = [], count: Int32 = 0
        func enter(_ f: Int32) {
            count += 1
            order[Int(f)] = count; low[Int(f)] = count
            state[Int(f)] = 1
            open.append(f)
            frames.append(Frame(f: f))
        }
        let total = dirty?.count ?? formulas.count
        for k in 0..<total {
            let root = dirty.map { $0[k] } ?? Int32(k)
            guard state[Int(root)] == 0 else { continue }
            enter(root)
            while !frames.isEmpty {
                let top = frames.count - 1
                let child = step(&frames[top])
                if stop != .none { return }
                if child >= 0 { enter(child); continue }
                let f = Int(frames.removeLast().f)
                if let parent = frames.last { low[Int(parent.f)] = min(low[Int(parent.f)], low[f]) }
                guard low[f] == order[f] else { continue }
                if open.last == Int32(f), !looped[f] {
                    open.removeLast()
                    guard charge(1) else { return }
                    let result = evaluate(f)
                    if stop != .none { return }
                    finish(f, result)
                } else {
                    while let g = open.popLast() {
                        finish(Int(g), .error(.circle))
                        if g == Int32(f) { break }
                    }
                }
            }
        }
    }

    /// Следующая ещё не посчитанная формула, от которой зависит эта; −1 — все готовы.
    private func step(_ frame: inout Frame) -> Int32 {
        let f = Int(frame.f)
        guard let refs = formulas[f].parsed?.refs else { return -1 }
        while frame.ref < refs.count {
            let r = refs[frame.ref]
            if r.isCell {
                frame.ref += 1
                let s = slot(r.sheet, r.r1, r.c1)
                guard s >= 0 else { continue }
                let g = formulaAt[Int(s)]
                if g >= 0, look(g, from: f) { return g }
                continue
            }
            let list = columns[Int(r.sheet)]
            if frame.column < 0 {
                if r.rows > 32, checked.contains(r) { frame.ref += 1; continue }
                frame.column = r.c1; frame.at = -1
            }
            while frame.column <= r.c2, Int(frame.column) < list.count {
                if let column = list[Int(frame.column)], !column.formulaRows.isEmpty {
                    if frame.at < 0 { frame.at = max(column.pending, FPass.lower(column.formulaRows, r.r1)) }
                    while frame.at < column.formulaRows.count, column.formulaRows[frame.at] <= r.r2 {
                        let g = column.formulas[frame.at]
                        frame.at += 1
                        guard charge(1) else { return -1 }
                        if look(g, from: f) { return g }
                    }
                }
                frame.column += 1; frame.at = -1
            }
            frame.ref += 1; frame.column = -1
        }
        return -1
    }

    /// true — формулу `g` надо посчитать раньше.
    private func look(_ g: Int32, from f: Int) -> Bool {
        switch state[Int(g)] {
        case 0: return true
        case 1:
            low[f] = min(low[f], order[Int(g)])
            if Int(g) == f { looped[f] = true }
            return false
        default: return false
        }
    }

    private func finish(_ f: Int, _ value: FVal) {
        state[f] = 2
        evaluated += 1
        let form = formulas[f]
        if !FPass.identical(values[Int(form.slot)], value) {
            values[Int(form.slot)] = value
            changedSlots.append(form.slot)
        }
        if let column = columns[Int(form.sheet)][Int(form.column)] {
            while column.pending < column.formulas.count, state[Int(column.formulas[column.pending])] == 2 { column.pending += 1 }
        }
        if let refs = form.parsed?.refs { for r in refs where r.rows > 32 && !looped[f] { checked.insert(r) } }
    }

    private static func identical(_ a: FVal, _ b: FVal) -> Bool {
        switch (a, b) {
        case (.number(let x), .number(let y)): return x == y
        case (.text(let x), .text(let y)): return x.utf8.elementsEqual(y.utf8)   // «é» двумя способами — разный текст
        case (.bool(let x), .bool(let y)): return x == y
        case (.error(let x), .error(let y)): return x == y
        default: return false
        }
    }

    private var unknown: [Int] = []
    private var evaluated = 0

    private func evaluate(_ f: Int) -> FVal {
        let form = formulas[f]
        current = f
        sawUnknown = form.parsed == nil
        var result = FVal.error(.name)
        if let node = form.parsed?.node {
            result = settle(eval(node, array: false))
            if case .empty = result { result = .number(0) }
            if case .number(let n) = result { result = n.isFinite ? .number(n == 0 ? 0 : n) : .error(.num) }
        }
        if sawUnknown {
            // Сохранённое значение не трогаем; его нет — как в Excel, «#NAME?».
            unknown.append(f)
            let saved = values[Int(form.slot)]
            return saved.isEmpty ? .error(.name) : saved
        }
        return result
    }

    private func collect(_ done: inout DocFormula.Results) {
        done.report.evaluated = evaluated
        for f in unknown { done.report.unknown[Int(formulas[f].sheet), default: []].insert(ref(f)) }
        if stop == .limit {
            for f in formulas.indices where state[f] != 2 { done.report.unfinished[Int(formulas[f].sheet), default: []].insert(ref(f)) }
        }
        var bySheet: [Int: [Int32]] = [:]
        for s in changedSlots { bySheet[Int(place[Int(s)].sheet), default: []].append(s) }
        for (sheet, slots) in bySheet {
            var list: [(CellRef, DocValue)] = []
            list.reserveCapacity(slots.count)
            for s in slots {
                let p = place[Int(s)]
                list.append((CellRef(Int(p.row), Int(p.column)), values[Int(s)].stored))
            }
            done.values[sheet] = list
            done.report.updated[sheet] = list.map(\.0)
        }
    }

    private func ref(_ f: Int) -> CellRef { CellRef(Int(formulas[f].row), Int(formulas[f].column)) }

    // MARK: Доступ к ячейкам

    /// Учесть работу. false — предел исчерпан или расчёт отменён.
    @discardableResult
    func charge(_ n: Int) -> Bool {
        work += n
        // Предел — сразу (сравнение двух чисел), отмена — раз в 65 тысяч действий: она дороже.
        if work > limit, stop == .none { stop = .limit }
        if work >= nextLook {
            nextLook = work + 1 << 16
            if stop == .none { if isCancelled() { stop = .cancelled } else if work > limit { stop = .limit } }
        }
        return stop == .none
    }

    func slot(_ sheet: Int32, _ row: Int32, _ column: Int32) -> Int32 {
        let list = columns[Int(sheet)]
        guard Int(column) < list.count, let k = list[Int(column)] else { return -1 }
        return k.slot(row)
    }

    func cell(_ sheet: Int32, _ row: Int32, _ column: Int32) -> FVal {
        let s = slot(sheet, row, column)
        return s < 0 ? .empty : values[Int(s)]
    }

    /// Все занятые ячейки диапазона, столбец за столбцом. `body` вернул false — хватит.
    func scan(_ r: FRect, _ body: (Int32, Int32, FVal) -> Bool) {
        let list = columns[Int(r.sheet)]
        var c = Int(r.c1)
        while c <= Int(r.c2), c < list.count {
            defer { c += 1 }
            guard let column = list[c], column.last >= r.r1 else { continue }
            if column.dense.isEmpty {
                var k = FPass.lower(column.rows, r.r1)
                let from = k
                while k < column.rows.count, column.rows[k] <= r.r2 {
                    if !body(column.rows[k], Int32(c), values[Int(column.slots[k])]) { return }
                    k += 1
                }
                guard charge(k - from) else { return }
            } else {
                let first = max(r.r1, column.base), end = min(r.r2, column.last)
                guard first <= end else { continue }
                guard charge(Int(end - first) + 1) else { return }
                for row in first...end {
                    let s = column.dense[Int(row - column.base)]
                    if s >= 0, !body(row, Int32(c), values[Int(s)]) { return }
                }
            }
        }
    }

    /// Обрезать «A:A» и «1:5» по занятой части книги.
    func clipped(_ r: FRect) -> FRect {
        var r = r
        if r.r2 == FRect.maxRow { r.r2 = max(r.r1, min(r.r2, usedRow)) }
        if r.c2 == FRect.maxColumn { r.c2 = max(r.c1, min(r.c2, usedColumn)) }
        return r
    }
}
