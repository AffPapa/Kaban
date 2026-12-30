// Таблицы в тексте. В хранилище таблица — это абзацы с `NSTextTableBlock` (TextKit 1), где у каждой ячейки записан номер
// строки. Поэтому всё, что меняет строй таблицы, идёт через разбор в `DocTable` и сборку заново.
import AppKit

@MainActor
struct DocTable {
    struct Cell {
        var row: Int, column: Int
        var rowSpan = 1, columnSpan = 1
        /// Текст без последнего перевода строки и без рамок этой таблицы (вложенная таблица остаётся внутри).
        var text = NSAttributedString()
        var fill: NSColor?
    }
    var rows: Int
    /// Ширина столбцов в точках.
    var widths: [CGFloat]
    var cells: [Cell]
    static let maxColumns = 63
    /// Больше ячеек во всех таблицах одного документа не строим: каждая — отдельная рамка, и миллионы их съели бы память.
    static var maxCells = 200_000

    static func empty(rows: Int, columns: Int, width: CGFloat = DocLook.textWidth) -> DocTable {
        DocTable(rows: rows, widths: Array(repeating: width / CGFloat(columns), count: columns),
                 cells: (0..<rows).flatMap { r in (0..<columns).map { Cell(row: r, column: $0) } })
    }

    // MARK: Сборка

    /// Отступ текста от боковой линии ячейки и то, что ячейка занимает сверх своего текста (два отступа и линии).
    /// Числа прежние: от них считается ширина столбцов уже сохранённых документов.
    static let pad: CGFloat = 4
    static let chrome: CGFloat = 2 * pad + 2

    /// Абзацы таблицы. `outer` — рамки таблицы, внутри которой эта лежит.
    func build(outer: [NSTextBlock] = []) -> NSAttributedString {
        let table = NSTextTable(), out = NSMutableAttributedString()
        table.numberOfColumns = widths.count
        table.collapsesBorders = true
        table.layoutAlgorithm = .fixedLayoutAlgorithm
        table.setContentWidth(widths.reduce(0, +), type: .absoluteValueType)
        for c in cells.sorted(by: { ($0.row, $0.column) < ($1.row, $1.column) }) {
            let b = DocTableBlock(table: table, startingRow: c.row, rowSpan: c.rowSpan, startingColumn: c.column, columnSpan: c.columnSpan)
            b.setWidth(1, type: .absoluteValueType, for: .border)
            b.setBorderColor(.gray)
            b.setWidth(Self.pad, type: .absoluteValueType, for: .padding)
            for e in [NSRectEdge.minY, .maxY] { b.setWidth(Self.pad + 1, type: .absoluteValueType, for: .padding, edge: e) }
            let w = widths[c.column..<min(widths.count, c.column + c.columnSpan)].reduce(0, +)
            b.setContentWidth(max(4, w - Self.chrome), type: .absoluteValueType)
            b.verticalAlignment = .topAlignment
            b.backgroundColor = c.fill
            let t = NSMutableAttributedString(attributedString: c.text)
            var end = t.length > 0 ? t.attributes(at: t.length - 1, effectiveRange: nil) : DocLook.base()
            for k in [NSAttributedString.Key.link, .attachment, .docMarker, .underlineStyle] { end[k] = nil }
            // Ячейка не может кончаться вложенной таблицей: после неё нужен свой пустой абзац.
            if t.length > 0, t.string.hasSuffix("\n"), !((end[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.isEmpty ?? true) { end = DocLook.base() }
            t.append(NSAttributedString(string: "\n", attributes: end))
            let blocks = outer + [b]
            t.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: t.length)) { v, r, _ in
                let p = ((v as? NSParagraphStyle) ?? DocLook.paragraph()).mutableCopy() as! NSMutableParagraphStyle
                p.textBlocks = blocks + p.textBlocks
                if p.textBlocks.count == blocks.count, p.textLists.isEmpty { p.paragraphSpacing = 0 }
                t.addAttribute(.paragraphStyle, value: p, range: r)
            }
            out.append(t)
        }
        return out
    }

    /// Таблицы из файла или хранилища → наши: ровные рамки и заливка, которая видна в обеих темах.
    static func adopt(_ t: NSMutableAttributedString) {
        var p = t.length
        while p > 0 {
            let r = t.ns.paragraphRange(for: NSRange(location: p - 1, length: 0))
            guard let block = blocks(t, at: r.location).first, !(block is DocTableBlock), let (found, range) = read(t, at: r.location) else { p = r.location; continue }
            var table = found
            for i in table.cells.indices {
                let inner = NSMutableAttributedString(attributedString: table.cells[i].text)
                adopt(inner)
                table.cells[i].text = inner
            }
            t.replaceCharacters(in: range, with: table.build())
            p = range.location
        }
    }

    // MARK: Разбор

    static func blocks(_ t: NSAttributedString, at i: Int) -> [NSTextTableBlock] {
        guard i >= 0, i < t.length else { return [] }
        return (t.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.compactMap { $0 as? NSTextTableBlock } ?? []
    }

    /// Соседние абзацы, пока для их рамок верно `same`.
    private static func span(_ t: NSAttributedString, at i: Int, _ same: ([NSTextTableBlock]) -> Bool) -> NSRange {
        let s = t.ns
        var r = s.paragraphRange(for: NSRange(location: i, length: 0))
        while r.location > 0 {
            let p = s.paragraphRange(for: NSRange(location: r.location - 1, length: 0))
            guard same(blocks(t, at: p.location)) else { break }
            r = NSUnionRange(p, r)
        }
        while NSMaxRange(r) < s.length {
            let p = s.paragraphRange(for: NSRange(location: NSMaxRange(r), length: 0))
            guard same(blocks(t, at: p.location)) else { break }
            r = NSUnionRange(r, p)
        }
        return r
    }

    static func cellRange(_ t: NSAttributedString, at i: Int, depth: Int = 0) -> NSRange? {
        let b = blocks(t, at: i)
        guard b.count > depth else { return nil }
        return span(t, at: i) { $0.count > depth && $0[depth] === b[depth] }
    }

    static func tableRange(_ t: NSAttributedString, at i: Int, depth: Int = 0) -> NSRange? {
        let b = blocks(t, at: i)
        guard b.count > depth else { return nil }
        return span(t, at: i) { $0.count > depth && $0[depth].table === b[depth].table }
    }

    /// Таблица, которая стоит в этом месте. `depth` — сколько рамок снаружи.
    static func read(_ t: NSAttributedString, at i: Int, depth: Int = 0) -> (table: DocTable, range: NSRange)? {
        guard let range = tableRange(t, at: i, depth: depth) else { return nil }
        var cells: [Cell] = [], p = range.location, rows = 1, columns = 1
        var widths: [Int: CGFloat] = [:]
        while p < NSMaxRange(range) {
            guard let r = cellRange(t, at: p, depth: depth) else { break }
            let b = blocks(t, at: p)[depth]
            var c = Cell(row: max(0, b.startingRow), column: max(0, b.startingColumn), rowSpan: max(1, b.rowSpan), columnSpan: max(1, b.columnSpan))
            guard c.column + c.columnSpan <= maxColumns else { return nil }
            let text = NSMutableAttributedString(attributedString: t.attributedSubstring(from: NSRange(location: r.location, length: max(0, r.length - 1))))
            text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { v, r, _ in
                guard let q = (v as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
                q.textBlocks = Array(q.textBlocks.dropFirst(depth + 1))
                text.addAttribute(.paragraphStyle, value: q, range: r)
            }
            (c.text, c.fill) = (text, b.backgroundColor)
            let w = b.contentWidthValueType == .absoluteValueType ? b.contentWidth : DocLook.textWidth * b.contentWidth / 100 - chrome
            if c.columnSpan == 1, w > 1 { widths[c.column] = max(widths[c.column] ?? 0, w + chrome) }
            rows = max(rows, c.row + c.rowSpan)
            columns = max(columns, c.column + c.columnSpan)
            cells.append(c)
            p = NSMaxRange(r)
        }
        let known = widths.values.reduce(0, +), left = columns - widths.count
        let guess = left > 0 ? max(30, (DocLook.textWidth - known) / CGFloat(left)) : 0
        return (DocTable(rows: rows, widths: (0..<columns).map { widths[$0] ?? guess }, cells: cells), range)
    }

    // MARK: Строки и столбцы

    mutating func addRow(after row: Int) {
        var taken = Set<Int>()
        for i in cells.indices {
            let c = cells[i]
            if c.row <= row, c.row + c.rowSpan - 1 > row { cells[i].rowSpan += 1; taken.formUnion(c.column..<(c.column + c.columnSpan)) }
            else if c.row > row { cells[i].row += 1 }
        }
        for k in widths.indices where !taken.contains(k) { cells.append(Cell(row: row + 1, column: k)) }
        rows += 1
    }

    mutating func addColumn(after column: Int) {
        let total = widths.reduce(0, +)
        var taken = Set<Int>()
        for i in cells.indices {
            let c = cells[i]
            if c.column <= column, c.column + c.columnSpan - 1 > column { cells[i].columnSpan += 1; taken.formUnion(c.row..<(c.row + c.rowSpan)) }
            else if c.column > column { cells[i].column += 1 }
        }
        for r in 0..<rows where !taken.contains(r) { cells.append(Cell(row: r, column: column + 1)) }
        widths.insert(widths[min(column, widths.count - 1)], at: min(column + 1, widths.count))
        let k = total / max(1, widths.reduce(0, +))
        widths = widths.map { $0 * k }
    }

    mutating func deleteRow(_ row: Int) {
        cells.removeAll { $0.row == row && $0.rowSpan == 1 }
        for i in cells.indices {
            if cells[i].row <= row, cells[i].row + cells[i].rowSpan > row { cells[i].rowSpan -= 1 }
            else if cells[i].row > row { cells[i].row -= 1 }
        }
        rows -= 1
    }

    mutating func deleteColumn(_ column: Int) {
        let total = widths.reduce(0, +)
        cells.removeAll { $0.column == column && $0.columnSpan == 1 }
        for i in cells.indices {
            if cells[i].column <= column, cells[i].column + cells[i].columnSpan > column { cells[i].columnSpan -= 1 }
            else if cells[i].column > column { cells[i].column -= 1 }
        }
        widths.remove(at: column)
        let k = total / max(1, widths.reduce(0, +))
        widths = widths.map { $0 * k }
    }
}

/// Ячейка таблицы. Система в тёмной теме переворачивает цвет букв, а заливку ячейки — нет: белое на светлом не прочесть.
/// Поэтому заливка при показе переворачивается так же; в самом документе цвет прежний.
final class DocTableBlock: NSTextTableBlock {
    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?, characterRange charRange: NSRange, layoutManager: NSLayoutManager) {
        let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if let own = backgroundColor {
            (dark ? Self.dark(own) : own).setFill()
            frameRect.fill()
        }
        // Линии рисуем сами (U9): система ставит рамки соседних ячеек рядом, и линия выходит двойной. Здесь каждая
        // линия лежит ровно на границе ячейки, поэтому у соседей она одна и та же.
        (dark ? NSColor(white: 0.45, alpha: 1) : NSColor(white: 0.62, alpha: 1)).setFill()
        for line in Self.lines(frameRect) { line.fill() }
    }

    /// Четыре тонкие линии по границам ячейки: середина каждой — на самой границе.
    static func lines(_ r: NSRect, width w: CGFloat = 1) -> [NSRect] {
        [NSRect(x: r.minX - w / 2, y: r.minY - w / 2, width: r.width + w, height: w), NSRect(x: r.minX - w / 2, y: r.maxY - w / 2, width: r.width + w, height: w),
         NSRect(x: r.minX - w / 2, y: r.minY - w / 2, width: w, height: r.height + w), NSRect(x: r.maxX - w / 2, y: r.minY - w / 2, width: w, height: r.height + w)]
    }

    /// Тот же оттенок с обратной светлотой.
    static func dark(_ c: NSColor) -> NSColor {
        guard let s = c.usingColorSpace(.sRGB) else { return c }
        let v = [s.redComponent, s.greenComponent, s.blueComponent], d = 1 - (v.max()! + v.min()!) + 0.12
        return NSColor(srgbRed: max(0, min(1, v[0] + d)), green: max(0, min(1, v[1] + d)), blue: max(0, min(1, v[2] + d)), alpha: s.alphaComponent)
    }
}
