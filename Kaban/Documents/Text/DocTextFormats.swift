// Файлы текстового документа: что читаем, что пишем и что при этом теряется. Вид файла решает расширение и сверяет
// подпись внутри; системе угадывать вид не даём — иначе «.txt» или «.doc» с HTML внутри пошёл бы за картинками в сеть.
import AppKit

@MainActor
enum DocTextFormats {
    static let readable = ["docx", "doc", "rtf", "rtfd", "odt", "txt", "md"]
    static let writable = ["docx", "rtf", "pdf", "txt"]

    nonisolated static let maxFile = 50 << 20
    nonisolated static let limits = XlsxLimits(fileBytes: maxFile, entryBytes: 64 << 20, totalBytes: 200 << 20, entries: 5000)

    static func error(_ e: XlsxError) -> DocFileError {
        switch e {
        case .legacyOrProtected: .locked
        case .tooBig: .tooBig
        case .unsupported: .unsupported
        case .notSpreadsheet, .damaged: .damaged
        }
    }

    // MARK: Чтение

    static func read(_ url: URL) throws -> (text: NSAttributedString, loss: DocLoss) {
        let ext = url.pathExtension.lowercased()
        guard readable.contains(ext) else { throw DocFileError.unsupported }
        if ext == "rtfd" { return try readRTFD(url) }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= maxFile else { throw DocFileError.tooBig }
        return try read(try Data(contentsOf: url), ext: ext)
    }

    static func read(_ data: Data, ext: String) throws -> (text: NSAttributedString, loss: DocLoss) {
        guard data.count <= maxFile else { throw DocFileError.tooBig }
        switch ext {
        case "docx":
            return try DocxReader.read(data)
        case "doc":
            // «.doc» нередко оказывается переименованным .rtf или .docx.
            if data.starts(with: Data("{\\rtf".utf8)) { return try read(data, ext: "rtf") }
            if XlsxZip.isZip(data) { return try DocxReader.read(data) }
            guard XlsxZip.isCompoundDocument(data) else { throw DocFileError.damaged }
            let t = try system(data, .docFormat)
            return (t, DocLoss(items: [String(localized: "уровни заголовков"), String(localized: "картинки, сноски и колонтитулы, если они были")]))
        case "rtf":
            guard let t = readRTF(data) else { throw DocFileError.damaged }
            var lost: [String] = []
            if data.range(of: Data("\\pict".utf8)) != nil { lost.append(String(localized: "картинки")) }
            if data.range(of: Data("\\footnote".utf8)) != nil { lost.append(String(localized: "сноски")) }
            if data.range(of: Data("\\header".utf8)) != nil || data.range(of: Data("\\footer".utf8)) != nil { lost.append(String(localized: "колонтитулы")) }
            return (try ready(t), DocLoss(items: lost))
        case "odt":
            return try readODT(data)
        case "txt":
            guard let s = plainText(data) else { throw DocFileError.damaged }
            return (try ready(NSAttributedString(string: lines(s), attributes: DocLook.base())), DocLoss())
        case "md":
            guard let s = plainText(data) else { throw DocFileError.damaged }
            let (t, loss) = DocMarkdown.read(lines(s))
            return (try ready(t), loss)
        default:
            throw DocFileError.unsupported
        }
    }

    private static func ready(_ t: NSAttributedString) throws -> NSAttributedString {
        guard t.length <= DocLook.maxCharacters else { throw DocFileError.tooBig }
        let m = NSMutableAttributedString(attributedString: t)
        DocLook.adopt(m)
        return m
    }

    private static func system(_ data: Data, _ type: NSAttributedString.DocumentType) throws -> NSAttributedString {
        guard let t = try? NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil) else { throw DocFileError.damaged }
        return try ready(t)
    }

    private static func lines(_ s: String) -> String { s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }

    /// Кодировка сама: UTF-8, UTF-16 (с меткой и без), иначе Windows-1251. nil — это не текст.
    nonisolated static func plainText(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        var s: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { s = String(data: data, encoding: .utf16) } else {
            // Без метки: у русского и латинского текста в UTF-16 каждый второй байт — 0 или 4, в обычном тексте таких нет.
            let head = [UInt8](data.prefix(4096)), pairs = head.count / 2
            func share(_ odd: Int) -> Double { pairs == 0 ? 0 : Double((0..<pairs).filter { [0, 4].contains(head[$0 * 2 + odd]) }.count) / Double(pairs) }
            if data.count % 2 == 0, share(1) > 0.7 { s = String(data: data, encoding: .utf16LittleEndian) }
            else if data.count % 2 == 0, share(0) > 0.7 { s = String(data: data, encoding: .utf16BigEndian) }
            else { s = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251) }
        }
        guard let s, !s.unicodeScalars.contains("\0") else { return nil }
        return s
    }

    // MARK: RTF

    private static let mark = Data("\\partightenfactor10".utf8), outline = Data("\\outlinelevel".utf8)

    /// Уровень заголовка Word (`\outlinelevel0`) система не читает — дописываем рядом нашу пометку (`DocLook.setLevel`).
    static func readRTF(_ data: Data) -> NSAttributedString? {
        guard data.starts(with: Data("{\\rtf".utf8)) else { return nil }
        let d = after(outline, in: data) { n in 0...8 ~= n ? mark + Data("\(n + 1)".utf8) : nil }
        return try? NSAttributedString(data: d, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
    }

    /// RTF с уровнями заголовков, понятными Word.
    static func rtf(_ t: NSAttributedString) -> Data? {
        t.rtf(from: NSRange(location: 0, length: t.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            .map { after(mark, in: $0) { n in 1...9 ~= n ? outline + Data("\(n - 1)".utf8) : nil } }
    }

    /// После каждого слова `word` с одной цифрой вписать то, что вернёт `add`.
    private static func after(_ word: Data, in data: Data, _ add: (Int) -> Data?) -> Data {
        var out = Data(), from = data.startIndex
        while let r = data.range(of: word, in: from..<data.endIndex) {
            guard r.upperBound < data.endIndex else { break }
            let c = Int(data[r.upperBound]) - 48, next = r.upperBound + 1
            out += data[from..<min(next, data.endIndex)]
            from = next
            let more = next < data.endIndex && 48...57 ~= data[next]
            if 0...9 ~= c, !more, let a = add(c) { out += a }
        }
        return out + data[from..<data.endIndex]
    }

    private static func readRTFD(_ url: URL) throws -> (text: NSAttributedString, loss: DocLoss) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isSymbolicLinkKey]
        var total = 0, count = 0
        for case let f as URL in FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) ?? .init() {
            let v = try f.resourceValues(forKeys: keys)
            guard v.isSymbolicLink != true else { throw DocFileError.damaged }   // ссылка увела бы чтение за пределы документа
            total += v.fileSize ?? 0
            count += 1
            guard total <= limits.totalBytes, count <= limits.entries else { throw DocFileError.tooBig }
        }
        // «TXT.rtf» папкой — не текст: у папки нельзя спрашивать байты (исключение, которое Swift не ловит).
        guard let w = try? FileWrapper(url: url, options: .immediate), w.isDirectory,
              let main = w.fileWrappers?["TXT.rtf"], main.isRegularFile, main.regularFileContents?.starts(with: Data("{\\rtf".utf8)) == true,
              let t = NSAttributedString(rtfdFileWrapper: w, documentAttributes: nil) else { throw DocFileError.damaged }
        let m = NSMutableAttributedString(attributedString: t)
        var strange: [NSRange] = []
        m.enumerateAttribute(.attachment, in: NSRange(location: 0, length: m.length)) { v, r, _ in
            if let a = v as? NSTextAttachment, DocImages.data(a).flatMap(DocImages.info) == nil { strange.append(r) }
        }
        strange.reversed().forEach { m.deleteCharacters(in: $0) }
        return (try ready(m), DocLoss(items: strange.isEmpty ? [] : [String(localized: "вложенные файлы")]))
    }

    // MARK: ODT

    /// .odt читает система, но только после проверки архива: пределы распаковки, объявления типа, картинки из сети.
    private static func readODT(_ data: Data) throws -> (text: NSAttributedString, loss: DocLoss) {
        do {
            let zip = try XlsxZip(data, limits: limits)
            guard !zip.repeated else { throw DocFileError.damaged }
            for name in zip.entries.keys where name.hasSuffix(".xml") && name != "content.xml" { if let d = try zip.read(name), !d.isEmpty { _ = try DocXmlTree.parse(d) } }
            guard let content = try zip.read("content.xml") else { throw DocFileError.damaged }
            let root = try DocXmlTree.parse(content)
            var lost = Set<String>(), headings: [(String, Int)] = [], stack = [root]
            while let n = stack.popLast() {
                switch n.name {
                case "h": headings.append((all(n), n.attributes["outline-level"].flatMap(Int.init) ?? 1))
                case "image": lost.insert(n.attributes["href"]?.contains("://") == true ? String(localized: "картинки из сети (не загружались)") : String(localized: "картинки"))
                case "note": lost.insert(String(localized: "сноски"))
                case "annotation": lost.insert(String(localized: "примечания"))
                case "tracked-changes": lost.insert(String(localized: "история правок (показан итог)"))
                default: break
                }
                stack += n.children.reversed()   // порядок текста: заголовки нужны по очереди
            }
            let t = NSMutableAttributedString(attributedString: try system(data, .openDocument))
            mark(headings, in: t)
            return (t, DocLoss(items: lost.sorted()))
        } catch let e as XlsxError { throw error(e) }
    }

    private static func all(_ n: DocXmlTree.Node) -> String { n.text + n.children.map(all).joined() }

    /// Заголовки .odt система отдаёт обычными абзацами: находим их по тексту, по порядку.
    /// Знаки сверяются по порядку («ток» — не «кот»); пустой заголовок пропускается и следующих не задерживает.
    static func mark(_ headings: [(String, Int)], in t: NSMutableAttributedString) {
        func letters(_ s: String) -> String { s.filter { !$0.isWhitespace } }
        var rest = headings.filter { !letters($0.0).isEmpty }[...], p = 0
        while p < t.length, let h = rest.first {
            let r = t.ns.paragraphRange(for: NSRange(location: p, length: 0))
            if letters(t.ns.substring(with: r)) == letters(h.0) {
                t.enumerateAttribute(.paragraphStyle, in: r) { v, q, _ in
                    let s = ((v as? NSParagraphStyle) ?? DocLook.paragraph()).mutableCopy() as! NSMutableParagraphStyle
                    DocLook.setLevel(h.1, s)
                    t.addAttribute(.paragraphStyle, value: s, range: q)
                }
                rest.removeFirst()
            }
            p = NSMaxRange(r)
        }
    }

    // MARK: Запись

    static func write(_ text: NSAttributedString, ext: String) throws -> (data: Data, loss: DocLoss) {
        var pictures = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { v, _, stop in if v != nil { pictures = true; stop.pointee = true } }
        switch ext {
        case "docx":
            let m = NSMutableAttributedString(attributedString: text)
            DocLook.adopt(m)
            return try DocxWriter.write(m)
        case "rtf":
            guard let d = rtf(text) else { throw DocFileError.damaged }
            return (d, DocLoss(items: pictures ? [String(localized: "картинки")] : []))
        case "pdf":
            let pages = DocPages(text)
            guard let d = pages.pdf() else { throw DocFileError.damaged }
            return (d, DocLoss(items: pages.isCut ? [String(localized: "страницы, которые не поместились")] : []))
        case "txt":
            return (Data(plain(text).utf8), DocLoss(items: [String(localized: "оформление")] + (pictures ? [String(localized: "картинки")] : [])))
        default:
            throw DocFileError.unsupported
        }
    }

    /// Голый текст: номера пунктов остаются, ячейки одной строки таблицы разделены табуляцией.
    static func plain(_ t: NSAttributedString) -> String {
        let s = t.ns
        var out = "", p = 0
        while p < s.length {
            let r = s.paragraphRange(for: NSRange(location: p, length: 0)), content = DocLists.content(t, r)
            if content > r.location {
                let level = max(0, DocLists.lists(t, at: r.location).count - 1)
                out += String(repeating: "    ", count: level) + s.substring(with: NSRange(location: r.location, length: content - r.location)).trimmingCharacters(in: .whitespaces) + " "
            }
            var line = s.substring(with: NSRange(location: content, length: NSMaxRange(r) - content))
            p = NSMaxRange(r)
            // Конец ячейки, за которой в той же строке стоит ещё одна, — табуляция.
            if let a = DocTable.blocks(t, at: r.location).first, let b = DocTable.blocks(t, at: p).first, a !== b, a.table === b.table, a.startingRow == b.startingRow, line.hasSuffix("\n") {
                line = line.dropLast() + "\t"
            }
            out += line
        }
        // Разрыв страницы посреди абзаца — тоже конец строки: без него «100» и «200» с разных страниц склеивались в «100200».
        // У края абзаца перевод строки уже есть, второй не нужен.
        return out.replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\n\u{0C}", with: "\n").replacingOccurrences(of: "\u{0C}\n", with: "\n").replacingOccurrences(of: "\u{0C}", with: "\n")
            .filter { $0 != "\u{FFFC}" }
    }
}
