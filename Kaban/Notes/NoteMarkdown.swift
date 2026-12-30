// Разбор Markdown для заметок: строка за строкой, без сторонних библиотек. Отдаёт только места (диапазоны UTF-16) —
// что строка собой представляет и где в ней знаки разметки, жирное, ссылки. Оформляет по ним `NoteStyler`.
// Кривой ввод не ошибка: непарный знак остаётся обычным текстом.
import Foundation

/// Чем является строка заметки.
enum NoteBlock: Equatable, Sendable {
    case text
    case heading(Int)
    case bullet
    case ordered(Int)
    case task(done: Bool)
    case quote
    /// Строка «```»: открывает или закрывает код.
    case fence
    /// Строка внутри кода.
    case code
    case rule

    var isList: Bool {
        switch self {
        case .bullet, .ordered, .task: true
        default: false
        }
    }
}

/// Кусок строки с оформлением.
struct NoteSpan: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case bold, italic, strike, code
        /// Подчёркнутое: в Markdown своего знака нет, пишется «<u>…</u>» (так его понимают и другие программы).
        case underline
        /// Текст ссылки; адрес — как написан.
        case link(String)
        /// Подпись картинки: сама картинка не показывается и не запрашивается никогда.
        case image(String)
        /// Знаки разметки («**», «`», «[», «](адрес)»): вне строки с курсором спрятаны.
        case mark
        /// Знак «![» перед подписью картинки: на его месте рисуется значок.
        case pictureMark
    }
    var kind: Kind
    var range: NSRange
}

struct NoteLine: Equatable, Sendable {
    var block: NoteBlock
    /// Строка без знака перевода строки.
    var range: NSRange
    /// Знаки в начале строки: отступ и «- », «## », «> », «1. », «- [ ] ».
    var marker: NSRange
    /// Сколько пробелов перед знаком списка (табуляция — четыре).
    var indent: Int
    /// Место буквы между скобками у «- [ ]» — её меняет нажатие на галочку.
    var check: Int?
    var spans: [NoteSpan]

    /// Содержимое после знаков начала строки.
    var content: NSRange { NSRange(location: NSMaxRange(marker), length: NSMaxRange(range) - NSMaxRange(marker)) }
}

enum NoteMarkdown {
    /// Строка длиннее этого внутри не разбирается (жирное, ссылки): так вставленная «простыня» не подвешивает набор.
    static let inlineLimit = 20_000
    /// Глубже этого вложенные ссылки и выделения не разбираются (остаются текстом): рекурсия не растёт от длины строки.
    static let maxNesting = 20

    static func lines(_ text: String) -> [NoteLine] { parse(text as NSString).lines }

    /// Разобрать строки, задетые диапазоном. `inCode` — идёт ли код к началу первой строки; возвращает и состояние
    /// после последней.
    static func parse(_ s: NSString, range: NSRange? = nil, inCode: Bool = false) -> (lines: [NoteLine], inCode: Bool) {
        let whole = s.lineRange(for: range ?? NSRange(location: 0, length: s.length))
        var out: [NoteLine] = [], code = inCode, at = whole.location
        let end = NSMaxRange(whole)
        repeat {
            var start = 0, next = 0, contentsEnd = 0
            s.getLineStart(&start, end: &next, contentsEnd: &contentsEnd, for: NSRange(location: at, length: 0))
            let line = NSRange(location: start, length: contentsEnd - start)
            out.append(self.line(s, line, inCode: &code))
            if next <= at { break }
            at = next
        } while at < end
        return (out, code)
    }

    private static func line(_ s: NSString, _ range: NSRange, inCode: inout Bool) -> NoteLine {
        var c = [unichar](repeating: 0, count: range.length)
        if range.length > 0 { s.getCharacters(&c, range: range) }
        let base = range.location
        func make(_ block: NoteBlock, marker: Int = 0, indent: Int = 0, check: Int? = nil, inline: Bool = true) -> NoteLine {
            var spans: [NoteSpan] = []
            if inline, c.count <= inlineLimit, marker < c.count {
                var p = Inline(c: c, base: base)
                p.scan(marker, c.count)
                spans = p.out.sorted { $0.range.location < $1.range.location }
            }
            return NoteLine(block: block, range: range, marker: NSRange(location: base, length: marker), indent: indent,
                            check: check.map { base + $0 }, spans: spans)
        }
        var i = 0, width = 0
        while i < c.count, c[i] == 0x20 || c[i] == 0x09 { width += c[i] == 0x09 ? 4 : 1; i += 1 }
        let lead = i
        func isFence() -> Bool { width <= 3 && lead + 2 < c.count && c[lead] == 0x60 && c[lead + 1] == 0x60 && c[lead + 2] == 0x60 }
        if inCode {
            if isFence(), !c[(lead + 3)...].contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x60 }) { inCode = false; return make(.fence, inline: false) }
            return make(.code, inline: false)
        }
        if isFence(), !c[(lead + 3)...].contains(0x60) { inCode = true; return make(.fence, inline: false) }
        guard lead < c.count else { return make(.text) }
        let ch = c[lead]
        // Заголовок: от одной до шести «#» и пробел.
        if ch == 0x23, width <= 3 {
            var n = lead
            while n < c.count, c[n] == 0x23 { n += 1 }
            let level = n - lead
            if level <= 6, n == c.count || c[n] == 0x20 || c[n] == 0x09 {
                while n < c.count, c[n] == 0x20 || c[n] == 0x09 { n += 1 }
                return make(.heading(level), marker: n)
            }
        }
        // Разделитель: три и больше «-», «*» или «_», между ними только пробелы.
        if ch == 0x2D || ch == 0x2A || ch == 0x5F, width <= 3 {
            var marks = 0, clean = true
            for x in c[lead...] { if x == ch { marks += 1 } else if x != 0x20 && x != 0x09 { clean = false; break } }
            if clean, marks >= 3 { return make(.rule, inline: false) }
        }
        // Цитата: «>» (можно несколько) и необязательный пробел.
        if ch == 0x3E, width <= 3 {
            var n = lead
            while n < c.count, c[n] == 0x3E || c[n] == 0x20 { n += 1 }
            return make(.quote, marker: n)
        }
        // Список: «- », «* », «+ »; с «[ ]» или «[x]» — галочка.
        if ch == 0x2D || ch == 0x2A || ch == 0x2B, lead + 1 == c.count || c[lead + 1] == 0x20 || c[lead + 1] == 0x09 {
            var n = lead + 1
            while n < c.count, c[n] == 0x20 || c[n] == 0x09 { n += 1 }
            if n + 2 < c.count, c[n] == 0x5B, c[n + 2] == 0x5D, c[n + 1] == 0x20 || c[n + 1] == 0x78 || c[n + 1] == 0x58,
               n + 3 == c.count || c[n + 3] == 0x20 || c[n + 3] == 0x09 {
                var m = n + 3
                while m < c.count, c[m] == 0x20 || c[m] == 0x09 { m += 1 }
                return make(.task(done: c[n + 1] != 0x20), marker: m, indent: width, check: n + 1)
            }
            return make(.bullet, marker: n, indent: width)
        }
        // Нумерация: число, «.» или «)», пробел.
        if ch >= 0x30, ch <= 0x39 {
            var n = lead, value = 0
            while n < c.count, c[n] >= 0x30, c[n] <= 0x39, n - lead < 9 { value = value * 10 + Int(c[n] - 0x30); n += 1 }
            if n < c.count, c[n] == 0x2E || c[n] == 0x29, n + 1 == c.count || c[n + 1] == 0x20 || c[n + 1] == 0x09 {
                n += 1
                while n < c.count, c[n] == 0x20 || c[n] == 0x09 { n += 1 }
                return make(.ordered(value), marker: n, indent: width)
            }
        }
        return make(.text)
    }

    // MARK: Название и выдержка для карточки

    /// Строка без знаков разметки — для названия, выдержки и поиска.
    static func plain(_ s: NSString, _ line: NoteLine) -> String {
        guard line.block != .fence, line.block != .rule else { return "" }
        var text = "", at = NSMaxRange(line.marker)
        for span in line.spans where span.kind == .mark || span.kind == .pictureMark {
            guard span.range.location >= at else { continue }
            text += s.substring(with: NSRange(location: at, length: span.range.location - at))
            at = NSMaxRange(span.range)
        }
        if at < NSMaxRange(line.range) { text += s.substring(with: NSRange(location: at, length: NSMaxRange(line.range) - at)) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Название — первая непустая строка без разметки; выдержка — следующие строки (у галочек — «☐» и «☑»).
    static func summary(of text: String, previewLimit: Int = 220) -> (title: String, preview: String) {
        let s = text as NSString
        var title = "", preview = ""
        for line in parse(s).lines {
            var t = plain(s, line)
            if t.isEmpty { continue }
            if title.isEmpty { title = String(t.prefix(120)); continue }
            if case .task(let done) = line.block { t = (done ? "☑ " : "☐ ") + t } else if line.block == .bullet { t = "• " + t }
            preview += preview.isEmpty ? t : "\n" + t
            if preview.count >= previewLimit { preview = String(preview.prefix(previewLimit)); break }
        }
        return (title, preview)
    }
}

/// Разбор внутри строки: код, жирное, курсив, зачёркнутое, подчёркнутое, ссылки, картинки, голые адреса.
private struct Inline {
    let c: [unichar]
    let base: Int
    var out: [NoteSpan] = []
    /// Глубина вложенности ссылок и выделений (предел — `NoteMarkdown.maxNesting`).
    private var depth = 0
    /// Парные скобки строки считаются один раз: место «[» → место его «]» (или -1); так же «(» → «)».
    /// Иначе каждая непарная «[» искала бы закрытие до конца строки, и строка в 20 000 знаков разбиралась бы секунды.
    private var squares: [Int]?
    private var rounds: [Int]?
    /// Знак, для которого закрытия дальше нет: (откуда искали, до куда). Искать снова с места правее и не дальше незачем.
    private var deadEmphasis: [Int: (from: Int, hi: Int)] = [:]
    private var deadTicks: [Int: (from: Int, hi: Int)] = [:]
    private var deadUnderline: (from: Int, hi: Int)?

    private mutating func add(_ kind: NoteSpan.Kind, _ from: Int, _ to: Int) {
        if to > from { out.append(NoteSpan(kind: kind, range: NSRange(location: base + from, length: to - from))) }
    }

    private func isSpace(_ i: Int) -> Bool { i < 0 || i >= c.count || c[i] == 0x20 || c[i] == 0x09 }
    private func isWord(_ i: Int) -> Bool {
        guard i >= 0, i < c.count, let u = Unicode.Scalar(c[i]) else { return false }
        return CharacterSet.alphanumerics.contains(u)
    }
    private func run(_ i: Int, _ hi: Int) -> Int {
        var n = i
        while n < hi, c[n] == c[i] { n += 1 }
        return n - i
    }
    private func pairs(_ open: unichar, _ close: unichar, escapes: Bool) -> [Int] {
        var match = [Int](repeating: -1, count: c.count), stack: [Int] = [], j = 0
        while j < c.count {
            if escapes, c[j] == 0x5C { j += 2; continue }
            if c[j] == open { stack.append(j) } else if c[j] == close, let o = stack.popLast() { match[o] = j }
            j += 1
        }
        return match
    }

    private mutating func squareClose(_ open: Int) -> Int {
        if squares == nil { squares = pairs(0x5B, 0x5D, escapes: true) }
        return squares?[open] ?? -1
    }

    private mutating func roundClose(_ open: Int) -> Int {
        if rounds == nil { rounds = pairs(0x28, 0x29, escapes: false) }
        return rounds?[open] ?? -1
    }

    /// Разобрать вложенный кусок: глубже предела он остаётся обычным текстом.
    private mutating func scanInside(_ lo: Int, _ hi: Int) {
        guard depth < NoteMarkdown.maxNesting else { return }
        depth += 1
        scan(lo, hi)
        depth -= 1
    }

    private func text(_ from: Int, _ to: Int) -> String { String(utf16CodeUnits: Array(c[from..<to]), count: to - from) }

    mutating func scan(_ lo: Int, _ hi: Int) {
        var i = lo
        while i < hi {
            switch c[i] {
            case 0x5C:   // «\» перед знаком разметки — знак остаётся буквой
                if i + 1 < hi, "\\`*_~[]()!#>-+.".utf16.contains(c[i + 1]) { add(.mark, i, i + 1); i += 2 } else { i += 1 }
            case 0x60:
                let n = run(i, hi)
                var j = i + n, found = -1
                if let dead = deadTicks[n], i >= dead.from, hi <= dead.hi { i += n; continue }
                while j < hi {
                    if c[j] == 0x60 { let r = run(j, hi); if r == n { found = j; break }; j += r } else { j += 1 }
                }
                if found < 0 { deadTicks[n] = (i, hi) }
                if found > i + n {
                    add(.mark, i, i + n); add(.code, i + n, found); add(.mark, found, found + n)
                    i = found + n
                } else { i += n }
            case 0x21 where i + 1 < hi && c[i + 1] == 0x5B:
                if let end = link(at: i + 1, hi, picture: true) { i = end } else { i += 1 }
            case 0x5B:
                if let end = link(at: i, hi, picture: false) { i = end } else { i += 1 }
            case 0x2A, 0x5F, 0x7E:
                i = emphasis(at: i, hi)
            case 0x3C where isTag(i, hi, closing: false):
                i = underline(at: i, hi)
            case 0x68 where !isWord(i - 1):
                if let end = address(at: i, hi) { i = end } else { i += 1 }
            default:
                i += 1
            }
        }
    }

    /// «[текст](адрес)» с места «[». Возвращает место после «)» или nil — это не ссылка.
    private mutating func link(at open: Int, _ hi: Int, picture: Bool) -> Int? {
        let close = squareClose(open)
        guard close > 0, close < hi, close + 1 < hi, c[close + 1] == 0x28 else { return nil }
        let end = roundClose(close + 1)
        guard end > close + 1, end < hi else { return nil }
        // Адрес — до первого пробела: дальше может стоять подпись в кавычках.
        var urlEnd = close + 2
        while urlEnd < end, c[urlEnd] != 0x20, c[urlEnd] != 0x09 { urlEnd += 1 }
        let url = text(close + 2, urlEnd)
        guard !url.isEmpty else { return nil }
        let kind: NoteSpan.Kind = picture ? .image(url) : .link(url)
        if picture { add(.pictureMark, open - 1, open + 1) } else { add(.mark, open, open + 1) }
        if close > open + 1 {
            add(kind, open + 1, close)
            add(.mark, close, end + 1)
            if !picture { scanInside(open + 1, close) }
        } else {   // подписи нет — ссылкой служит сам адрес
            add(.mark, close, close + 2)
            add(kind, close + 2, urlEnd)
            add(.mark, urlEnd, end + 1)
        }
        return end + 1
    }

    /// Стоит ли с места `i` «<u>» (или «</u>»); буква — любого регистра.
    private func isTag(_ i: Int, _ hi: Int, closing: Bool) -> Bool {
        let n = closing ? 4 : 3
        guard i + n <= hi, c[i] == 0x3C, c[i + n - 1] == 0x3E, c[i + n - 2] == 0x75 || c[i + n - 2] == 0x55 else { return false }
        return !closing || c[i + 1] == 0x2F
    }

    /// «<u>подчёркнутое</u>» с места «<». Возвращает, откуда разбирать дальше; без закрытия — обычный текст.
    private mutating func underline(at i: Int, _ hi: Int) -> Int {
        if let dead = deadUnderline, i >= dead.from, hi <= dead.hi { return i + 3 }
        var j = i + 3
        while j < hi, !isTag(j, hi, closing: true) { j += 1 }
        guard j < hi else { deadUnderline = (i, hi); return i + 3 }
        guard j > i + 3 else { return j + 4 }
        add(.mark, i, i + 3); add(.underline, i + 3, j); add(.mark, j, j + 4)
        scanInside(i + 3, j)
        return j + 4
    }

    /// Голый адрес «https://…» — до пробела, без знака препинания на конце.
    private mutating func address(at i: Int, _ hi: Int) -> Int? {
        let rest = hi - i
        let https = rest > 8 && text(i, i + 8) == "https://", http = rest > 7 && text(i, i + 7) == "http://"
        guard https || http else { return nil }
        var end = i
        while end < hi, c[end] != 0x20, c[end] != 0x09, c[end] != 0x3C, c[end] != 0x3E, c[end] != 0x22 { end += 1 }
        while end > i, ".,;:!?'".utf16.contains(c[end - 1]) { end -= 1 }
        if end > i, c[end - 1] == 0x29, !c[i..<end].contains(0x28) { end -= 1 }
        guard end - i > (https ? 8 : 7) else { return nil }
        add(.link(text(i, end)), i, end)
        return end
    }

    /// «**жирное**», «*курсив*», «_курсив_», «~~зачёркнутое~~». Возвращает, откуда разбирать дальше.
    private mutating func emphasis(at i: Int, _ hi: Int) -> Int {
        // Длина всей серии знаков здесь не считается: на строке из 20 000 «_» её пересчёт с каждого второго знака — это
        // сотня миллионов сравнений. Нужно знать лишь, один знак или два; вся серия — только когда её надо пропустить.
        let d = c[i], two = i + 1 < hi && c[i + 1] == d
        if d == 0x7E, !two { return i + 1 }
        let len = two ? 2 : 1
        // Открывающий знак: за ним не пробел; «_» внутри слова — просто подчёркивание (snake_case).
        guard !isSpace(i + len), d != 0x5F || !isWord(i - 1) else { return i + run(i, hi) }
        let key = Int(d) * 4 + len
        if let dead = deadEmphasis[key], i >= dead.from, hi <= dead.hi { return i + len }
        var j = i + len
        while j < hi {
            if c[j] == 0x5C { j += 2; continue }
            if c[j] == 0x60 { let r = run(j, hi); j += r; while j < hi, c[j] != 0x60 { j += 1 }; j += r; continue }   // код — мимо
            guard c[j] == d else { j += 1; continue }
            let r = run(j, hi)
            var close = -1
            if len == 2 { if r >= 2 { close = j + r - 2 } } else if r == 1 { close = j } else if r == 3 { close = j + 2 }
            if close >= 0, !isSpace(j - 1), d != 0x5F || !isWord(close + len) {
                let kind: NoteSpan.Kind = d == 0x7E ? .strike : len == 2 ? .bold : .italic
                add(.mark, i, i + len); add(kind, i + len, close); add(.mark, close, close + len)
                scanInside(i + len, close)
                return close + len
            }
            j += r
        }
        deadEmphasis[key] = (i, hi)
        return i + len
    }
}
