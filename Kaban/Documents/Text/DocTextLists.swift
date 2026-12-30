// Списки: номер или точка — это знаки в начале абзаца («\t1.\t»), как принято у системы, а сам список — свойство абзаца
// `textLists` (один вложенный список на уровень). Номера всегда пересчитывает `tidy`: человек их руками не правит.
import AppKit

@MainActor
enum DocLists {
    enum Kind: Equatable { case bullet, ordered }
    static let maxLevel = 8

    static func kind(_ l: NSTextList) -> Kind {
        let f = l.markerFormat.rawValue
        return ["{decimal}", "{lower-alpha}", "{upper-alpha}", "{lower-roman}", "{upper-roman}", "{lower-latin}", "{upper-latin}", "{octal}", "hexadecimal}"]
            .contains(where: f.contains) ? .ordered : .bullet
    }

    static func fresh(_ kind: Kind, level: Int) -> NSTextList {
        let f = kind == .bullet ? ["{disc}", "{circle}", "{square}"][level % 3] : ["{decimal}.", "{lower-alpha}.", "{lower-roman}."][level % 3]
        return NSTextList(markerFormat: .init(f), options: 0)
    }

    /// Стиль абзаца для пункта этого уровня: место номера, место текста, отступ следующих строк.
    static func style(_ base: NSParagraphStyle, lists: [NSTextList]) -> NSMutableParagraphStyle {
        let p = base.mutableCopy() as! NSMutableParagraphStyle
        p.textLists = lists
        guard !lists.isEmpty else {
            p.headIndent = 0
            p.firstLineHeadIndent = 0
            p.tabStops = NSParagraphStyle.default.tabStops
            return p
        }
        let level = CGFloat(lists.count - 1), wide = CGFloat(lists.filter { $0.listOptions.contains(.prependEnclosingMarker) }.count) * 10
        let text = 34 + 22 * level + wide
        p.firstLineHeadIndent = 0
        p.headIndent = text
        p.tabStops = [NSTextTab(textAlignment: .left, location: 14 + 22 * level), NSTextTab(textAlignment: .left, location: text)]
        return p
    }

    /// Знаки номера в начале абзаца; nil — их нет.
    static func marker(_ s: NSString, _ paragraph: NSRange) -> NSRange? {
        guard paragraph.length >= 2, s.character(at: paragraph.location) == 9 else { return nil }
        let limit = min(NSMaxRange(paragraph), paragraph.location + 40)
        var i = paragraph.location + 1
        while i < limit {
            let c = s.character(at: i)
            if c == 9 { return i > paragraph.location + 1 ? NSRange(location: paragraph.location, length: i + 1 - paragraph.location) : nil }
            if c == 10 || c == 13 || c == 0x2029 { return nil }
            i += 1
        }
        return nil
    }

    /// Похоже ли начало абзаца «⇥…⇥» на знак номера: он самый, точка или тире без букв и цифр, либо короткое с «.» или «)».
    static func looksLikeMarker(_ m: String, _ want: String) -> Bool {
        if m == want { return true }
        let inner = m.dropFirst().dropLast()
        guard inner.count <= 12 else { return false }
        if !inner.contains(where: { $0.isLetter || $0.isNumber }) { return true }
        return inner.last == "." || inner.last == ")"
    }

    static func lists(_ t: NSAttributedString, at i: Int) -> [NSTextList] {
        guard i < t.length else { return [] }
        return (t.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle)?.textLists ?? []
    }

    /// Счёт номеров по ходу абзацев.
    struct Counter {
        private var stack: [(list: NSTextList, n: Int)] = []
        /// Номер пункта: «\t2.\t»; абзац без списка обрывает счёт.
        @MainActor mutating func next(_ lists: [NSTextList]) -> String {
            guard let last = lists.last else { stack = []; return "" }
            let level = lists.count - 1
            if stack.count > level + 1 { stack.removeLast(stack.count - level - 1) }
            while stack.count < level { let l = lists[stack.count]; stack.append((l, max(1, l.startingItemNumber))) }
            if stack.count == level { stack.append((last, last.startingItemNumber)) }
            else if stack[level].list !== last { stack[level] = (last, last.startingItemNumber) }
            else { stack[level].n += 1 }
            var out = ""
            for (l, n) in stack.reversed() {
                out = l.marker(forItemNumber: n) + out
                if !l.listOptions.contains(.prependEnclosingMarker) { break }
            }
            return "\t" + out + "\t"
        }
        var number: Int { stack.last?.n ?? 1 }
    }

    /// Что поправить: знаки номера, вставка недостающих, снятие лишних. Места — в исходном тексте, по порядку.
    static func fixes(_ t: NSAttributedString, in range: NSRange) -> [(NSRange, String)] {
        let s = t.ns
        guard s.length > 0 else { return [] }
        let at = min(range.location, s.length)
        var start = s.paragraphRange(for: NSRange(location: at, length: 0)).location
        // Счёт начинается с начала всей группы пунктов.
        while start > 0 {
            let prev = s.paragraphRange(for: NSRange(location: start - 1, length: 0))
            if lists(t, at: prev.location).isEmpty { break }
            start = prev.location
        }
        var out: [(NSRange, String)] = [], counter = Counter(), p = start
        let end = min(s.length, NSMaxRange(range))
        while p < s.length {
            let par = s.paragraphRange(for: NSRange(location: p, length: 0)), ls = lists(t, at: p)
            if p > end, ls.isEmpty { break }
            var has = ls.isEmpty ? nil : marker(s, par)
            let want = counter.next(ls)
            // Без пометки за номер сходит только похожее на номер: «⇥Артикул⇥100» в начале пункта — текст человека.
            // Рабочая копия (RTFD) номера не хранит вовсе, и такой текст при каждом открытии заменяла бы цифра.
            if let m = has, t.attribute(.docMarker, at: m.location, effectiveRange: nil) == nil, !looksLikeMarker(s.substring(with: m), want) { has = nil }
            if !ls.isEmpty {
                if let has { if s.substring(with: has) != want || t.attribute(.docMarker, at: has.location, effectiveRange: nil) == nil { out.append((has, want)) } }
                else { out.append((NSRange(location: par.location, length: 0), want)) }
            }
            // Номер, оказавшийся в середине абзаца после склейки строк или в абзаце, который списком уже не является.
            let rest = has.map(NSMaxRange) ?? par.location
            if rest < NSMaxRange(par) {
                t.enumerateAttribute(.docMarker, in: NSRange(location: rest, length: NSMaxRange(par) - rest)) { v, r, _ in if v != nil { out.append((r, "")) } }
            }
            p = NSMaxRange(par)
        }
        return out
    }

    /// Вид знаков номера: как у первой буквы пункта, но без подчёркивания, ссылки и фона.
    static func markerAttributes(_ t: NSAttributedString, paragraph at: Int, after: Int) -> [NSAttributedString.Key: Any] {
        guard t.length > 0 else { return DocLook.base() }
        var a = t.attributes(at: min(after, t.length - 1), effectiveRange: nil)
        for k in [NSAttributedString.Key.link, .underlineStyle, .strikethroughStyle, .backgroundColor, .attachment, .superscript, .baselineOffset] { a[k] = nil }
        a[.paragraphStyle] = t.attribute(.paragraphStyle, at: min(at, t.length - 1), effectiveRange: nil)
        a[.docMarker] = true
        return a
    }

    /// Поправить номера прямо в тексте (без отмены) — при чтении и подготовке.
    static func tidy(_ t: NSMutableAttributedString, in range: NSRange) {
        for (r, want) in fixes(t, in: range).reversed() {
            let at = t.ns.paragraphRange(for: NSRange(location: min(r.location, t.length), length: 0)).location
            t.replaceCharacters(in: r, with: want.isEmpty ? NSAttributedString() : NSAttributedString(string: want, attributes: markerAttributes(t, paragraph: at, after: NSMaxRange(r))))
        }
    }

    /// Начало самого текста пункта (после номера).
    static func content(_ t: NSAttributedString, _ paragraph: NSRange) -> Int {
        lists(t, at: paragraph.location).isEmpty ? paragraph.location : marker(t.ns, paragraph).map(NSMaxRange) ?? paragraph.location
    }
}
