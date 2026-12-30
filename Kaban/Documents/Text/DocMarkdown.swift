// Чтение .md: строки разбирает `NoteMarkdown` (тот же разбор, что в заметках), оформление внутри строки — системный разбор
// Markdown, который ничего не загружает. Картинки по адресам не загружаются — вместо них пометка.
import AppKit

@MainActor
enum DocMarkdown {
    static func read(_ text: String) -> (NSAttributedString, DocLoss) {
        let s = text as NSString, out = NSMutableAttributedString(), parsed = NoteMarkdown.parse(s).lines
        var lost = Set<String>(), open: [NSTextList] = [], i = 0, tableCells = 0
        func add(_ line: NSAttributedString, _ style: NSParagraphStyle) {
            let m = NSMutableAttributedString(attributedString: line)
            m.append(NSAttributedString(string: "\n", attributes: DocLook.base()))
            m.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: m.length))
            out.append(m)
        }
        while i < parsed.count {
            let l = parsed[i], content = s.substring(with: l.content), whole = s.substring(with: l.range)
            i += 1
            if !l.block.isList, !whole.trimmingCharacters(in: .whitespaces).isEmpty { open = [] }
            switch l.block {
            case .heading(let n): add(inline(content, level: n, &lost), DocLook.paragraph(level: n))
            case .bullet, .ordered, .task:
                let kind: DocLists.Kind = { if case .ordered = l.block { .ordered } else { .bullet } }()
                let level = min(DocLists.maxLevel, l.indent / 2, open.count)
                open = Array(open.prefix(level + 1))
                if open.count == level + 1, DocLists.kind(open[level]) != kind { open.removeLast() }
                if open.count == level {
                    let fresh = DocLists.fresh(kind, level: level)
                    if case .ordered(let n) = l.block { fresh.startingItemNumber = max(0, n) }
                    open.append(fresh)
                }
                var body = content
                if case .task(let done) = l.block { body = (done ? "☑ " : "☐ ") + content }
                add(inline(body, level: 0, &lost), DocLists.style(DocLook.paragraph(), lists: open))
            case .quote:
                let p = DocLook.paragraph()
                (p.headIndent, p.firstLineHeadIndent) = (24, 24)
                add(inline(content, level: 0, &lost), p)
            case .code:
                add(NSAttributedString(string: whole, attributes: DocLook.base().merging([.font: DocLook.font(11, family: "Menlo")]) { $1 }), DocLook.paragraph())
            case .fence: break
            case .rule: add(NSAttributedString(), DocLook.paragraph())
            case .text:
                // Таблица: строка с «|», под ней — черта «|---|---|».
                if whole.contains("|"), i < parsed.count, isRuler(s.substring(with: parsed[i].range)) {
                    var rows = [cells(whole)]
                    let first = i - 1
                    i += 1
                    while i < parsed.count {
                        let next = s.substring(with: parsed[i].range)
                        guard next.contains("|") else { break }
                        rows.append(cells(next))
                        i += 1
                    }
                    // Ширину задаёт самая длинная строка, а не заголовок: лишние ячейки строки не пропадают молча.
                    let widest = rows.map(\.count).max() ?? 1, columns = max(1, min(DocTable.maxColumns, widest))
                    if widest > DocTable.maxColumns { lost.insert(String(localized: "столбцы таблицы после \(DocTable.maxColumns)-го")) }
                    // Слишком большая таблица остаётся строками текста: сетка на миллионы ячеек заняла бы всю память.
                    tableCells += rows.count * columns
                    guard tableCells <= DocTable.maxCells else {
                        lost.insert(String(localized: "очень большая таблица (осталась строками текста)"))
                        for k in first..<i { add(NSAttributedString(string: s.substring(with: parsed[k].range).trimmingCharacters(in: .newlines), attributes: DocLook.base()), DocLook.paragraph()) }
                        continue
                    }
                    var t = DocTable.empty(rows: rows.count, columns: columns)
                    for k in t.cells.indices {
                        let c = t.cells[k]
                        guard c.column < rows[c.row].count else { continue }
                        t.cells[k].text = inline(c.row == 0 ? "**\(rows[0][c.column])**" : rows[c.row][c.column], level: 0, &lost)
                    }
                    if out.length > 0, !DocTable.blocks(out, at: out.length - 1).isEmpty { add(NSAttributedString(), DocLook.paragraph()) }
                    out.append(t.build())
                } else if !whole.trimmingCharacters(in: .whitespaces).isEmpty { add(inline(whole, level: 0, &lost), DocLook.paragraph()) }
            }
        }
        if out.length > 0, DocTable.blocks(out, at: out.length - 1).isEmpty { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return (out, DocLoss(items: lost.sorted()))
    }

    private static func isRuler(_ s: String) -> Bool { s.contains("-") && s.contains("|") && s.allSatisfy { "|-: \t".contains($0) } }
    /// Ячейки строки таблицы. «\|» — черта внутри ячейки, а не граница (так принято в Markdown, в том числе внутри кода).
    static func cells(_ s: String) -> [String] {
        let t = Array(s.trimmingCharacters(in: .whitespaces))
        var out: [String] = [], cell = "", i = 0, barAtEnd = false
        while i < t.count {
            barAtEnd = false
            if t[i] == "\\", i + 1 < t.count, t[i + 1] == "|" { cell.append("|"); i += 2; continue }
            if t[i] == "|" { out.append(cell); cell = ""; barAtEnd = true } else { cell.append(t[i]) }
            i += 1
        }
        out.append(cell)
        if t.first == "|" { out.removeFirst() }
        if barAtEnd, out.count > 1 { out.removeLast() }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func inline(_ s: String, level: Int, _ lost: inout Set<String>) -> NSAttributedString {
        let size = level == 0 ? DocLook.size : DocLook.headingSize(level), out = NSMutableAttributedString()
        guard let parsed = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return NSAttributedString(string: s, attributes: DocLook.base(level: level))
        }
        for run in parsed.runs {
            var a = DocLook.base(level: level), t = String(parsed[run.range].characters)
            let kind = run.inlinePresentationIntent ?? []
            a[.font] = DocLook.font(kind.contains(.code) ? size - 1 : size, bold: level > 0 || kind.contains(.stronglyEmphasized), italic: kind.contains(.emphasized),
                                    family: kind.contains(.code) ? "Menlo" : DocLook.family)
            if kind.contains(.strikethrough) { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let u = run.link, let ok = DocLook.link(u.absoluteString) { a[.link] = ok }
            if run.imageURL != nil {
                lost.insert(String(localized: "картинки из сети (не загружались)"))
                t = "[" + String(localized: "картинка из сети не загружена") + (t.isEmpty || t == "\u{FFFC}" ? "" : ": " + t) + "]"
            }
            out.append(NSAttributedString(string: t, attributes: a))
        }
        return out
    }
}
