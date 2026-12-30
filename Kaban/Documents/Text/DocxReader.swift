// Чтение .docx своим разбором: система теряет заголовки, номера, ссылки и картинки (записка DOC2). Переносится текст,
// оформление букв и абзацев, заголовки, списки, таблицы, ссылки, встроенные картинки. Остальное названо в `loss`.
// Ничего по внешним адресам не загружается: вместо картинки из сети стоит пометка.
import AppKit

@MainActor
final class DocxReader {
    private struct Run {
        var bold = false, italic = false, underline = false, strike = false, hidden = false, caps = false
        var color: String?, fill: String?, font: String?
        var size: CGFloat = 10
        var vertical = 0
    }
    private struct Par {
        var align = NSTextAlignment.natural
        var left: CGFloat = 0, first: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 0, line: CGFloat = 1
        var level = 0, breakBefore = false, title = false
        var num: Int?, numLevel = 0
    }
    private struct Style { var base: String?; var name: String; var run: DocXmlTree.Node?; var par: DocXmlTree.Node? }
    private struct Level { var format: String, text: String; var start: Int }

    private let zip: XlsxZip
    private var relations: [String: (target: String, type: String, external: Bool)] = [:]
    private var styles: [String: Style] = [:]
    private var defaultStyle: String?
    private var defaults: (run: DocXmlTree.Node?, par: DocXmlTree.Node?)
    private var themeFonts: [String: String] = [:]
    private var numbers: [Int: (abstract: Int, starts: [Int: Int])] = [:]
    private var levels: [Int: [Int: Level]] = [:]
    private var lost = Set<String>()
    private var missingFonts = Set<String>()
    private var media: [String: Data] = [:]
    private let out = NSMutableAttributedString()
    private var length = 0

    static func read(_ data: Data) throws -> (text: NSAttributedString, loss: DocLoss) {
        do {
            let r = try DocxReader(data)
            return try r.run()
        } catch let e as XlsxError {
            throw DocTextFormats.error(e)
        }
    }

    private init(_ data: Data) throws {
        zip = try XlsxZip(data, limits: DocTextFormats.limits)
    }

    private func part(_ name: String) throws -> DocXmlTree.Node? { try zip.read(name).map(DocXmlTree.parse) }

    private func run() throws -> (text: NSAttributedString, loss: DocLoss) {
        guard let document = try part("word/document.xml"), let body = document["body"] else { throw DocFileError.damaged }
        for r in try part("word/_rels/document.xml.rels")?.all("Relationship") ?? [] {
            guard let id = r.attributes["Id"], let target = r.attributes["Target"] else { continue }
            relations[id] = (target, r.attributes["Type"] ?? "", r.attributes["TargetMode"]?.lowercased() == "external")
        }
        if let theme = try part("word/theme/theme1.xml") {
            for k in ["major", "minor"] { themeFonts[k] = theme.find("\(k)Font")?["latin"]?.attributes["typeface"] }
        }
        try readStyles()
        try readNumbering()
        noteLosses(body)
        try blocks(body.children, into: out, depth: 0)
        if foreignParts {
            // Текст лежит во вставленном документе другого вида (`altChunk`), его мы не читаем. Не перенеслось ничего —
            // файл не открывается для правки (остаётся «Только посмотреть»), а не выглядит пустым документом.
            guard out.string.contains(where: { !$0.isWhitespace }) else { throw DocFileError.unsupported }
            lost.insert(String(localized: "вставленные документы другого вида (их текст не перенесён)"))
        }
        if out.string.hasSuffix("\n"), DocTable.blocks(out, at: out.length - 1).isEmpty { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        DocLook.adopt(out)
        if !missingFonts.isEmpty {
            let names = missingFonts.sorted().prefix(3).joined(separator: ", ")
            lost.insert(String(localized: "шрифты, которых нет на этом Mac (\(names)): вместо них \(DocLook.family)"))
        }
        return (out, DocLoss(items: lost.sorted()))
    }

    // MARK: Стили и номера

    private func readStyles() throws {
        guard let s = try part("word/styles.xml") else { return }
        defaults = (s["docDefaults"]?["rPrDefault"]?["rPr"], s["docDefaults"]?["pPrDefault"]?["pPr"])
        for n in s.all("style") where n.attributes["type"] != "table" && n.attributes["type"] != "numbering" {
            guard let id = n.attributes["styleId"] else { continue }
            styles[id] = Style(base: n["basedOn"]?.val, name: n["name"]?.val ?? id, run: n["rPr"], par: n["pPr"])
            if n.attributes["type"] == "paragraph", n.attributes["default"].map({ $0 == "1" || $0 == "true" }) == true { defaultStyle = id }
        }
    }

    /// Стиль и его предки, от общего к частному.
    private func chain(_ id: String?) -> [Style] {
        var out: [Style] = [], next = id, seen = Set<String>()
        while let i = next, seen.insert(i).inserted, seen.count < 30, let s = styles[i] { out.append(s); next = s.base }
        return out.reversed()
    }

    /// Число из файла, с которого начинается счёт: чужое огромное значение переполнило бы счётчик и уронило программу.
    private static func count(_ s: String?) -> Int? { s.flatMap(Int.init).flatMap { 0...1_000_000 ~= $0 ? $0 : nil } }

    private func readNumbering() throws {
        guard let n = try part("word/numbering.xml") else { return }
        func level(_ l: DocXmlTree.Node) -> Level {
            Level(format: l["numFmt"]?.val ?? "decimal", text: l["lvlText"]?.val ?? "", start: Self.count(l["start"]?.val) ?? 1)
        }
        for a in n.all("abstractNum") {
            guard let id = a.attributes["abstractNumId"].flatMap(Int.init) else { continue }
            for l in a.all("lvl") { if let i = l.attributes["ilvl"].flatMap(Int.init), 0...8 ~= i { levels[id, default: [:]][i] = level(l) } }
        }
        for x in n.all("num") {
            guard let id = x.attributes["numId"].flatMap(Int.init), let a = x["abstractNumId"]?.val.flatMap(Int.init) else { continue }
            var starts: [Int: Int] = [:]
            for o in x.all("lvlOverride") { if let i = o.attributes["ilvl"].flatMap(Int.init), 0...8 ~= i { starts[i] = Self.count(o["startOverride"]?.val) } }
            numbers[id] = (a, starts)
        }
    }

    /// Счёт номеров Word: общий у всех списков с одним описанием.
    private var counts: [Int: [Int: Int]] = [:]
    private var started = Set<Int>()
    /// Списки текущей группы пунктов: ключ — номер списка и уровень.
    private var open: [Int: NSTextList] = [:]
    private var openNumber: Int?

    private func lists(_ num: Int, _ level: Int) -> [NSTextList] {
        guard let n = numbers[num], let ls = levels[n.abstract], let me = ls[level], me.format != "none", !me.text.isEmpty else { return [] }
        if started.insert(num).inserted { for (l, s) in n.starts { counts[n.abstract, default: [:]][l] = s - 1 } }
        var c = counts[n.abstract] ?? [:]
        c[level] = (c[level] ?? (me.start - 1)) + 1
        for k in c.keys where k > level { c[k] = nil }
        counts[n.abstract] = c
        if openNumber != num { open = [:]; openNumber = num }
        for k in open.keys where k > level + 1 { open[k] = nil }
        return (0...level).map { k in
            if let l = open[k] { return l }
            let l = list(ls[k] ?? Level(format: "decimal", text: "%\(k + 1).", start: 1), k)
            l.startingItemNumber = k == level ? c[k] ?? 1 : c[k] ?? 1
            open[k] = l
            return l
        }
    }

    private func list(_ l: Level, _ n: Int) -> NSTextList {
        if l.format == "bullet" {
            let c = l.text.unicodeScalars.first?.value ?? 0
            // Знаки шрифтов Symbol и Wingdings лежат в «частной» области и без того шрифта пусты.
            let f: String = switch c {
            case 0xF0B7, 0x2022: "{disc}"
            case 0x6F, 0x25CB, 0x25E6: "{circle}"
            case 0xF0A7, 0x25AA, 0x25A0: "{square}"
            case 0xF02D, 0x2D, 0x2010...0x2015: "–"
            case 0xE000...0xF8FF: "{disc}"
            default: l.text
            }
            return NSTextList(markerFormat: .init(f), options: 0)
        }
        let known = DocxWriter.formats.first { $0.value == l.format && !$0.key.contains("latin") }?.key
        if known == nil, l.format != "decimalZero" { lost.insert(String(localized: "буквенная нумерация (стала цифрами)")) }
        // «%1.%2.» — номер вместе со старшими; берём то, что стоит вокруг своей цифры.
        let own = "%\(n + 1)", outer = n > 0 && l.text.contains("%\(n)")
        var text = l.text
        if outer, let r = text.range(of: own) { text = String(text[r.lowerBound...]) }
        text = text.replacingOccurrences(of: own, with: known ?? "{decimal}").replacingOccurrences(of: #"%\d"#, with: "", options: .regularExpression)
        return NSTextList(markerFormat: .init(text), options: outer ? Int(NSTextList.Options.prependEnclosingMarker.rawValue) : 0)
    }

    // MARK: Свойства

    private func apply(_ n: DocXmlTree.Node?, _ r: inout Run) {
        for c in n?.children ?? [] {
            switch c.name {
            case "b": r.bold = c.on
            case "i": r.italic = c.on
            case "u": r.underline = c.on
            case "strike", "dstrike": r.strike = c.on
            case "vanish": r.hidden = c.on
            case "caps": r.caps = c.on
            case "color": r.color = c.val == "auto" ? nil : c.val
            case "sz": if let v = c.val.flatMap(Double.init), v >= 2, v <= 400 { r.size = v / 2 }
            case "shd": r.fill = c.attributes["fill"] == "auto" ? nil : c.attributes["fill"]
            case "highlight": r.fill = ["yellow": "FFFF00", "green": "00FF00", "cyan": "00FFFF", "magenta": "FF00FF", "red": "FF0000", "blue": "0000FF", "lightGray": "C0C0C0", "darkGray": "808080", "darkYellow": "808000"][c.val ?? ""]
            case "vertAlign": r.vertical = c.val == "superscript" ? 1 : c.val == "subscript" ? -1 : 0
            case "rFonts":
                if let t = c.attributes["asciiTheme"] { r.font = themeFonts[t.hasPrefix("major") ? "major" : "minor"] ?? r.font } else if let f = c.attributes["ascii"] ?? c.attributes["hAnsi"] ?? c.attributes["cs"] { r.font = f }
            default: break
            }
        }
    }

    private func apply(_ n: DocXmlTree.Node?, _ p: inout Par) {
        func tw(_ s: String?) -> CGFloat? { s.flatMap(Double.init).map { max(-1000, min(1000, $0 / 20)) } }
        for c in n?.children ?? [] {
            switch c.name {
            case "jc": p.align = ["center": .center, "right": .right, "end": .right, "both": .justified, "distribute": .justified, "left": .left, "start": .left][c.val ?? ""] ?? .natural
            case "ind":
                if let v = tw(c.attributes["left"] ?? c.attributes["start"]) { p.left = min(max(0, v), 300) }
                if let v = tw(c.attributes["hanging"]) { p.first = -v } else if let v = tw(c.attributes["firstLine"]) { p.first = v }
            case "spacing":
                if let v = tw(c.attributes["before"]) { p.before = min(max(0, v), 100) }
                if let v = tw(c.attributes["after"]) { p.after = min(max(0, v), 100) }
                if let v = c.attributes["line"].flatMap(Double.init) { p.line = c.attributes["lineRule"].map { $0 == "auto" } ?? true ? min(max(0.7, v / 240), 4) : 1 }
            case "outlineLvl": if let v = c.val.flatMap(Int.init) { p.level = 0...8 ~= v ? v + 1 : 0 }
            case "pageBreakBefore": p.breakBefore = c.on
            case "numPr":
                if let v = c["numId"]?.val.flatMap(Int.init) { p.num = v == 0 ? nil : v }
                if let v = c["ilvl"]?.val.flatMap(Int.init) { p.numLevel = max(0, min(8, v)) }
            default: break
            }
        }
    }

    private func attributes(_ r: Run, _ style: NSParagraphStyle, _ link: URL?) -> [NSAttributedString.Key: Any] {
        var family = DocLook.family
        if let f = r.font, f != family {
            if known(f) { family = f } else { missingFonts.insert(f) }
        }
        var a: [NSAttributedString.Key: Any] = [.font: DocLook.font(r.size, bold: r.bold, italic: r.italic, family: family), .paragraphStyle: style]
        // Чёрный в файле — это «обычный цвет»: в тёмной теме он обязан быть светлым.
        a[.foregroundColor] = r.color.flatMap { $0.uppercased() == "000000" ? nil : DocLook.color(hex: $0) } ?? NSColor.textColor
        if let link { a[.link] = link; a[.foregroundColor] = NSColor.textColor } else if r.underline { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if r.strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let f = r.fill.flatMap(DocLook.color(hex:)), r.fill?.uppercased() != "FFFFFF" { a[.backgroundColor] = f }
        if r.vertical != 0 { a[.superscript] = r.vertical }
        return a
    }

    private var fontKnown: [String: Bool] = [:]
    private func known(_ f: String) -> Bool {
        if let k = fontKnown[f] { return k }
        let k = NSFontManager.shared.availableMembers(ofFontFamily: f)?.isEmpty == false
        fontKnown[f] = k
        return k
    }

    // MARK: Содержимое

    private func grow(_ n: Int) throws {
        length += n
        if length > DocLook.maxCharacters { throw DocFileError.tooBig }
    }

    private func blocks(_ nodes: [DocXmlTree.Node], into t: NSMutableAttributedString, depth: Int) throws {
        for n in nodes {
            switch n.name {
            case "p": try paragraph(n, into: t, depth: depth)
            case "tbl": try table(n, into: t, depth: depth)
            case "sdt": try blocks(n["sdtContent"]?.children ?? [], into: t, depth: depth)
            case "ins", "moveTo", "customXml", "smartTag": try blocks(n.children, into: t, depth: depth)
            case "AlternateContent": try blocks((n["Choice"] ?? n["Fallback"])?.children ?? [], into: t, depth: depth)
            case "altChunk": foreignParts = true
            default: break
            }
        }
    }
    /// В теле есть вставленный документ другого вида (`altChunk`).
    private var foreignParts = false
    /// Сколько ячеек таблиц уже заведено, считая пустые.
    private var tableCells = 0
    private func cell() throws {
        tableCells += 1
        if tableCells > DocTable.maxCells { throw DocFileError.tooBig }
        try grow(1)
    }

    /// Поле Word (`fldChar`): адрес ссылки лежит в тексте поля, показывается только его итог.
    private struct Field { var code = "", result = false; var link: URL? }

    private func paragraph(_ n: DocXmlTree.Node, into t: NSMutableAttributedString, depth: Int) throws {
        let pr = n["pPr"], id = pr?["pStyle"]?.val ?? defaultStyle, chain = chain(id)
        var p = Par(), base = Run()
        apply(defaults.par, &p); apply(defaults.run, &base)
        for s in chain {
            apply(s.par, &p); apply(s.run, &base)
            let words = s.name.lowercased().split(separator: " ")
            if words.count == 2, words[0] == "heading", let v = Int(words[1]), 1...9 ~= v { p.level = v }
            if words == ["title"] { p.title = true }
        }
        apply(pr, &p)
        let style = DocLook.paragraph(level: p.level)
        style.alignment = p.align
        style.paragraphSpacingBefore = p.before
        style.paragraphSpacing = p.after
        style.lineHeightMultiple = p.line
        if p.title, p.level == 0 { DocLook.markTitle(style) }   // стиль Title: в панели он «Название», вид букв — как в файле
        var ls: [NSTextList] = []
        if let num = p.num { ls = lists(num, p.numLevel) }
        if ls.isEmpty { if p.num == nil { open = [:]; openNumber = nil }; style.headIndent = p.left; style.firstLineHeadIndent = max(0, p.left + p.first) }
        let final = ls.isEmpty ? style : DocLists.style(style, lists: ls)
        let line = NSMutableAttributedString()
        var fields: [Field] = [], after: [DocXmlTree.Node] = []
        // Номер пункта ставится сразу, своим помеченным знаком: иначе за номер сошёл бы настоящий текст между
        // табуляциями в начале абзаца («⇥Артикул⇥100»), и его заменила бы цифра. Сам номер потом считает `DocLists.tidy`.
        if !ls.isEmpty { line.append(NSAttributedString(string: "\t•\t", attributes: attributes(base, final, nil).merging([.docMarker: true]) { $1 })) }
        if p.breakBefore, t.length > 0 { line.append(NSAttributedString(string: "\u{0C}", attributes: attributes(base, final, nil))) }
        try inline(n.children, base, final, nil, &fields, line, &after)
        line.append(NSAttributedString(string: "\n", attributes: attributes(base, final, nil)))
        try grow(line.length)
        t.append(line)
        if !after.isEmpty { try blocks(after, into: t, depth: depth) }   // текст надписей — сразу после абзаца
    }

    private func inline(_ nodes: [DocXmlTree.Node], _ base: Run, _ style: NSParagraphStyle, _ link: URL?, _ fields: inout [Field], _ line: NSMutableAttributedString, _ after: inout [DocXmlTree.Node]) throws {
        for n in nodes {
            switch n.name {
            case "r": try run(n, base, style, link, &fields, line, &after)
            case "hyperlink":
                let url = n.attributes["r:id"].flatMap { relations[$0] }.flatMap { $0.external ? DocLook.link($0.target) : nil }
                if url == nil { lost.insert(String(localized: "ссылки внутри документа (остались текстом)")) }
                try inline(n.children, base, style, url, &fields, line, &after)
            case "fldSimple": try inline(n.children, base, style, Self.address(n.attributes["instr"] ?? "") ?? link, &fields, line, &after)
            case "ins", "moveTo", "smartTag", "customXml", "sdtContent", "dir", "bdo": try inline(n.children, base, style, link, &fields, line, &after)
            case "sdt": try inline(n["sdtContent"]?.children ?? [], base, style, link, &fields, line, &after)
            case "AlternateContent": try inline((n["Choice"] ?? n["Fallback"])?.children ?? [], base, style, link, &fields, line, &after)
            case "oMath", "oMathPara": line.append(NSAttributedString(string: Self.formula(n), attributes: attributes(base, style, nil)))
            default: break
            }
        }
    }

    private static func formula(_ n: DocXmlTree.Node) -> String { n.name == "t" ? n.text : n.children.map(formula).joined() }
    private static func address(_ code: String) -> URL? {
        guard let r = code.range(of: #"HYPERLINK\s+"[^"]+""#, options: .regularExpression) else { return nil }
        return DocLook.link(String(code[r].split(separator: "\"")[1]))
    }

    private func run(_ n: DocXmlTree.Node, _ base: Run, _ style: NSParagraphStyle, _ link: URL?, _ fields: inout [Field], _ line: NSMutableAttributedString, _ after: inout [DocXmlTree.Node]) throws {
        var r = base
        if let id = n["rPr"]?["rStyle"]?.val { for s in chain(id) { apply(s.run, &r) } }
        apply(n["rPr"], &r)
        var text = ""
        func put() {
            guard !text.isEmpty else { return }
            defer { text = "" }
            if r.hidden { lost.insert(String(localized: "скрытый текст")); return }
            line.append(NSAttributedString(string: r.caps ? text.uppercased() : text, attributes: attributes(r, style, link ?? fields.last { $0.result && $0.link != nil }?.link)))
        }
        for c in n.children {
            let hiddenByField = fields.contains { !$0.result }
            switch c.name {
            case "fldChar":
                put()
                switch c.attributes["fldCharType"] {
                case "begin": if fields.count < 50 { fields.append(Field()) }
                case "separate": if !fields.isEmpty { let i = fields.count - 1; fields[i].result = true; fields[i].link = Self.address(fields[i].code) }
                default: _ = fields.popLast()
                }
            case "instrText": if !fields.isEmpty { fields[fields.count - 1].code += c.text }
            case _ where hiddenByField: break
            case "t": text += c.text.filter { $0 != "\n" && $0 != "\r\n" && $0 != "\u{FFFC}" }
            case "tab", "ptab": text += "\t"
            case "br": text += c.attributes["type"] == "page" ? "\u{0C}" : c.attributes["type"] == "column" ? "" : "\u{2028}"
            case "cr": text += "\u{2028}"
            case "noBreakHyphen": text += "\u{2011}"
            case "softHyphen": text += "\u{00AD}"
            case "sym": text += "•"; lost.insert(String(localized: "особые знаки (стали точками)"))
            // Скрытое в Word остаётся скрытым целиком: не только буквы, но и картинки с надписями этого же куска.
            case let name where r.hidden && ["drawing", "pict", "object", "AlternateContent"].contains(name): lost.insert(String(localized: "скрытые картинки и надписи"))
            // Ссылка, в которую обёрнута картинка, остаётся на картинке (сама по себе она никуда не ходит).
            case "drawing", "pict", "object": put(); try drawing(c, attributes(r, style, link), line, &after)
            case "AlternateContent": for d in (c["Choice"] ?? c["Fallback"])?.children ?? [] where ["drawing", "pict", "object"].contains(d.name) { put(); try drawing(d, attributes(r, style, link), line, &after) }
            default: break
            }
        }
        put()
    }

    private func drawing(_ n: DocXmlTree.Node, _ a: [NSAttributedString.Key: Any], _ line: NSMutableAttributedString, _ after: inout [DocXmlTree.Node]) throws {
        if let box = n.find("txbxContent") {
            lost.insert(String(localized: "надписи (их текст стоит после абзаца)"))
            after += box.children
            return
        }
        let blip = n.find("blip"), shape = n.find("imagedata")
        guard blip != nil || shape != nil else { lost.insert(String(localized: "фигуры, диаграммы и вставленные объекты")); return }
        func note(_ s: String) { line.append(NSAttributedString(string: "[" + s + "]", attributes: a)) }
        // Сначала вложенная картинка; `link` — адрес, по нему не ходим никогда.
        let id = blip?.attributes["r:embed"] ?? shape?.attributes["r:id"] ?? blip?.attributes["r:link"]
        guard let id, let rel = relations[id], !rel.external else {
            lost.insert(String(localized: "картинки из сети (не загружались)"))
            note(String(localized: "картинка из сети не загружена"))
            return
        }
        var path = rel.target.hasPrefix("/") ? String(rel.target.dropFirst()) : "word/" + rel.target
        while let r = path.range(of: #"[^/]+/\.\./"#, options: .regularExpression) { path.removeSubrange(r) }
        var data = try media[path] ?? zip.read(path)
        media[path] = data
        var size: NSSize?
        if let e = n.find("extent"), let w = e.attributes["cx"].flatMap(Double.init), let h = e.attributes["cy"].flatMap(Double.init), w > 0, h > 0 { size = NSSize(width: w / 12700, height: h / 12700) }
        if n.children.contains(where: { $0.name == "anchor" }) { lost.insert(String(localized: "обтекание картинок текстом")) }
        // Обрезка в Word: в документ идёт только видимая часть. Спрятанное обрезкой (пароль на снимке экрана) не
        // раскрывается ни на листе, ни в файле, который отсюда сохранят.
        if let crop = Self.crop(n) {
            data = data.flatMap { DocImages.cropped($0, crop) }
            if data == nil { lost.insert(String(localized: "обрезанные картинки, которые не удалось обрезать так же (не показаны)")) }
        }
        guard let data, let picture = DocImages.attachment(data, name: n.find("docPr")?.attributes["name"] ?? "", size: size) else {
            lost.insert(String(localized: "картинки, которые этот Mac не показывает"))
            note(String(localized: "картинка не показана"))
            return
        }
        var b = a
        b[.attachment] = picture
        line.append(NSAttributedString(string: "\u{FFFC}", attributes: b))
    }

    /// Обрезка картинки: `a:srcRect` (тысячные доли процента) или `cropleft…` у старой разметки (доля, «6554f», «10%»).
    private static func crop(_ n: DocXmlTree.Node) -> DocImages.Crop? {
        func part(_ s: String?, _ unit: Double) -> Double {
            guard var s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return 0 }
            var k = unit
            if s.hasSuffix("f") { s.removeLast(); k = 65536 } else if s.hasSuffix("%") { s.removeLast(); k = 100 }
            return max(0, min(1, (Double(s) ?? 0) / k))
        }
        var c = DocImages.Crop()
        if let r = n.find("srcRect") {
            c = .init(left: part(r.attributes["l"], 100_000), top: part(r.attributes["t"], 100_000), right: part(r.attributes["r"], 100_000), bottom: part(r.attributes["b"], 100_000))
        } else if let i = n.find("imagedata") {
            c = .init(left: part(i.attributes["cropleft"], 1), top: part(i.attributes["croptop"], 1), right: part(i.attributes["cropright"], 1), bottom: part(i.attributes["cropbottom"], 1))
        }
        return c == DocImages.Crop() ? nil : c
    }

    private func table(_ n: DocXmlTree.Node, into t: NSMutableAttributedString, depth: Int) throws {
        guard depth < 8 else { throw DocFileError.tooBig }
        // Сетка шире предела таблицы не нужна: пустые ячейки под неё заняли бы память впустую.
        var widths = (n["tblGrid"]?.all("gridCol") ?? []).prefix(DocTable.maxColumns).map { CGFloat(max(0, min(20_000, $0.attributes["w"].flatMap(Double.init) ?? 0)) / 20) }
        var made = DocTable(rows: 0, widths: [], cells: []), above: [Int: Int] = [:]   // столбец → ячейка, которую продолжает `vMerge`
        func rows(_ nodes: [DocXmlTree.Node]) throws {
            for tr in nodes {
                if tr.name == "sdt" { try rows(tr["sdtContent"]?.children ?? []); continue }
                if tr.name == "ins" || tr.name == "customXml" { try rows(tr.children); continue }
                guard tr.name == "tr" else { continue }
                // Строка, удалённая в режиме исправлений: показываем итог, а в итоге её нет.
                if tr["trPr"]?["del"] != nil { continue }
                try cell()   // пустая строка тоже занимает место
                var k = min(DocTable.maxColumns, max(0, tr["trPr"]?["gridBefore"]?.val.flatMap(Int.init) ?? 0))
                for tc in tr.children.flatMap({ $0.name == "sdt" ? $0["sdtContent"]?.children ?? [] : [$0] }) where tc.name == "tc" {
                    guard k < DocTable.maxColumns else { throw DocFileError.tooBig }
                    if tc["tcPr"]?["cellDel"] != nil { continue }   // ячейка, удалённая в режиме исправлений
                    let pr = tc["tcPr"], span = max(1, min(DocTable.maxColumns - k, pr?["gridSpan"]?.val.flatMap(Int.init) ?? 1))
                    let merge = pr?["vMerge"]
                    if let merge, merge.val != "restart", let i = above[k] { made.cells[i].rowSpan += 1 } else {
                        var c = DocTable.Cell(row: made.rows, column: k, columnSpan: span)
                        let inside = NSMutableAttributedString()
                        (open, openNumber) = ([:], nil)
                        try blocks(tc.children, into: inside, depth: depth + 1)
                        if inside.string.hasSuffix("\n") { inside.deleteCharacters(in: NSRange(location: inside.length - 1, length: 1)) }
                        c.text = inside
                        c.fill = pr?["shd"]?.attributes["fill"].flatMap(DocLook.color(hex:))
                        made.cells.append(c)
                        above[k] = merge == nil ? nil : made.cells.count - 1
                        try cell()
                    }
                    k += span
                    while widths.count < k { widths.append(0) }
                }
                made.rows += 1
            }
        }
        try rows(n.children)
        (open, openNumber) = ([:], nil)
        guard made.rows > 0, !made.cells.isEmpty else { return }
        // Недостающие ячейки: без них сетка съехала бы.
        var taken = Set<CellRef>()
        for c in made.cells { for r in c.row..<(c.row + c.rowSpan) { for k in c.column..<(c.column + c.columnSpan) { taken.insert(CellRef(r, k)) } } }
        for r in 0..<made.rows { for k in widths.indices where !taken.contains(CellRef(r, k)) { try cell(); made.cells.append(.init(row: r, column: k)) } }
        let limit = DocLook.textWidth / CGFloat(depth + 1), known = widths.filter { $0 > 0 }
        let usual = known.isEmpty ? limit / CGFloat(widths.count) : known.reduce(0, +) / CGFloat(known.count)
        widths = widths.map { $0 > 0 ? $0 : usual }
        let k = min(1, limit / max(1, widths.reduce(0, +)))
        made.widths = widths.map { max(12, $0 * k) }
        // Сразу за таблицей не может идти другая: между ними остаётся пустой абзац.
        if t.length > 0, !DocTable.blocks(t, at: t.length - 1).isEmpty { t.append(NSAttributedString(string: "\n", attributes: DocLook.base())) }
        t.append(made.build())
    }

    // MARK: Что не перенеслось

    private func noteLosses(_ body: DocXmlTree.Node) {
        for (_, r) in relations {
            let kind = r.type.components(separatedBy: "/").last ?? ""
            switch kind {
            case "header", "footer": if hasText("word/" + r.target) { lost.insert(String(localized: "колонтитулы")) }
            case "chart", "diagramData": lost.insert(String(localized: "фигуры, диаграммы и вставленные объекты"))
            default: break
            }
        }
        if zip.has("word/vbaProject.bin") { lost.insert(String(localized: "макросы")) }
        var stack = [body]
        while let n = stack.popLast() {
            switch n.name {
            case "footnoteReference", "endnoteReference": lost.insert(String(localized: "сноски"))
            case "commentReference": lost.insert(String(localized: "примечания"))
            case "ins", "del", "moveFrom", "cellDel", "cellIns": lost.insert(String(localized: "история правок (показан итог)"))
            case "oMath": lost.insert(String(localized: "вид формул (остались текстом)"))
            case "cols": if (n.attributes["num"].flatMap(Int.init) ?? 1) > 1 { lost.insert(String(localized: "колонки")) }
            case "pgSz":
                if n.attributes["orient"] == "landscape" { lost.insert(String(localized: "альбомная страница")) }
                else if let w = n.attributes["w"].flatMap(Int.init), !(11_706...12_106 ~= w) { lost.insert(String(localized: "размер страницы (стал A4)")) }
            case "pgMar":   // обычные поля Word (до 3 см) не называем: предупреждение было бы у каждого файла
                if ["left", "right", "top", "bottom"].contains(where: { !(534...1734 ~= (n.attributes[$0].flatMap(Int.init) ?? 1134)) }) {
                    lost.insert(String(localized: "поля страницы (стали по 2 см)"))
                }
            default: break
            }
            stack += n.children
        }
    }

    private func hasText(_ name: String) -> Bool {
        guard let root = try? part(name) else { return false }
        var stack = [root]
        while let n = stack.popLast() { if n.name == "t" && !n.text.isEmpty || n.name == "drawing" { return true }; stack += n.children }
        return false
    }
}
