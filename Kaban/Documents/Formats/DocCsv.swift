import Foundation

/// .csv и .tsv для «Документов». Отличия от `CsvCodec`: пустые строки остаются на месте, числа и даты становятся
/// числами и датами, есть пределы. Формул в таком файле нет: «=…» всегда остаётся текстом.
enum DocCsv {
    // MARK: Чтение

    static func read(_ data: Data, tab: Bool, limits: XlsxLimits) throws -> (book: DocBook, loss: DocLoss) {
        var text = try self.text(data)
        if text.unicodeScalars.first == "\u{FEFF}" { text.unicodeScalars.removeFirst() }
        var delimiter = tab ? UInt8(9) : nil
        // Подсказка Excel первой строкой: «sep=;».
        if text.hasPrefix("sep="), let line = text.split(whereSeparator: \.isNewline).first, line.utf8.count == 5 {
            delimiter = line.utf8.last
            // Снимается один перевод строки: пустые строки после подсказки — уже строки таблицы.
            text = String(text.dropFirst(5))
            if text.first?.isNewline == true { text.removeFirst() }
        }
        text.makeContiguousUTF8()
        let sep = delimiter ?? self.delimiter(text)
        var budget = DocBudget(limits)
        var raw: [(ref: CellRef, text: String, plain: Bool)] = []
        try fields(text, sep, limits: limits) { ref, field in
            // Апостроф перед «=» и «+» ставит наша же выгрузка: он снимается, а значение остаётся текстом.
            let clean = CsvCodec.unescapeFormula(field)
            try budget.take(DocCell(value: .text(clean)))
            raw.append((ref, clean, clean.utf8.count == field.utf8.count))
        }
        // «1,5» — число только в файле, где столбцы делит не запятая; тогда «1.5» там не число, а, скажем, дата или версия.
        // «12,5%» — тоже число с запятой: знак процента перед проверкой снимается, как и при разборе поля.
        let comma = sep != 44 && raw.contains { $0.text.utf8.contains(44) && isNumber($0.text.hasSuffix("%") ? String($0.text.dropLast()) : $0.text, mark: 44) }
        var sheet = DocSheet(name: "1")
        sheet.cells.reserveCapacity(raw.count)
        for r in raw { sheet.cells[r.ref] = r.plain ? cell(r.text, mark: comma ? 44 : 46) : DocCell(value: .text(r.text)) }
        return (DocBook(sheets: [sheet]), DocLoss())
    }

    /// UTF-8 и UTF-16 с меткой и без; прочее — Windows-1251, как сохраняет русский Excel.
    static func text(_ d: Data) throws -> String {
        // Метка UTF-8 решает сразу: иначе один нулевой знак в ячейке (бывает в чужих .xlsx) выдавал файл за UTF-16,
        // и наша же выгрузка открывалась иероглифами.
        if d.starts(with: [0xEF, 0xBB, 0xBF]), let s = String(data: d, encoding: .utf8) {
            return s.utf8.contains(0) ? s.replacingOccurrences(of: "\0", with: "") : s
        }
        if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) {
            guard let s = String(data: d, encoding: .utf16) else { throw DocFileError.damaged }
            return s
        }
        // Нулевой байт в обычном тексте не встречается. В UTF-16 нулём становится половина каждого латинского знака и разделителя.
        let head = d.prefix(4000)
        var zeros = [0, 0]
        for (i, b) in head.enumerated() where b == 0 { zeros[i & 1] += 1 }
        if zeros[0] + zeros[1] > 0 {
            guard d.count & 1 == 0, min(zeros[0], zeros[1]) * 10 <= max(zeros[0], zeros[1]),
                  let s = String(data: d, encoding: zeros[1] > zeros[0] ? .utf16LittleEndian : .utf16BigEndian) else { throw DocFileError.damaged }
            return s
        }
        if let s = String(data: d, encoding: .utf8) { return s }
        if let s = String(data: d, encoding: .windowsCP1251) { return s }
        // Единственный байт, которого в Windows-1251 нет, — 0x98.
        guard let s = String(data: Data(d.map { $0 == 0x98 ? 0x3F : $0 }), encoding: .windowsCP1251) else { throw DocFileError.damaged }
        return s
    }

    /// Разделитель — тот, которого в первых строках поровну: заголовок-предложение с запятой выбор не сбивает.
    static func delimiter(_ text: String) -> UInt8 {
        var lines: [[Int]] = []
        var now = [0, 0, 0, 0], quoted = false, empty = true
        for b in text.utf8.prefix(64_000) {
            if b == 34 { quoted.toggle(); empty = false; continue }
            if quoted { continue }
            if b == 10 || b == 13 {
                if !empty { lines.append(now) }
                now = [0, 0, 0, 0]; empty = true
                if lines.count == 50 { break }
                continue
            }
            empty = false
            if b == 44 { now[0] += 1 } else if b == 59 { now[1] += 1 } else if b == 9 { now[2] += 1 } else if b == 124 { now[3] += 1 }
        }
        if !empty, lines.count < 50 { lines.append(now) }
        var best = (score: 0, each: 0, index: 0)
        for i in 0..<4 {
            var seen: [Int: Int] = [:]
            for l in lines where l[i] > 0 { seen[l[i], default: 0] += 1 }
            guard let top = seen.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { continue }
            if (top.value, top.key) > (best.score, best.each) { best = (top.value, top.key, i) }
        }
        // Поровну запятых и точек с запятой («1,25;2,50»): если каждая запятая стоит между цифрами, это дробные числа,
        // а столбцы делит точка с запятой.
        if best.index == 0, lines.contains(where: { $0[1] > 0 }) {
            var seen: [Int: Int] = [:]
            for l in lines where l[1] > 0 { seen[l[1], default: 0] += 1 }
            if (seen.values.max() ?? 0) >= best.score, decimalCommasOnly(text) { return 59 }
        }
        return [44, 59, 9, 124][best.index]   // «|» — последним: при равенстве выигрывают привычные разделители
    }

    /// Все запятые вне кавычек стоят между двумя цифрами.
    private static func decimalCommasOnly(_ text: String) -> Bool {
        var quoted = false, before: UInt8 = 0, pending = false
        for b in text.utf8.prefix(64_000) {
            if pending { guard b >= 48, b <= 57 else { return false }; pending = false }
            if b == 34 { quoted.toggle() } else if b == 44, !quoted {
                guard before >= 48, before <= 57 else { return false }
                pending = true
            }
            before = b
        }
        return true
    }

    /// Поля по RFC 4180; пустые поля не отдаются, но место занимают.
    private static func fields(_ text: String, _ sep: UInt8, limits: XlsxLimits, _ take: (CellRef, String) throws -> Void) throws {
        try text.utf8.withContiguousStorageIfAvailable { b in
            var row = 0, column = 0, i = 0
            let n = b.count
            var buffer: [UInt8] = []
            while i < n {
                buffer.removeAll(keepingCapacity: true)
                if b[i] == 34 {
                    i += 1
                    while i < n {
                        if b[i] == 34 {
                            if i + 1 < n, b[i + 1] == 34 { buffer.append(34); i += 2; continue }
                            i += 1; break
                        }
                        buffer.append(b[i]); i += 1
                    }
                }
                let start = i
                while i < n, b[i] != sep, b[i] != 10, b[i] != 13 { i += 1 }
                let size = buffer.count + i - start
                if size > 0 {
                    guard size <= limits.cellBytes, row < limits.rows, column < DocXlsxFormula.maxColumn else { throw DocFileError.tooBig }
                    let s: String
                    if buffer.isEmpty { s = String(decoding: b[start..<i], as: UTF8.self) } else {
                        buffer.append(contentsOf: b[start..<i])
                        s = String(decoding: buffer, as: UTF8.self)
                    }
                    try take(CellRef(row, column), s)
                }
                guard i < n else { break }
                if b[i] == sep { column += 1; i += 1; continue }
                i += b[i] == 13 && i + 1 < n && b[i + 1] == 10 ? 2 : 1
                row += 1; column = 0
                if row & 0xFFF == 0, Task.isCancelled { throw CancellationError() }
            }
        }
    }

    // MARK: Что в поле

    /// Число — только то, что вернётся из числа таким же: без нулей впереди, без «+», до 11 цифр целой части
    /// (дальше Excel показывает 1,23E+11), с дробной частью — до 18 цифр всего. Остальное, номера и коды, — текст.
    static func isNumber(_ s: String, mark: UInt8) -> Bool {
        var whole = 0, part = 0, dot = false, zero = false, first = true
        for c in s.utf8 {
            if first, c == 45 { first = false; continue }
            first = false
            if c == mark { if dot || whole == 0 { return false }; dot = true; continue }
            guard c >= 48, c <= 57 else { return false }
            if dot { part += 1 } else { if whole == 0 { zero = c == 48 }; whole += 1 }
        }
        return whole > 0 && whole <= 11 && whole + part <= 18 && !(zero && whole > 1) && dot == (part > 0)
    }

    static func cell(_ s: String, mark: UInt8) -> DocCell {
        guard let first = s.utf8.first, s.utf8.count <= 40 else { return DocCell(value: .text(s)) }
        if (first >= 48 && first <= 57) || first == 45 {
            let percent = s.hasSuffix("%")
            let body = percent ? String(s.dropLast()) : s
            if isNumber(body, mark: mark), body != "-0", let d = Double(mark == 44 ? body.replacingOccurrences(of: ",", with: ".") : body) {
                let part = body.utf8.firstIndex(of: mark).map { body.utf8.distance(from: $0, to: body.utf8.endIndex) - 1 } ?? 0
                if percent { return DocCell(value: .number(d / 100), style: DocCellStyle(format: .percent, decimals: part)) }
                // «1.50»: нули в конце — часть вида, без него осталось бы «1.5».
                let tail = part > 0 && body.hasSuffix("0")
                return DocCell(value: .number(d), style: tail ? DocCellStyle(format: .number, decimals: part) : .plain)
            }
            if let d = date(s) { return d }
            // «1e-07» пишем мы сами; «1e5» без знака чаще кусок кода, чем число.
            if let e = s.firstIndex(of: "e"), isNumber(String(s[..<e]), mark: 46), "+-".contains(s[s.index(after: e)...].first ?? " "),
               let d = Double(s), d.isFinite { return DocCell(value: .number(d)) }
        } else if s == "TRUE" || s == "ИСТИНА" {
            return DocCell(value: .bool(true))
        } else if s == "FALSE" || s == "ЛОЖЬ" {
            return DocCell(value: .bool(false))
        }
        return DocCell(value: .text(s))
    }

    /// «2026-12-27», «27.12.2026», оба вида — с временем; «14:30:00». «12/27/2026» остаётся текстом: день и месяц там не угадать.
    private static func date(_ s: String) -> DocCell? {
        if let d = DocNumberFormat.iso(s) {
            return DocCell(value: .number(d.serial), style: DocCellStyle(format: d.time ? .dateTime : .date))
        }
        let u = Array(s.utf8)
        if u.count == 8, let t = DocNumberFormat.clock(s) {
            return DocCell(value: .number(t), style: DocCellStyle(format: .dateTime, pattern: "h:mm:ss"))
        }
        guard u.count >= 10, u[2] == 46, u[5] == 46 else { return nil }
        let turned = String(decoding: u[6..<10] + [45] + u[3..<5] + [45] + u[0..<2] + u[10...], as: UTF8.self)
        guard let d = DocNumberFormat.iso(turned) else { return nil }
        return DocCell(value: .number(d.serial), style: DocCellStyle(format: d.time ? .dateTime : .date))
    }

    // MARK: Запись

    static func write(_ book: DocBook, sheet index: Int) throws -> (data: Data, loss: DocLoss) {
        guard book.sheets.indices.contains(index) else { throw DocFileError.unsupported }
        let s = book.sheets[index], used = s.used
        guard used.rows * max(used.columns, 1) <= 20_000_000 else { throw DocFileError.tooBig }
        var loss = DocLossList()
        let others = book.sheets.enumerated().filter { $0.offset != index }.map(\.element.name)
        if !others.isEmpty {
            let list = others.prefix(5).joined(separator: ", ") + (others.count > 5 ? "…" : "")
            loss.add(String(localized: "другие листы (в .csv помещается один): \(list)"))
        }
        loss.add(String(localized: "формулы: записаны их итоги"), if: s.cells.values.contains { $0.formula != nil })
        loss.add(String(localized: "вид ячеек, ширина столбцов и закрепление"),
                 if: s.frozenRows > 0 || !s.widths.isEmpty || s.cells.values.contains { $0.style != .plain })
        loss.add(String(localized: "связь строк с профилями"), if: !s.profiles.isEmpty)
        var out = Data(CsvCodec.bom.utf8)
        for r in 0..<used.rows {
            if r & 0xFFF == 0, Task.isCancelled { throw CancellationError() }
            for c in 0..<used.columns {
                if c > 0 { out.append(44) }
                guard let cell = s.cells[CellRef(r, c)] else { continue }
                let text = field(cell)
                // Первое поле вида «sep=x» при открытии сошло бы за подсказку Excel о разделителе: оно пишется в кавычках.
                if r == 0, c == 0, text.hasPrefix("sep=") { out.append(contentsOf: "\"\(text)\"".utf8) } else { out.append(contentsOf: text.utf8) }
            }
            out.append(contentsOf: [13, 10])
        }
        return (out, loss.loss)
    }

    /// Числа — с точкой и без разрядов, даты — «2026-12-27»: так их одинаково понимают Excel, Numbers и Google.
    private static func field(_ cell: DocCell) -> String {
        switch cell.value {
        case .empty: return ""
        case .bool(let b): return b ? "TRUE" : "FALSE"
        case .error(let e): return CsvCodec.escape(e)
        // Нулевой знак в .csv не пишется: программы обрывают на нём строку или принимают файл за UTF-16.
        case .text(let t): return CsvCodec.escape(t.utf8.contains(0) ? t.replacingOccurrences(of: "\0", with: "") : t)
        case .number(let d):
            if let t = DocNumberFormat.dateText(d, cell.style) { return t }
            let percent = cell.style.format == .percent
            // Умножение на 100 даёт хвост вида 14.000000000000002: лишнее срезается пятнадцатью цифрами.
            let v = percent ? Double(String(format: "%.15g", d * 100)) ?? d * 100 : d
            guard var s = DocNumberFormat.plain(v) else { return "#NUM!" }
            if let n = cell.style.decimals, n > 0, n <= 15, abs(v) < 1e11, cell.style.format != .general {
                let padded = String(format: "%.\(n)f", v)
                if Double(padded) == v { s = padded }
            }
            return percent ? s + "%" : s
        }
    }
}
