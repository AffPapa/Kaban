import AppKit

/// Где что лежит на листе: края столбцов и высота строки. Строки все одной высоты, поэтому место ячейки — умножение.
/// При фильтре часть строк скрыта: «строка по счёту на экране» (`line`) и номер строки листа расходятся, переводят
/// `row(line:)` и `line(row:)`. Без фильтра это одно и то же число.
struct DocGridGeometry: Equatable {
    static let rowHeight: CGFloat = 22
    static let headerHeight: CGFloat = 24
    /// Левые края столбцов и правый край последнего.
    private(set) var edges: [CGFloat] = [0]
    private(set) var rows = 0
    /// Сколько верхних строк стоит на месте.
    private(set) var frozen = 0
    var columns: Int { edges.count - 1 }
    /// Фильтр: строки с данными (ниже закреплённых), которые показаны, по возрастанию; nil — показаны все.
    private(set) var shown: [Int]?
    /// С этой строки данные кончились: дальше показано всё.
    private(set) var tail = 0

    init() {}
    init(widths: [Int: Double], rows: Int, columns: Int, frozen: Int, shown: [Int]? = nil, tail: Int = 0) {
        self.rows = rows
        self.frozen = min(frozen, rows)
        // Список готовит сетка (`DocGridView.rebuild`): строки от `frozen` до `tail`, по возрастанию.
        if let shown { self.tail = min(max(tail, self.frozen), rows); self.shown = shown }
        edges.reserveCapacity(columns + 1)
        var x: CGFloat = 0
        for c in 0..<columns { x += CGFloat(widths[c] ?? DocSheetController.defaultWidth); edges.append(x) }
    }
    var width: CGFloat { edges[edges.count - 1] }
    /// Сколько строк на экране по счёту (вместе с закреплёнными).
    var lines: Int { shown.map { frozen + $0.count + (rows - tail) } ?? rows }
    /// Высота прокручиваемой части.
    var bodyHeight: CGFloat { CGFloat(lines - frozen) * Self.rowHeight }

    /// Номер строки листа по её счёту на экране.
    func row(line: Int) -> Int {
        guard let shown, line >= frozen else { return line }
        let k = line - frozen
        return k < shown.count ? shown[k] : tail + (k - shown.count)
    }
    /// Какая по счёту на экране строка листа; у скрытой — место следующей показанной.
    func line(row: Int) -> Int {
        guard let shown, row >= frozen else { return row }
        if row >= tail { return frozen + shown.count + (row - tail) }
        var lo = 0, hi = shown.count
        while lo < hi { let m = (lo + hi) / 2; if shown[m] < row { lo = m + 1 } else { hi = m } }
        return frozen + lo
    }
    func isShown(_ r: Int) -> Bool { shown == nil || r < frozen || r >= tail || row(line: line(row: r)) == r }
    /// Верх строки в части листа, которая начинается со строки `first`.
    func y(_ row: Int, first: Int) -> CGFloat { CGFloat(line(row: row) - first) * Self.rowHeight }

    func column(at x: CGFloat) -> Int {
        var lo = 0, hi = max(columns - 1, 0)
        while lo < hi { let m = (lo + hi + 1) / 2; if edges[m] <= x { lo = m } else { hi = m - 1 } }
        return lo
    }
    func x(_ c: Int) -> CGFloat { edges[min(max(c, 0), columns)] }
    /// Прямоугольник куска; `first` — с какой строки начинается эта часть листа.
    func rect(_ r: DocRange, first: Int) -> NSRect {
        let bottom = min(r.bottom, rows - 1), x0 = x(r.left), x1 = x(min(r.right, columns - 1) + 1)
        let top = line(row: r.top), end = shown == nil ? bottom + 1 : line(row: bottom + 1)
        return NSRect(x: x0, y: CGFloat(top - first) * Self.rowHeight, width: x1 - x0, height: CGFloat(max(end - top, 0)) * Self.rowHeight)
    }
}

/// Шрифты, цвета и рисование ячеек.
@MainActor
enum DocGridPaint {
    static let size: CGFloat = 13
    private static let fonts: [NSFont] = {
        let m = NSFontManager.shared
        let r = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular), b = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        return [r, b, m.convert(r, toHaveTrait: .italicFontMask), m.convert(b, toHaveTrait: .italicFontMask)]
    }()
    static func font(bold: Bool, italic: Bool = false) -> NSFont { fonts[(bold ? 1 : 0) + (italic ? 2 : 0)] }
    static func width(_ s: String, bold: Bool) -> CGFloat { (s as NSString).size(withAttributes: [.font: font(bold: bold)]).width }

    static var accent: NSColor { .controlAccentColor }
    static var line: NSColor { NSColor.separatorColor }

    // MARK: Цвета «RRGGBB»

    static func rgb(_ hex: String) -> (r: CGFloat, g: CGFloat, b: CGFloat)? {
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        return (CGFloat(v >> 16 & 255) / 255, CGFloat(v >> 8 & 255) / 255, CGFloat(v & 255) / 255)
    }
    static func color(_ hex: String) -> NSColor? { rgb(hex).map { NSColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: 1) } }
    private static func luminance(_ c: (r: CGFloat, g: CGFloat, b: CGFloat)) -> CGFloat {
        func f(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b)
    }
    private static func contrast(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
    static func contrast(_ a: String, _ b: String) -> CGFloat {
        guard let x = rgb(a), let y = rgb(b) else { return 1 }
        return contrast(luminance(x), luminance(y))
    }

    /// Цвет текста, который читается: свой, если он виден на своём фоне; иначе чёрный или белый по заливке, без заливки — обычный.
    static func ink(_ s: DocCellStyle, dark: Bool) -> NSColor {
        let back = s.fill.flatMap(rgb).map(luminance) ?? (dark ? 0.013 : 1)
        if let c = s.color, let v = rgb(c), contrast(luminance(v), back) >= 2 { return color(c) ?? .labelColor }
        guard s.fill != nil else { return .labelColor }
        return contrast(0, back) >= contrast(1, back) ? .black : .white
    }

    private struct LineKey: Hashable { var text: String, bold: Bool, italic: Bool, fill: String?, color: String?, error: Bool, faint: Bool, dark: Bool }
    /// Готовые строки: при прокрутке и ходьбе по листу текст не раскладывается заново.
    private static var lines: [LineKey: (line: CTLine, width: CGFloat)] = [:]
    /// Сменилось оформление — цвета готовых строк устарели.
    static func forget() { lines = [:] }

    private static func line(_ text: String, _ s: DocCellStyle, error: Bool, faint: Bool = false, dark: Bool) -> (line: CTLine, width: CGFloat) {
        let k = LineKey(text: text, bold: s.bold, italic: s.italic, fill: s.fill, color: s.color, error: error, faint: faint, dark: dark)
        if let l = lines[k] { return l }
        var color = error ? NSColor.systemRed : ink(s, dark: dark)
        if faint { color = color.withAlphaComponent(0.6) }
        // Цвет берётся сразу для нынешнего оформления: `cgColor` живых цветов считается по нему.
        let attrs: [NSAttributedString.Key: Any] = [.font: font(bold: s.bold, italic: s.italic), NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor]
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let made = (line: l, width: CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)))
        if lines.count > 6000 { lines.removeAll(keepingCapacity: true) }
        lines[k] = made
        return made
    }

    static func alignment(_ c: DocCell) -> NSTextAlignment {
        switch c.style.align {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        case .natural:
            switch c.value {
            case .number: return .right
            case .bool, .error: return .center
            default: return .left
            }
        }
    }

    // MARK: Рисование куска листа

    /// Нарисовать ячейки `rows` × `cols`. `first` — строка, с которой начинается эта часть листа.
    static func cells(_ sheet: DocSheet, _ g: DocGridGeometry, rows: ClosedRange<Int>, cols: ClosedRange<Int>, first: Int, dark: Bool,
                      hits: Set<CellRef>, hidden: CellRef?, locale: DocLocale, doubtful: (CellRef, DocCell) -> Bool = { _, _ in false }) {
        cells(sheet, g, rows: Array(rows), cols: cols, first: first, dark: dark, hits: hits, hidden: hidden, locale: locale, doubtful: doubtful)
    }
    /// То же по списку строк: при фильтре показанные строки идут не подряд.
    static func cells(_ sheet: DocSheet, _ g: DocGridGeometry, rows: [Int], cols: ClosedRange<Int>, first: Int, dark: Bool,
                      hits: Set<CellRef>, hidden: CellRef?, locale: DocLocale, doubtful: (CellRef, DocCell) -> Bool = { _, _ in false }) {
        let cells = sheet.cells, h = DocGridGeometry.rowHeight
        guard let ctx = NSGraphicsContext.current?.cgContext, let top = rows.first, let bottom = rows.last else { return }
        let area = g.rect(DocRange(top, cols.lowerBound, bottom, cols.upperBound), first: first)

        // Сетка — под заливкой: залитый кусок выглядит цельным.
        line.setFill()
        for r in rows { NSRect(x: area.minX, y: g.y(r, first: first) + h - 1, width: area.width, height: 1).fill() }
        for c in cols { NSRect(x: g.x(c + 1) - 1, y: area.minY, width: 1, height: area.height).fill() }

        var texts: [(cell: DocCell, text: String, ref: CellRef)] = []
        for r in rows {
            for c in cols {
                let ref = CellRef(r, c)
                guard let cell = cells[ref] else { continue }
                if let f = cell.style.fill, let color = color(f) { color.setFill(); g.rect(DocRange(ref), first: first).fill() }
                if hits.contains(ref) { NSColor.systemYellow.withAlphaComponent(dark ? 0.35 : 0.45).setFill(); g.rect(DocRange(ref), first: first).fill() }
                guard ref != hidden else { continue }
                if cell.formula != nil, doubtful(ref, cell) {
                    let b = g.rect(DocRange(ref), first: first), p = NSBezierPath()
                    p.move(to: NSPoint(x: b.maxX - 9, y: b.minY)); p.line(to: NSPoint(x: b.maxX - 1, y: b.minY)); p.line(to: NSPoint(x: b.maxX - 1, y: b.minY + 8)); p.close()
                    NSColor.systemOrange.setFill()
                    p.fill()
                }
                if cell.ticks {
                    checkbox(cell.value == .bool(true), in: g.rect(DocRange(ref), first: first), cell.style, dark: dark)
                    continue
                }
                let t = DocShow.text(cell, locale)
                if !t.isEmpty { texts.append((cell, t, ref)) }
            }
            // Длинный текст слева от видимой части заходит в неё, если соседи пусты.
            if cols.lowerBound > 0, cells[CellRef(r, cols.lowerBound)]?.value ?? .empty == .empty {
                for c in stride(from: cols.lowerBound - 1, through: max(0, cols.lowerBound - 15), by: -1) {
                    guard let cell = cells[CellRef(r, c)], cell.value != .empty || cell.formula != nil else { continue }
                    if case .text(let t) = cell.value, CellRef(r, c) != hidden { texts.append((cell, t, CellRef(r, c))) }
                    break
                }
            }
        }
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (cell, t, ref) in texts {
            var box = g.rect(DocRange(ref), first: first)
            let align = alignment(cell)
            var text = t.utf16.count > 1000 ? String(t.prefix(1000)) : t
            if text.contains(where: \.isNewline) { text = text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).joined(separator: " ") }
            let error = if case .error = cell.value { true } else { false }
            var l = line(text, cell.style, error: error, dark: dark)
            let long = l.width > box.width - 9
            if long {
                if case .number = cell.value {
                    // Обрезанное число — это другое число: лучше решётки, как в Excel.
                    l = line(String(repeating: "#", count: max(1, Int((box.width - 10) / 9))), cell.style, error: error, faint: true, dark: dark)
                } else if align == .left, cell.style.fill == nil {
                    // Залитая ячейка соседей не занимает: её цвет текста подобран под заливку и на другом фоне пропал бы.
                    var c = ref.column + 1
                    let need = box.minX + l.width + 10
                    while c < g.columns, box.maxX < need, CellRef(ref.row, c) != hidden,
                          cells[CellRef(ref.row, c)].map({ $0.value == .empty && $0.formula == nil && $0.style.format != .checkbox && $0.style.fill == nil }) ?? true {
                        // Черта между столбцами не идёт сквозь слова.
                        NSColor.textBackgroundColor.setFill()
                        NSRect(x: box.maxX - 1, y: box.minY, width: 1, height: h - 1).fill()
                        box.size.width = g.x(c + 1) - box.minX
                        c += 1
                    }
                }
            }
            let x = switch align {
            case .right: box.maxX - 6 - l.width
            case .center: box.midX - l.width / 2
            default: box.minX + 5
            }
            let clip = l.width > box.width - 9
            if clip { ctx.saveGState(); ctx.clip(to: box.insetBy(dx: 2, dy: 0)) }
            ctx.textPosition = CGPoint(x: clip && align != .right ? max(x, box.minX + 5) : x, y: box.minY + 15.5)
            CTLineDraw(l.line, ctx)
            if clip { ctx.restoreGState() }
        }
        ctx.restoreGState()
    }

    static func checkboxRect(in box: NSRect, align: DocCellStyle.Align) -> NSRect {
        let side: CGFloat = 14
        let x = switch align { case .left: box.minX + 6; case .right: box.maxX - 7 - side; default: (box.midX - side / 2).rounded() }
        return NSRect(x: x, y: (box.midY - side / 2).rounded(), width: side, height: side)
    }
    private static func checkbox(_ on: Bool, in box: NSRect, _ s: DocCellStyle, dark: Bool) {
        let r = checkboxRect(in: box, align: s.align)
        let path = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
        if on {
            accent.setFill(); path.fill()
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: r.minX + 3.5, y: r.midY + 0.5))
            tick.line(to: NSPoint(x: r.minX + 6, y: r.maxY - 4))
            tick.line(to: NSPoint(x: r.maxX - 3.5, y: r.minY + 4))
            tick.lineWidth = 1.8; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
            NSColor.white.setStroke(); tick.stroke()
        } else {
            ink(s, dark: dark).withAlphaComponent(0.45).setStroke(); path.lineWidth = 1; path.stroke()
        }
    }
}
