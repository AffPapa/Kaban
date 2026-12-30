// Запись .docx: заголовки настоящими стилями Word, списки с нумерацией, таблицы, картинки, ссылки, поля страницы.
// Ничего о человеке в файл не пишется: ни имени, ни программы, ни времени.
import AppKit

@MainActor
struct DocxWriter {
    private var zip = DocZipWriter()
    private var body = ""
    /// Связи документа: ссылки и картинки.
    private var relations = "", relationCount = 10
    private var linkIDs: [String: String] = [:]
    private var numbering: [[Int: NSTextList]] = []
    private var pictures: [(name: String, data: Data)] = []
    private var extensions = Set<String>()
    private var lost = Set<String>()

    static func write(_ text: NSAttributedString) throws -> (data: Data, loss: DocLoss) {
        var w = DocxWriter()
        w.blocks(text, depth: 0)
        return (try w.finish(), DocLoss(items: w.lost.sorted()))
    }

    // MARK: Абзацы и таблицы

    /// Номер текущей группы пунктов в `numbering`.
    private var group: Int?

    private mutating func blocks(_ t: NSAttributedString, depth: Int) {
        let s = t.ns
        var p = 0, afterTable = false, any = false
        while p < s.length {
            if !DocTable.blocks(t, at: p).isEmpty, let (table, range) = DocTable.read(t, at: p) {
                if afterTable { body += "<w:p/>" }   // две таблицы подряд Word склеил бы в одну
                write(table, depth: depth)
                p = NSMaxRange(range)
                (afterTable, any) = (true, true)
                continue
            }
            let r = s.paragraphRange(for: NSRange(location: p, length: 0))
            paragraph(t, r)
            p = NSMaxRange(r)
            (afterTable, any) = (false, true)
        }
        // Последний пустой абзац (и в ячейке, и в конце документа: иначе каждый круг «сохранил — открыл» съедал бы
        // по пустой строке с конца); без абзаца после таблицы файл Word не откроет.
        if afterTable || !any || (s.length > 0 && s.character(at: s.length - 1) == 10) { body += "<w:p/>" }
    }

    private mutating func write(_ t: DocTable, depth: Int) {
        func tw(_ v: CGFloat) -> Int { Int((v * 20).rounded()) }
        let edge = ["top", "left", "bottom", "right", "insideH", "insideV"].map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"808080\"/>" }.joined()
        body += "<w:tbl><w:tblPr><w:tblW w:w=\"\(tw(t.widths.reduce(0, +)))\" w:type=\"dxa\"/><w:tblBorders>\(edge)</w:tblBorders><w:tblLayout w:type=\"fixed\"/></w:tblPr><w:tblGrid>"
        body += t.widths.map { "<w:gridCol w:w=\"\(tw($0))\"/>" }.joined() + "</w:tblGrid>"
        var at: [CellRef: DocTable.Cell] = [:]
        for c in t.cells { for r in c.row..<(c.row + c.rowSpan) { at[CellRef(r, c.column)] = c } }
        for r in 0..<t.rows {
            body += "<w:tr>"
            var k = 0
            while k < t.widths.count {
                let c = at[CellRef(r, k)] ?? DocTable.Cell(row: r, column: k), span = min(c.columnSpan, t.widths.count - k)
                body += "<w:tc><w:tcPr><w:tcW w:w=\"\(tw(t.widths[k..<(k + span)].reduce(0, +)))\" w:type=\"dxa\"/>"
                if span > 1 { body += "<w:gridSpan w:val=\"\(span)\"/>" }
                if c.rowSpan > 1 { body += c.row == r ? "<w:vMerge w:val=\"restart\"/>" : "<w:vMerge/>" }
                if let f = c.fill.flatMap(DocLook.hex) { body += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(f)\"/>" }
                body += "</w:tcPr>"
                if c.row == r, c.text.length > 0 { blocks(c.text, depth: depth + 1) } else { body += "<w:p/>" }
                body += "</w:tc>"
                k += span
            }
            body += "</w:tr>"
        }
        body += "</w:tbl>"
    }

    private mutating func paragraph(_ t: NSAttributedString, _ r: NSRange) {
        let ps = (t.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as? NSParagraphStyle) ?? DocLook.paragraph()
        let level = DocLook.level(ps), usual = DocLook.paragraph(level: level)
        var pr = DocLook.isTitle(ps) ? "<w:pStyle w:val=\"Title\"/>" : level > 0 ? "<w:pStyle w:val=\"Heading\(level)\"/>" : ""
        var start = r.location
        if ps.textLists.isEmpty { group = nil } else {
            pr += "<w:numPr><w:ilvl w:val=\"\(min(8, ps.textLists.count - 1))\"/><w:numId w:val=\"\(number(ps.textLists) + 1)\"/></w:numPr>"
            start = DocLists.content(t, r)
        }
        if !ps.textBlocks.isEmpty || ps.paragraphSpacing != usual.paragraphSpacing || ps.paragraphSpacingBefore != usual.paragraphSpacingBefore || ps.lineHeightMultiple != usual.lineHeightMultiple {
            pr += "<w:spacing w:before=\"\(Int(ps.paragraphSpacingBefore * 20))\" w:after=\"\(Int(ps.paragraphSpacing * 20))\" w:line=\"\(Int((ps.lineHeightMultiple > 0 ? ps.lineHeightMultiple : 1) * 240))\" w:lineRule=\"auto\"/>"
        }
        if ps.textLists.isEmpty, ps.headIndent != 0 || ps.firstLineHeadIndent != 0 {
            let first = Int((ps.firstLineHeadIndent - ps.headIndent) * 20)
            pr += "<w:ind w:left=\"\(Int(ps.headIndent * 20))\" \(first < 0 ? "w:hanging" : "w:firstLine")=\"\(abs(first))\"/>"
        }
        let jc: String? = switch ps.alignment { case .center: "center"; case .right: "right"; case .justified: "both"; case .left: "left"; default: nil }
        if let jc { pr += "<w:jc w:val=\"\(jc)\"/>" }
        body += "<w:p>" + (pr.isEmpty ? "" : "<w:pPr>\(pr)</w:pPr>")
        var end = NSMaxRange(r)
        while end > start, [10, 13, 0x2029].contains(t.ns.character(at: end - 1)) { end -= 1 }
        if end > start {
            t.enumerateAttributes(in: NSRange(location: start, length: end - start)) { a, q, _ in run(t.ns.substring(with: q), a, level: level) }
        }
        body += "</w:p>"
    }

    /// Номер группы пунктов. Новая группа — после обычного абзаца, при другом списке того же уровня или новом счёте.
    private mutating func number(_ lists: [NSTextList]) -> Int {
        if let g = group, Swift.zip(lists.indices, lists).allSatisfy({ i, l in numbering[g][i].map { $0 === l || (i > 0 && $0.markerFormat == l.markerFormat && $0.startingItemNumber == l.startingItemNumber) } ?? true }) {
            for (i, l) in lists.enumerated() { numbering[g][i] = l }
            return g
        }
        numbering.append(Dictionary(uniqueKeysWithValues: lists.enumerated().map { ($0, $1) }))
        group = numbering.count - 1
        return numbering.count - 1
    }

    // MARK: Буквы

    private mutating func run(_ s: String, _ a: [NSAttributedString.Key: Any], level: Int) {
        var pr = ""
        let font = a[.font] as? NSFont ?? DocLook.font(), traits = font.fontDescriptor.symbolicTraits
        if let f = font.familyName, f != DocLook.family, !f.hasPrefix(".") { pr += "<w:rFonts w:ascii=\"\(xml(f))\" w:hAnsi=\"\(xml(f))\" w:cs=\"\(xml(f))\"/>" }
        if traits.contains(.bold) != (level > 0) { pr += level > 0 ? "<w:b w:val=\"0\"/>" : "<w:b/>" }
        if traits.contains(.italic) { pr += "<w:i/>" }
        if a[.strikethroughStyle] as? Int ?? 0 != 0 { pr += "<w:strike/>" }
        let link = ((a[.link] as? URL)?.absoluteString ?? a[.link] as? String).flatMap(DocLook.link)
        if link != nil { pr += "<w:color w:val=\"0563C1\"/>" } else if let c = (a[.foregroundColor] as? NSColor).flatMap(DocLook.hex) { pr += "<w:color w:val=\"\(c)\"/>" }
        if font.pointSize != (level > 0 ? DocLook.headingSize(level) : DocLook.size) { pr += "<w:sz w:val=\"\(Int((font.pointSize * 2).rounded()))\"/>" }
        if link != nil || a[.underlineStyle] as? Int ?? 0 != 0 { pr += "<w:u w:val=\"single\"/>" }
        if let c = (a[.backgroundColor] as? NSColor).flatMap(DocLook.hex) { pr += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(c)\"/>" }
        if let v = a[.superscript] as? Int, v != 0 { pr += "<w:vertAlign w:val=\"\(v > 0 ? "superscript" : "subscript")\"/>" }
        if !pr.isEmpty { pr = "<w:rPr>\(pr)</w:rPr>" }
        var out = "", plain = ""
        func flush() { if !plain.isEmpty { out += "<w:t xml:space=\"preserve\">\(xml(plain))</w:t>"; plain = "" } }
        for u in s.unicodeScalars {
            switch u.value {
            case 9: flush(); out += "<w:tab/>"
            case 0x2028, 10, 13, 11: flush(); out += "<w:br/>"
            case 12: flush(); out += "<w:br w:type=\"page\"/>"
            case 0xFFFC: flush(); if let a = a[.attachment] as? NSTextAttachment { out += picture(a) }
            default: plain.unicodeScalars.append(u)
            }
        }
        flush()
        guard !out.isEmpty else { return }
        let r = "<w:r>\(pr)\(out)</w:r>"
        body += link.map { "<w:hyperlink r:id=\"\(relation($0.absoluteString))\">\(r)</w:hyperlink>" } ?? r
    }

    private mutating func relation(_ url: String) -> String {
        if let id = linkIDs[url] { return id }
        relationCount += 1
        let id = "rId\(relationCount)"
        linkIDs[url] = id
        relations += "<Relationship Id=\"\(id)\" Type=\"\(Self.office)/hyperlink\" Target=\"\(xml(url))\" TargetMode=\"External\"/>"
        return id
    }

    private mutating func picture(_ a: NSTextAttachment) -> String {
        guard var data = DocImages.data(a), let info = DocImages.info(data) else { lost.insert(String(localized: "вложенные файлы")); return "" }
        var ext = ["public.png": "png", "public.jpeg": "jpeg", "com.compuserve.gif": "gif"][info.type] ?? ""
        if ext.isEmpty {   // остальное Word показывает не везде — кладём как PNG
            guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { lost.insert(String(localized: "вложенные файлы")); return "" }
            (data, ext) = (png, "png")
        }
        let pictures = pictures.count + 1
        self.pictures.append(("word/media/image\(pictures).\(ext)", data))
        relationCount += 1
        extensions.insert(ext)
        relations += "<Relationship Id=\"rId\(relationCount)\" Type=\"\(Self.office)/image\" Target=\"media/image\(pictures).\(ext)\"/>"
        let size = DocImages.size(a) ?? DocImages.fit(info.points), e = "cx=\"\(Int(size.width * 12700))\" cy=\"\(Int(size.height * 12700))\""
        return "<w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent \(e)/><wp:docPr id=\"\(pictures)\" name=\"Picture \(pictures)\"/><a:graphic xmlns:a=\"\(Self.drawing)/main\"><a:graphicData uri=\"\(Self.drawing)/picture\"><pic:pic xmlns:pic=\"\(Self.drawing)/picture\"><pic:nvPicPr><pic:cNvPr id=\"\(pictures)\" name=\"image\(pictures).\(ext)\"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed=\"rId\(relationCount)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext \(e)/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing>"
    }

    // MARK: Части файла

    private static let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let drawing = "http://schemas.openxmlformats.org/drawingml/2006"
    private static let word = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\""
    private static let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"

    private mutating func finish() throws -> Data {
        func put(_ name: String, _ text: String) throws { try zip.add(name, Data((Self.head + text).utf8)) }
        let main = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        let kinds = extensions.sorted().map { "<Default Extension=\"\($0)\" ContentType=\"image/\($0)\"/>" }.joined()
        try put("[Content_Types].xml", "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>\(kinds)<Override PartName=\"/word/document.xml\" ContentType=\"\(main).document.main+xml\"/><Override PartName=\"/word/styles.xml\" ContentType=\"\(main).styles+xml\"/><Override PartName=\"/word/numbering.xml\" ContentType=\"\(main).numbering+xml\"/><Override PartName=\"/word/settings.xml\" ContentType=\"\(main).settings+xml\"/></Types>")
        let rels = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        try put("_rels/.rels", rels + "<Relationship Id=\"rId1\" Type=\"\(Self.office)/officeDocument\" Target=\"word/document.xml\"/></Relationships>")
        try put("word/_rels/document.xml.rels", rels + "<Relationship Id=\"rId1\" Type=\"\(Self.office)/styles\" Target=\"styles.xml\"/><Relationship Id=\"rId2\" Type=\"\(Self.office)/numbering\" Target=\"numbering.xml\"/><Relationship Id=\"rId3\" Type=\"\(Self.office)/settings\" Target=\"settings.xml\"/>\(relations)</Relationships>")
        try put("word/settings.xml", "<w:settings \(Self.word)><w:compat><w:compatSetting w:name=\"compatibilityMode\" w:uri=\"http://schemas.microsoft.com/office/word\" w:val=\"15\"/></w:compat></w:settings>")
        try put("word/styles.xml", styles)
        try put("word/numbering.xml", numberingXML)
        let m = Int(DocLook.margin * 20)
        try put("word/document.xml", "<w:document \(Self.word) xmlns:r=\"\(Self.office)\" xmlns:wp=\"\(Self.drawing)/wordprocessingDrawing\"><w:body>\(body)<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"\(m)\" w:right=\"\(m)\" w:bottom=\"\(m)\" w:left=\"\(m)\" w:header=\"708\" w:footer=\"708\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>")
        for p in pictures { try zip.add(p.name, p.data) }
        return zip.finish()
    }

    private func spacing(_ p: NSParagraphStyle) -> String {
        "<w:spacing w:before=\"\(Int(p.paragraphSpacingBefore * 20))\" w:after=\"\(Int(p.paragraphSpacing * 20))\" w:line=\"\(Int(p.lineHeightMultiple * 240))\" w:lineRule=\"auto\"/>"
    }

    private var styles: String {
        let f = DocLook.family
        var s = "<w:styles \(Self.word)><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"\(f)\" w:eastAsia=\"\(f)\" w:hAnsi=\"\(f)\" w:cs=\"\(f)\"/><w:sz w:val=\"\(Int(DocLook.size * 2))\"/><w:szCs w:val=\"\(Int(DocLook.size * 2))\"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr>\(spacing(DocLook.paragraph()))</w:pPr></w:pPrDefault></w:docDefaults><w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/><w:rPr><w:rFonts w:ascii=\"\(f)\" w:hAnsi=\"\(f)\" w:cs=\"\(f)\"/></w:rPr></w:style>"
        for n in 1...9 {
            s += "<w:style w:type=\"paragraph\" w:styleId=\"Heading\(n)\"><w:name w:val=\"heading \(n)\"/><w:basedOn w:val=\"Normal\"/><w:next w:val=\"Normal\"/><w:qFormat/><w:pPr><w:keepNext/>\(spacing(DocLook.paragraph(level: n)))<w:outlineLvl w:val=\"\(n - 1)\"/></w:pPr><w:rPr><w:b/><w:sz w:val=\"\(Int(DocLook.headingSize(n) * 2))\"/></w:rPr></w:style>"
        }
        // «Название»: настоящий стиль Word. Размер и жирность букв пишутся ещё и у самих букв — стиль нужен для вида в списке стилей.
        s += "<w:style w:type=\"paragraph\" w:styleId=\"Title\"><w:name w:val=\"Title\"/><w:basedOn w:val=\"Normal\"/><w:next w:val=\"Normal\"/><w:qFormat/><w:pPr>\(spacing(DocLook.titleParagraph()))<w:jc w:val=\"center\"/></w:pPr><w:rPr><w:b/><w:sz w:val=\"\(Int(DocLook.titleSize * 2))\"/></w:rPr></w:style>"
        return s + "</w:styles>"
    }

    private var numberingXML: String {
        var abstract = "", nums = ""
        for (i, group) in numbering.enumerated() {
            abstract += "<w:abstractNum w:abstractNumId=\"\(i)\"><w:multiLevelType w:val=\"multilevel\"/>"
            for (n, l) in group.sorted(by: { $0.key < $1.key }) where n < 9 {
                let (format, text) = level(l, n), ind = Int((34 + 22 * CGFloat(n)) * 20)
                abstract += "<w:lvl w:ilvl=\"\(n)\"><w:start w:val=\"\(max(0, l.startingItemNumber))\"/><w:numFmt w:val=\"\(format)\"/><w:lvlText w:val=\"\(xml(text))\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(ind)\" w:hanging=\"400\"/></w:pPr></w:lvl>"
            }
            abstract += "</w:abstractNum>"
            nums += "<w:num w:numId=\"\(i + 1)\"><w:abstractNumId w:val=\"\(i)\"/></w:num>"
        }
        return "<w:numbering \(Self.word)>\(abstract)\(nums)</w:numbering>"
    }

    static let formats = ["{decimal}": "decimal", "{lower-alpha}": "lowerLetter", "{upper-alpha}": "upperLetter", "{lower-latin}": "lowerLetter",
                          "{upper-latin}": "upperLetter", "{lower-roman}": "lowerRoman", "{upper-roman}": "upperRoman"]

    private func level(_ l: NSTextList, _ n: Int) -> (String, String) {
        let f = l.markerFormat.rawValue
        for (k, v) in Self.formats where f.contains(k) {
            let own = f.replacingOccurrences(of: k, with: "%\(n + 1)")
            return (v, l.listOptions.contains(.prependEnclosingMarker) ? (0..<n).map { "%\($0 + 1)." }.joined() + own : own)
        }
        return ("bullet", DocLists.kind(l) == .ordered ? "•" : l.marker(forItemNumber: 1))
    }
}

/// Текст внутри XML: знаки разметки заменены, управляющие (их XML не допускает) убраны.
func xml(_ s: String) -> String {
    var out = ""
    out.reserveCapacity(s.utf8.count)
    for u in s.unicodeScalars {
        switch u {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"": out += "&quot;"
        default: if u.value >= 0x20 && u.value != 0xFFFE && u.value != 0xFFFF || u.value == 9 || u.value == 10 { out.unicodeScalars.append(u) }
        }
    }
    return out
}
