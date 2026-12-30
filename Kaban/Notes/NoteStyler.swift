// Живое оформление заметки: текст остаётся Markdown, а выглядит оформленным. Знаки разметки спрятаны везде, кроме
// строки, где стоит курсор (там они видны, приглушённые): читать не мешают, править можно. Маркеры списка, галочки,
// черта цитаты, фон кода и разделитель рисует `NoteLayoutManager` поверх знаков, которые остаются в тексте.
// Ничего не грузится из сети: в хранилище текста нет вложений, картинка — подпись-ссылка со значком.
import AppKit

extension NSAttributedString.Key {
    /// Что нарисовать на месте знаков (`NoteDecor`).
    static let noteDecor = NSAttributedString.Key("kaban.note.decor")
    /// Строка показана «как есть» — в ней курсор.
    static let noteRaw = NSAttributedString.Key("kaban.note.raw")
    /// После этой строки продолжается код (открывающая «```» и строки внутри).
    static let noteCodeOpen = NSAttributedString.Key("kaban.note.codeOpen")
}

enum NoteDecor: Int {
    case bullet = 1, checkOff, checkOn, quote, rule, code, picture
}

@MainActor
enum NoteLook {
    static let size: CGFloat = 14
    static let body = NSFont.systemFont(ofSize: size)
    static let mono = NSFont.monospacedSystemFont(ofSize: size - 1.5, weight: .regular)
    /// Спрятанный знак: места не занимает, но остаётся в тексте.
    static let hidden = NSFont.systemFont(ofSize: 0.1)

    static func heading(_ level: Int) -> NSFont {
        switch level {
        case 1: .systemFont(ofSize: 22, weight: .bold)
        case 2: .systemFont(ofSize: 18.5, weight: .bold)
        case 3: .systemFont(ofSize: 16, weight: .semibold)
        default: .systemFont(ofSize: size, weight: .semibold)
        }
    }

    static func paragraph(before: CGFloat = 0, after: CGFloat = 5, indent: CGFloat = 0, line: CGFloat = 2.5) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = line
        p.paragraphSpacing = after
        p.paragraphSpacingBefore = before
        p.headIndent = indent
        p.lineBreakMode = .byWordWrapping
        return p
    }

    /// Пустая строка рядом с заголовком (U9): в файле она остаётся, на экране почти не занимает места — отступ даёт
    /// сам заголовок. Со строкой, где стоит курсор, так не делаем: в ней пишут.
    static let gapFont = NSFont.systemFont(ofSize: 3)
    static var gap: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = 4
        p.maximumLineHeight = 4
        return p
    }

    /// Стоит ли пустая строка `at` сразу после заголовка (или названия — первой строки) либо прямо перед заголовком.
    static func besideHeading(_ s: NSString, at: Int) -> Bool {
        func heading(_ r: NSRange) -> Bool {
            let t = s.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return false }
            if r.location == 0 { return true }
            let marks = t.prefix { $0 == "#" }.count
            return (1...3).contains(marks) && t.dropFirst(marks).first == " "
        }
        if at > 0, heading(s.lineRange(for: NSRange(location: at - 1, length: 0))) { return true }
        let next = at + 1
        return next < s.length && s.character(at: at) == 0x0A && heading(s.lineRange(for: NSRange(location: next, length: 0))) && next != 0
    }

    static var base: [NSAttributedString.Key: Any] { [.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph()] }

    static func with(_ font: NSFont, _ trait: NSFontDescriptor.SymbolicTraits) -> NSFont {
        NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(trait)), size: font.pointSize) ?? font
    }

    static var codeFill: NSColor { codeFillValue }
    /// Ширина знака пункта вместе с промежутком до текста.
    static let bulletWidth: CGFloat = 15, taskWidth: CGFloat = 25, quoteWidth: CGFloat = 14, pictureWidth: CGFloat = 20
}

enum NoteLinks {
    /// Адрес, который заметка откроет по нажатию: только http и https с именем узла. Остальное — просто текст.
    static func url(_ s: String) -> URL? {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https", u.host?.isEmpty == false else { return nil }
        return u
    }
}

/// Куда ведёт нажатая в заметке ссылка. Те же правила, что у остальных ссылок окна: только http и https, чистый адрес
/// (без меток слежки), запертый Kaban не открывает ничего, сайт, закреплённый правилом за другим профилем, — туда.
enum NoteLinkRoute: Equatable {
    case here(URL)
    case elsewhere(URL)
    case refused

    static func decide(_ link: URL, from ref: ProfileRef, locked: Bool, rules: [LinkRule], active: Set<UUID>) -> NoteLinkRoute {
        guard !locked, NoteLinks.url(link.absoluteString) != nil else { return .refused }
        let clean = CleanLink.clean(link)
        // Частное окно остаётся частным: правила профилей на него не действуют.
        if let mine = ref.profileID, let rule = LinkRules.match(clean, rules.filter { active.contains($0.profile) }), rule.profile != mine { return .elsewhere(clean) }
        return .here(clean)
    }
}

@MainActor
enum NoteStyler {
    /// Оформить разобранные строки. `opening` — открывает ли код строка «```» (иначе закрывает).
    static func apply(_ lines: [NoteLine], inCode: Bool, to ts: NSTextStorage, raw: (NSRange) -> Bool) {
        let s = ts.mutableString
        var code = inCode
        for line in lines {
            let full = NSRange(location: line.range.location, length: min(ts.length, NSMaxRange(line.range) + 1) - line.range.location)
            let isRaw = raw(full)
            var a = NoteLook.base
            if isRaw { a[.noteRaw] = true }
            let dim = NSColor.tertiaryLabelColor
            var markerLook: [NSAttributedString.Key: Any] = isRaw ? [.foregroundColor: dim] : [.font: NoteLook.hidden, .foregroundColor: NSColor.clear]
            var content: [NSAttributedString.Key: Any] = [:]
            var decor: (NoteDecor, NSRange)?
            var first = line.marker.location
            while first < NSMaxRange(line.marker), [0x20, 0x09].contains(s.character(at: first)) { first += 1 }
            func natural(_ r: NSRange) -> CGFloat { r.length == 0 ? 0 : (s.substring(with: r) as NSString).size(withAttributes: [.font: NoteLook.body]).width }
            // Отступ вложенности и сам знак. Знак занимает одну и ту же ширину, какими бы буквами ни был набран
            // («- [x] » шире, чем «- [ ] »): разницу добирает промежуток после последнего знака. Иначе текст пунктов «гуляет».
            let lead = natural(NSRange(location: line.marker.location, length: first - line.marker.location))
            let sign = natural(NSRange(location: first, length: NSMaxRange(line.marker) - first))
            let width = ceil(lead + sign)
            var fixed: CGFloat?

            switch line.block {
            case .text:
                // Первая строка заметки — её название: крупно, как в «Заметках» Apple. В файле это обычная строка.
                if line.range.location == 0, line.range.length > 0 {
                    a[.font] = NoteLook.heading(1)
                    a[.paragraphStyle] = NoteLook.paragraph(after: 6)
                } else if line.range.length == 0, !isRaw, line.range.location < s.length, NoteLook.besideHeading(s, at: line.range.location) {
                    a[.font] = NoteLook.gapFont
                    a[.paragraphStyle] = NoteLook.gap
                }
            case .heading(let level):
                a[.font] = NoteLook.heading(level)
                a[.paragraphStyle] = NoteLook.paragraph(before: line.range.location == 0 ? 0 : (level <= 2 ? 10 : 6), after: 6)
            case .bullet:
                fixed = NoteLook.bulletWidth
                a[.paragraphStyle] = NoteLook.paragraph(after: 3, indent: lead + NoteLook.bulletWidth)
                markerLook = [.foregroundColor: NSColor.clear]
                decor = (.bullet, NSRange(location: first, length: 1))
            case .ordered:
                a[.paragraphStyle] = NoteLook.paragraph(after: 3, indent: width)
                markerLook = [.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.monospacedDigitSystemFont(ofSize: NoteLook.size, weight: .regular)]
            case .task(let done):
                fixed = NoteLook.taskWidth
                a[.paragraphStyle] = NoteLook.paragraph(after: 3, indent: lead + NoteLook.taskWidth)
                markerLook = [.foregroundColor: NSColor.clear, .cursor: NSCursor.pointingHand]
                if let check = line.check { decor = (done ? .checkOn : .checkOff, NSRange(location: first, length: check + 2 - first)) }
                if done { content = [.foregroundColor: NSColor.secondaryLabelColor, .strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: NSColor.tertiaryLabelColor] }
            case .quote:
                fixed = NoteLook.quoteWidth
                a[.paragraphStyle] = NoteLook.paragraph(after: 3, indent: lead + NoteLook.quoteWidth)
                a[.foregroundColor] = NSColor.secondaryLabelColor
                markerLook = [.foregroundColor: NSColor.clear]
                decor = (.quote, full)
            case .fence, .code:
                let opens = line.block == .code || !code
                code = opens
                a[.font] = NoteLook.mono
                a[.paragraphStyle] = NoteLook.paragraph(after: 0, line: 2)
                if line.block == .fence { a[.foregroundColor] = isRaw ? dim : NSColor.clear }   // «```» видно только в строке с курсором
                if opens { a[.noteCodeOpen] = true }
                decor = (.code, full)
            case .rule:
                a[.foregroundColor] = isRaw ? dim : NSColor.clear
                if !isRaw { decor = (.rule, full) }
            }
            if full.length > 0 { ts.setAttributes(a, range: full) }
            if line.marker.length > 0 { ts.addAttributes(markerLook, range: line.marker) }
            // Разница делится поровну между знаками: один пробел в конце нельзя сузить больше его ширины, и отмеченный
            // пункт («x» шире пробела) стоял бы на три точки правее неотмеченного.
            if let fixed, NSMaxRange(line.marker) > first {
                let n = NSMaxRange(line.marker) - first
                ts.addAttribute(.kern, value: (fixed - sign) / CGFloat(n), range: NSRange(location: first, length: n))
            }
            if !content.isEmpty, line.content.length > 0 { ts.addAttributes(content, range: line.content) }
            if let (d, r) = decor, r.length > 0 { ts.addAttribute(.noteDecor, value: d.rawValue, range: r) }
            for span in line.spans { apply(span, raw: isRaw, to: ts) }
        }
    }

    private static func apply(_ span: NoteSpan, raw: Bool, to ts: NSTextStorage) {
        let r = span.range
        func fonts(_ change: (NSFont) -> NSFont) {
            ts.enumerateAttribute(.font, in: r) { v, range, _ in
                if let f = v as? NSFont, f.pointSize > 1 { ts.addAttribute(.font, value: change(f), range: range) }
            }
        }
        switch span.kind {
        case .bold: fonts { NoteLook.with($0, .bold) }
        case .italic: fonts { NoteLook.with($0, .italic) }
        case .strike:
            ts.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor], range: r)
        case .underline:
            ts.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
        case .code:
            fonts { NSFont.monospacedSystemFont(ofSize: ($0.pointSize * 0.9).rounded(), weight: .regular) }
            ts.addAttribute(.backgroundColor, value: NoteLook.codeFill, range: r)
        case .link(let address), .image(let address):
            guard let url = NoteLinks.url(address) else { break }
            ts.addAttribute(.foregroundColor, value: NSColor.linkColor, range: r)
            // В строке с курсором ссылку правят, а не открывают: нажатие ставит курсор.
            if !raw { ts.addAttribute(.link, value: url, range: r) }
        case .mark:
            ts.addAttributes(raw ? [.foregroundColor: NSColor.tertiaryLabelColor] : [.font: NoteLook.hidden, .foregroundColor: NSColor.clear], range: r)
            ts.removeAttribute(.backgroundColor, range: r)
            ts.removeAttribute(.link, range: r)
        case .pictureMark:
            if raw { ts.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: r) } else {
                ts.addAttributes([.foregroundColor: NSColor.clear, .noteDecor: NoteDecor.picture.rawValue], range: r)
                // Место под значок картинки: «![» уже значка, подпись наезжала бы на него.
                let own = (ts.mutableString.substring(with: r) as NSString).size(withAttributes: [.font: NoteLook.body]).width
                ts.addAttribute(.kern, value: NoteLook.pictureWidth - own, range: NSRange(location: NSMaxRange(r) - 1, length: 1))
            }
        }
    }
}

/// Рисует то, чего нет в тексте: маркеры, галочки, черту цитаты, фон кода, разделитель, значок картинки.
final class NoteLayoutManager: NSLayoutManager {
    private func eachDecor(_ glyphs: NSRange, _ body: (NoteDecor, NSRange) -> Void) {
        guard let ts = textStorage, glyphs.length > 0 else { return }
        let chars = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Соседние куски с одним украшением — один кусок: иначе фон кода и черта цитаты рисовались бы по разу на каждый и темнели.
        ts.enumerateAttribute(.noteDecor, in: chars) { v, range, _ in
            if let raw = v as? Int, let d = NoteDecor(rawValue: raw) { body(d, range) }
        }
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let ts = textStorage, let container = textContainers.first else { return }
        eachDecor(glyphsToShow) { decor, range in
            switch decor {
            case .code:
                // Блок кода — один прямоугольник со скруглением: берём весь блок, а не только видимые строки.
                var whole = NSRange()
                _ = ts.attribute(.noteDecor, at: range.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: ts.length))
                var box = NSRect.null
                enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: whole, actualCharacterRange: nil)) { rect, _, _, _, _ in box = box.union(rect) }
                guard !box.isNull else { return }
                box = NSRect(x: origin.x + container.lineFragmentPadding - 6, y: origin.y + box.minY - 2, width: container.size.width - 2 * container.lineFragmentPadding + 12, height: box.height + 3)
                NoteLook.codeFillValue.setFill()
                NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7).fill()
            case .quote:
                enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { rect, _, _, _, _ in
                    NSColor.tertiaryLabelColor.setFill()
                    NSRect(x: origin.x + container.lineFragmentPadding + 1, y: origin.y + rect.minY, width: 3, height: rect.height).fill()
                }
            case .rule:
                let rect = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: range.location), effectiveRange: nil)
                NSColor.separatorColor.setFill()
                NSRect(x: origin.x + container.lineFragmentPadding, y: origin.y + rect.midY.rounded() - 1, width: container.size.width - 2 * container.lineFragmentPadding, height: 1).fill()
            default: break
            }
        }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard let container = textContainers.first else { return }
        eachDecor(glyphsToShow) { decor, range in
            guard decor == .bullet || decor == .checkOff || decor == .checkOn || decor == .picture else { return }
            let box = self.decorBox(decor, range, in: container).offsetBy(dx: origin.x, dy: origin.y)
            switch decor {
            case .bullet:
                NSColor.secondaryLabelColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: box.midX - 2.5, y: box.midY - 2.5, width: 5, height: 5)).fill()
            case .checkOff:
                NSColor.tertiaryLabelColor.setStroke()
                let p = NSBezierPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), xRadius: 4, yRadius: 4)
                p.lineWidth = 1.5
                p.stroke()
            case .checkOn:
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: box.minX + box.width * 0.24, y: box.minY + box.height * 0.52))
                tick.line(to: NSPoint(x: box.minX + box.width * 0.43, y: box.minY + box.height * 0.71))
                tick.line(to: NSPoint(x: box.minX + box.width * 0.77, y: box.minY + box.height * 0.30))
                tick.lineWidth = 1.8
                tick.lineCapStyle = .round
                tick.lineJoinStyle = .round
                NSColor.white.setStroke()
                tick.stroke()
            case .picture:
                let conf = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular).applying(.init(paletteColors: [.secondaryLabelColor]))
                if let g = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?.withSymbolConfiguration(conf) {
                    g.draw(in: NSRect(x: box.minX, y: box.midY - g.size.height / 2, width: g.size.width, height: g.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
            default: break
            }
        }
    }

    /// Где нарисован знак: у маркера и значка — место самого знака, у галочки — квадрат у левого края её знаков.
    func decorBox(_ decor: NoteDecor, _ range: NSRange, in container: NSTextContainer) -> NSRect {
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let line = lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let r = boundingRect(forGlyphRange: glyphs, in: container)
        // Середина по высоте первой строки (без промежутка между строками).
        let midY = line.minY + min(line.height, 20) / 2
        switch decor {
        case .checkOff, .checkOn:
            let s = NoteLook.checkSizeValue
            return NSRect(x: r.minX, y: (midY - s / 2).rounded(), width: s, height: s)
        default:
            return NSRect(x: r.minX, y: midY - 8, width: r.width, height: 16)
        }
    }
}

extension NoteLook {
    /// Размер галочки — без привязки к главному потоку (его спрашивает рисование).
    nonisolated static let checkSizeValue: CGFloat = 15
    /// Фон кода — один и тот же у блока и у куска внутри строки.
    nonisolated static var codeFillValue: NSColor { NSColor.labelColor.withAlphaComponent(0.07) }
}
