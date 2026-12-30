import Foundation

/// Один шаг правки книги. Выполненный шаг возвращает шаги, которые вернут всё назад: в них лежат только изменённые
/// ячейки, а не копия книги. Отмена и повтор — это те же шаги.
enum DocStep {
    /// Поставить ячейки как есть (nil — убрать).
    case cells(sheet: Int, [CellRef: DocCell?])
    /// Сменить только вид ячеек: значение и итог формулы остаются какими есть — и при отмене тоже.
    case styles(sheet: Int, [CellRef: DocCellStyle])
    /// Вставить (`count` > 0) или удалить строки либо столбцы. `adjust` — поправить ссылки в формулах всех листов
    /// (при отмене не нужно: прежние формулы сохранены).
    case shift(sheet: Int, rows: Bool, at: Int, count: Int, adjust: Bool)
    /// Переставить строки: на место `top + i` встаёт строка `order[i]`. Формулы правит тот, кто переставляет.
    case permute(sheet: Int, top: Int, order: [Int])
    case widths(sheet: Int, [Int: Double?])
    case frozen(sheet: Int, Int)
    case profiles(sheet: Int, [Int: UUID?])
    /// Какие столбцы живые (nil — обычный).
    case live(sheet: Int, [Int: DocLiveColumn?])
    case insertSheet(Int, DocSheet)
    case removeSheet(Int)
    case rename(Int, String)

    /// Лист, который меняет шаг.
    var sheet: Int {
        switch self {
        case .cells(let s, _), .styles(let s, _), .shift(let s, _, _, _, _), .permute(let s, _, _), .widths(let s, _), .frozen(let s, _), .profiles(let s, _), .live(let s, _): s
        case .insertSheet(let s, _), .removeSheet(let s), .rename(let s, _): s
        }
    }

    /// Выполнить. Возвращает шаги отмены в том порядке, в каком их выполнять.
    func apply(to book: inout DocBook) -> [DocStep] {
        switch self {
        case .cells(let s, let new):
            var old: [CellRef: DocCell?] = [:]
            old.reserveCapacity(new.count)
            for (ref, cell) in new {
                old.updateValue(book.sheets[s].cells[ref], forKey: ref)
                book.sheets[s].cells[ref] = cell.flatMap { $0.isBlank ? nil : $0 }
            }
            return [.cells(sheet: s, old)]
        case .styles(let s, let new):
            var old: [CellRef: DocCellStyle] = [:]
            old.reserveCapacity(new.count)
            for (ref, style) in new {
                var cell = book.sheets[s].cells[ref] ?? DocCell()
                old[ref] = cell.style
                cell.style = style
                book.sheets[s].cells[ref] = cell.isBlank ? nil : cell
            }
            return [.styles(sheet: s, old)]
        case .widths(let s, let new):
            var old: [Int: Double?] = [:]
            for (c, w) in new { old.updateValue(book.sheets[s].widths[c], forKey: c); book.sheets[s].widths[c] = w }
            return [.widths(sheet: s, old)]
        case .frozen(let s, let n):
            let old = book.sheets[s].frozenRows
            book.sheets[s].frozenRows = max(0, n)
            return [.frozen(sheet: s, old)]
        case .profiles(let s, let new):
            var old: [Int: UUID?] = [:]
            for (r, id) in new { old.updateValue(book.sheets[s].profiles[r], forKey: r); book.sheets[s].profiles[r] = id }
            return [.profiles(sheet: s, old)]
        case .live(let s, let new):
            var old: [Int: DocLiveColumn?] = [:]
            for (c, kind) in new { old.updateValue(book.sheets[s].live[c], forKey: c); book.sheets[s].live[c] = kind }
            return [.live(sheet: s, old)]
        case .insertSheet(let i, let sheet):
            book.sheets.insert(sheet, at: i)
            return [.removeSheet(i)]
        case .removeSheet(let i):
            let name = book.sheets[i].name
            var kept: [DocStep] = []
            // Ссылки на удалённый лист становятся «#REF!»; номера листов — уже после возврата листа на место.
            for s in book.sheets.indices where s != i {
                let home = book.sheets[s].name
                let old = Self.rewrite(&book.sheets[s]) { DocFormula.adjusted($0, home: home, target: name, .removed) }
                if !old.isEmpty { kept.append(.cells(sheet: s, old)) }
            }
            return [.insertSheet(i, book.sheets.remove(at: i))] + kept
        case .rename(let i, let name):
            let old = book.sheets[i].name
            book.sheets[i].name = name
            var back: [DocStep] = [.rename(i, old)]
            for s in book.sheets.indices {
                let home = book.sheets[s].name
                let kept = Self.rewrite(&book.sheets[s]) { DocFormula.adjusted($0, home: home, target: old, .renamed(to: name)) }
                if !kept.isEmpty { back.append(.cells(sheet: s, kept)) }
            }
            return back
        case .permute(let s, let top, let order):
            var place = [Int](repeating: 0, count: order.count)
            for (new, old) in order.enumerated() { place[old - top] = top + new }
            func to(_ r: Int) -> Int { r >= top && r < top + place.count ? place[r - top] : r }
            Self.rekey(&book.sheets[s]) { CellRef(to($0.row), $0.column) }
            book.sheets[s].profiles = Dictionary(uniqueKeysWithValues: book.sheets[s].profiles.map { (to($0.key), $0.value) })
            return [.permute(sheet: s, top: top, order: place)]
        case .shift(let s, let rows, let at, let count, let adjust):
            return shift(&book, s, rows, at, count, adjust)
        }
    }

    private func shift(_ book: inout DocBook, _ s: Int, _ rows: Bool, _ at: Int, _ count: Int, _ adjust: Bool) -> [DocStep] {
        let removedEnd = count < 0 ? at - count : at
        func index(_ r: CellRef) -> Int { rows ? r.row : r.column }
        func gone(_ i: Int) -> Bool { i >= at && i < removedEnd }
        var saved: [Int: [CellRef: DocCell?]] = [:]
        if count < 0 { for (ref, cell) in book.sheets[s].cells where gone(index(ref)) { saved[s, default: [:]][ref] = .some(cell) } }
        // Вставка выталкивает крайние ячейки за лист. Их тоже надо помнить: без этого отмена их не возвращала.
        if count > 0 {
            let edge = (rows ? DocRefs.maxRows : DocRefs.maxColumns) - count
            for (ref, cell) in book.sheets[s].cells where index(ref) >= at && index(ref) >= edge { saved[s, default: [:]][ref] = .some(cell) }
        }
        if adjust {
            let name = book.sheets[s].name, n = abs(count)
            let edit: DocFormula.Edit = rows ? (count > 0 ? .insertRows(at: at, count: n) : .removeRows(at: at, count: n))
                : (count > 0 ? .insertColumns(at: at, count: n) : .removeColumns(at: at, count: n))
            for i in book.sheets.indices {
                let home = book.sheets[i].name
                let kept = Self.rewrite(&book.sheets[i]) { DocFormula.adjusted($0, home: home, target: name, edit) }
                saved[i, default: [:]].merge(kept) { a, _ in a }
            }
        }
        let limit = rows ? DocRefs.maxRows : DocRefs.maxColumns
        Self.rekey(&book.sheets[s]) { ref in
            let i = index(ref)
            if i < at { return ref }
            if gone(i) || i + count >= limit { return nil }
            return rows ? CellRef(i + count, ref.column) : CellRef(ref.row, i + count)
        }
        var back: [DocStep] = [.shift(sheet: s, rows: rows, at: at, count: -count, adjust: false)]
        back += saved.sorted { $0.key < $1.key }.filter { !$0.value.isEmpty }.map { .cells(sheet: $0.key, $0.value) }
        // Вставка выталкивает за край листа и связи с профилями, ширины, живые столбцы: в листе им не место
        // (их не пишет .xlsx и не видит сетка), а отмена возвращает их отдельным шагом.
        func off(_ i: Int) -> Bool { (i >= at && i < removedEnd) || (count > 0 && i >= at && i + count >= limit) }
        func moved<V>(_ d: [Int: V]) -> [Int: V] {
            var out: [Int: V] = [:]
            for (i, v) in d where !off(i) { out[i < at ? i : i + count] = v }
            return out
        }
        if rows {
            let lost = book.sheets[s].profiles.filter { off($0.key) }
            if !lost.isEmpty { back.append(.profiles(sheet: s, lost.mapValues { .some($0) })) }
            book.sheets[s].profiles = moved(book.sheets[s].profiles)
            let f = book.sheets[s].frozenRows
            let new = count > 0 ? (at < f ? f + count : f) : f - max(0, min(f, removedEnd) - at)
            if new != f { book.sheets[s].frozenRows = max(0, new); back.append(.frozen(sheet: s, f)) }
        } else {
            let lost = book.sheets[s].widths.filter { off($0.key) }
            if !lost.isEmpty { back.append(.widths(sheet: s, lost.mapValues { .some($0) })) }
            book.sheets[s].widths = moved(book.sheets[s].widths)
            let dead = book.sheets[s].live.filter { off($0.key) }
            if !dead.isEmpty { back.append(.live(sheet: s, dead.mapValues { .some($0) })) }
            book.sheets[s].live = moved(book.sheets[s].live)
        }
        return back
    }

    /// Переписать формулы листа; возвращает прежние ячейки, где формула изменилась.
    private static func rewrite(_ sheet: inout DocSheet, _ change: (String) -> String) -> [CellRef: DocCell?] {
        var kept: [CellRef: DocCell?] = [:], changed: [(CellRef, String)] = []
        for (ref, cell) in sheet.cells {
            guard let f = cell.formula else { continue }
            let new = change(f)
            if new != f { kept[ref] = .some(cell); changed.append((ref, new)) }
        }
        // Запись — после обхода: правка словаря посреди обхода копировала его целиком (на миллионе ячеек это заметно).
        for (ref, new) in changed { sheet.cells[ref]?.formula = new }
        return kept
    }

    private static func rekey(_ sheet: inout DocSheet, _ key: (CellRef) -> CellRef?) {
        let old = sheet.cells
        sheet.cells = [:]
        var new: [CellRef: DocCell] = [:]
        new.reserveCapacity(old.count)
        for (ref, cell) in old { if let k = key(ref) { new[k] = cell } }
        sheet.cells = new
    }
}

/// Скопированный кусок таблицы. Живёт только в памяти программы: в общий буфер уходит обычный текст и метка.
struct DocClip: Sendable {
    var token: String
    var origin: CellRef
    var rows: Int
    var columns: Int
    var cells: [CellRef: DocCell]
    /// Вырезано: при вставке ссылки в формулах не сдвигаются.
    var cut = false
    /// Связи скопированных целиком строк и вид скопированных целиком столбцов, номера от начала куска.
    var profiles: [Int: UUID] = [:]
    var live: [Int: DocLiveColumn] = [:]
}

/// Таблица текстом: табуляция между столбцами, строка на строку — так её понимают Excel, Numbers и сайты.
enum DocTabText {
    static func write(_ rows: [[String]]) -> String {
        rows.map { $0.map(quote).joined(separator: "\t") }.joined(separator: "\n")
    }
    private static func quote(_ s: String) -> String {
        guard s.contains(where: { $0 == "\t" || $0.isNewline || $0 == "\"" }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    static func read(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = String.UnicodeScalarView()
        var quoted = false, start = true, skipLF = false
        var it = text.unicodeScalars.makeIterator()
        var pending: Unicode.Scalar?
        func endField() { row.append(String(field)); field.removeAll(); start = true }
        while let ch = pending ?? it.next() {
            pending = nil
            if quoted {
                if ch == "\"" {
                    let n = it.next()
                    if n == "\"" { field.append("\"") } else { quoted = false; pending = n }
                } else { field.append(ch) }
                continue
            }
            if skipLF { skipLF = false; if ch == "\n" { continue } }
            switch ch {
            case "\"" where start: quoted = true; start = false
            case "\t": endField()
            case "\n", "\r", "\u{2028}": endField(); rows.append(row); row = []; skipLF = ch == "\r"
            default: field.append(ch); start = false
            }
        }
        if !field.isEmpty || !row.isEmpty { endField(); rows.append(row) }
        return rows
    }
}

/// Протяжка угла: чем продолжить ряд.
enum DocSeries {
    /// `source` — исходные ячейки по порядку, `count` — сколько продолжить; `back` — тянут вверх или влево.
    static func next(_ source: [DocCell], count: Int, back: Bool) -> [DocCell] {
        guard !source.isEmpty, count > 0 else { return [] }
        let src = back ? source.reversed() : source
        let isDate = src[0].style.format == .date || src[0].style.format == .dateTime
        let plain = src.allSatisfy { $0.formula == nil }
        let numbers = src.compactMap { c -> Double? in if case .number(let n) = c.value { n } else { nil } }
        func made(_ value: (Int) -> DocValue) -> [DocCell] {
            (0..<count).map { i in var c = src[i % src.count]; c.value = value(i + 1); return c }
        }
        if plain, numbers.count == src.count {
            if isDate, let months = monthStep(numbers, single: src.count == 1) {
                return made { i in .number(addMonths(numbers[numbers.count - 1], months * i)) }
            }
            let last = numbers[numbers.count - 1]
            if src.count > 1 {
                let step = last - numbers[numbers.count - 2]
                let even = zip(numbers, numbers.dropFirst()).allSatisfy { abs(($1 - $0) - step) < 1e-9 * max(1, abs(step)) }
                if even { return made { i in .number(clean(last + step * Double(i))) } }
            } else if isDate { return made { i in .number(last + (back ? -1 : 1) * Double(i)) } }
        }
        // «Товар 1» → «Товар 2».
        if plain, src.count == 1, case .text(let t) = src[0].value {
            let tail = t.reversed().prefix { $0.isASCII && $0.isNumber }.count
            if tail > 0, tail < 10, tail < t.count, let n = Int(t.suffix(tail)) {
                return made { i in
                    let v = String(max(0, back ? n - i : n + i))
                    return .text(t.dropLast(tail) + String(repeating: "0", count: t.suffix(tail).first == "0" ? max(0, tail - v.count) : 0) + v)
                }
            }
        }
        return (0..<count).map { src[$0 % src.count] }
    }

    /// Погрешность дробного шага убирается печатью в 14 знаков; целое, которое хранится точно, остаётся как есть
    /// (15-значные номера округлялись до сотен).
    private static func clean(_ n: Double) -> Double {
        if n == n.rounded(), abs(n) < 9_007_199_254_740_992 { return n }
        return Double(String(format: "%.14g", n)) ?? n
    }

    /// Первое число каждого месяца и подобное: шаг в месяцах, если день везде один.
    private static func monthStep(_ n: [Double], single: Bool) -> Int? {
        guard !single else { return nil }
        let p = n.compactMap(DocDate.parts)
        guard p.count == n.count, p.allSatisfy({ $0.day == p[0].day }), n.allSatisfy({ $0 == $0.rounded() }) else { return nil }
        let m = p.map { $0.year * 12 + $0.month }
        let step = m[1] - m[0]
        return step != 0 && zip(m, m.dropFirst()).allSatisfy { $1 - $0 == step } ? step : nil
    }
    private static func addMonths(_ n: Double, _ months: Int) -> Double {
        guard let p = DocDate.parts(n) else { return n }
        let m = p.year * 12 + p.month - 1 + months
        let year = m / 12, month = m % 12 + 1
        return DocDate.serial(year: year, month: month, day: min(p.day, DocDate.days(in: month, of: year))) ?? n
    }
}
