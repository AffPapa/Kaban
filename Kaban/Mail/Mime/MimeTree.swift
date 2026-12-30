import Foundation

/// Почта: одна строка заголовка письма (уже склеенная из свёрнутых строк).
struct MimeHeader: Sendable, Equatable {
    /// Имя, как в письме («Content-Type»).
    var name: String
    /// Сырые байты значения — без имени и двоеточия.
    var raw: Data
}

/// Почта: заголовки письма или его части. Поиск по имени — без учёта регистра.
struct MimeHeaders: Sendable, Equatable {
    var fields: [MimeHeader] = []

    /// Сырые байты первого заголовка с таким именем.
    func raw(_ name: String) -> Data? {
        fields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.raw
    }

    /// Текст заголовка: закодированные слова раскрыты, пробелы по краям убраны. nil — заголовка нет.
    func text(_ name: String) -> String? {
        raw(name).map { MailHeaderWords.decode($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Все заголовки с таким именем (например, `Received`).
    func all(_ name: String) -> [String] {
        fields.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            .map { MailHeaderWords.decode($0.raw).trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

/// Почта: часть письма — лист (текст, картинка, файл) или составная (`multipart/…`, вложенное письмо).
struct MimePart: Sendable {
    var headers = MimeHeaders()
    /// Вид строчными: `text/plain`, `multipart/alternative`…
    var contentType = "text/plain"
    /// Параметры вида (`charset`, `boundary`, `name`) — имена строчные.
    var parameters: [String: String] = [:]
    /// Упаковка: `base64`, `quoted-printable`, `7bit`…
    var transferEncoding = "7bit"
    /// `attachment`, `inline` или nil.
    var disposition: String?
    /// Имя файла, уже безопасное для диска; nil — не названо.
    var fileName: String?
    /// Content-ID без угловых скобок.
    var contentID: String?
    /// Тело части как в письме (в упаковке). У `multipart` пустое.
    var body = Data()
    var children: [MimePart] = []

    var charset: String? { parameters["charset"] }
    var isMultipart: Bool { contentType.hasPrefix("multipart/") }

    /// Тело без транспортной упаковки.
    func decodedBody() -> Data { MimeDecode.decode(body, transferEncoding: transferEncoding) }

    /// Тело как текст: по заявленной кодировке, с защитой от неверной; у HTML без кодировки — по `<meta charset>`.
    func text() -> String {
        var data = decodedBody()
        if data.count > MimeTree.maxTextBytes { data = data.prefix(MimeTree.maxTextBytes) }
        var cs = charset
        if cs == nil, contentType == "text/html" { cs = MimeTree.metaCharset(data) }
        return MailCharset.decode(data, charset: cs)
    }
}

/// Почта: вложение для списка под письмом.
struct MimeAttachment: Sendable, Equatable {
    /// Имя файла (безопасное для диска; если в письме не названо — «file-N.расширение»).
    var name: String
    /// Вид: `application/pdf`…
    var mimeType: String
    /// Размер в байтах после снятия упаковки.
    var size: Int
    /// Content-ID, если есть.
    var contentID: String?
    /// Картинка, встроенная в текст письма (а не приложенный файл).
    var isInline: Bool
    /// Путь к части в дереве: номера детей от корня.
    var path: [Int]
}

/// Почта: разобранное письмо — то, что нужно списку, экрану и хранилищу.
struct MimeMessage: Sendable {
    var root = MimePart()
    var subject = ""
    var from: MailAddress?
    var to: [MailAddress] = []
    var cc: [MailAddress] = []
    var replyTo: MailAddress?
    var date: Date?
    /// Message-ID без угловых скобок.
    var messageID: String?
    /// Текстовая версия письма; nil — её нет.
    var plainText: String?
    /// HTML-версия (сырая, НЕ чищенная — показывать только через `safeHtml()`); nil — её нет.
    var html: String?
    var attachments: [MimeAttachment] = []
    /// Вложенные картинки по Content-ID — для подстановки вместо `cid:`.
    var inlineImages: [String: MimeInlineImage] = [:]

    /// Текст для показа, поиска и предпросмотра: текстовая версия, а если её нет — текст из HTML.
    var displayText: String {
        if let p = plainText, !p.isEmpty { return p }
        if let h = html { return MailHtmlSafe.text(fromHTML: h) }
        return plainText ?? ""
    }

    /// Часть по пути из `MimeAttachment.path`.
    func part(at path: [Int]) -> MimePart? {
        var p = root
        for i in path {
            guard p.children.indices.contains(i) else { return nil }
            p = p.children[i]
        }
        return p
    }

    /// Байты вложения (для «Сохранить»).
    func data(of attachment: MimeAttachment) -> Data? { part(at: attachment.path)?.decodedBody() }

    /// Чистый HTML для показа; nil — у письма нет HTML-версии (показывать `displayText`).
    func safeHtml() -> SafeHtml? { html.map { MailHtmlSafe.clean($0, inlineImages: inlineImages) } }

    /// Код и ссылка подтверждения из этого письма.
    func found() -> MailFound { MailCodeFinder.find(subject: subject, plain: plainText, html: html) }
}

/// Почта: разбор письма RFC 5322 / MIME из байтов в дерево частей. Не падает и не зависает на любом входе:
/// глубина, число частей и размеры ограничены; что не разобралось — отдаётся простым текстом.
enum MimeTree {
    static let maxDepth = 24
    static let maxParts = 1000
    /// Сколько вложенных писем (`message/rfc822` друг в друге) разбирается вглубь. Тело вложенного письма хранится у
    /// каждого уровня своей копией: без предела письмо из 24 вложенных друг в друга писем заняло бы память 24 раза.
    /// Письмо глубже предела остаётся вложением-файлом: сохранить можно, внутрь разбор не идёт.
    static let maxNestedMessages = 3
    static let maxTextBytes = 4 * 1024 * 1024
    private static let maxHeaderBlock = 1024 * 1024
    private static let maxHeaderValue = 64 * 1024
    private static let maxInline = 24 * 1024 * 1024

    /// Главный вход: целое письмо (как отдаёт `BODY.PEEK[]`) → разобранное письмо.
    static func parse(_ data: Data) -> MimeMessage {
        let bytes = [UInt8](data)
        var count = 0
        var start = 0
        // Строка почтового ящика «From отправитель дата» перед заголовками — пропускаем.
        if bytes.starts(with: Array("From ".utf8)), let nl = bytes.prefix(512).firstIndex(of: 0x0A) { start = nl + 1 }
        var msg = MimeMessage()
        msg.root = part(bytes, start, bytes.count, depth: 0, count: &count)
        let h = msg.root.headers
        msg.subject = oneLine(h.text("Subject") ?? "")
        msg.from = h.raw("From").flatMap { MailHeaderWords.address($0) }
        msg.to = h.raw("To").map { MailHeaderWords.addresses($0) } ?? []
        msg.cc = h.raw("Cc").map { MailHeaderWords.addresses($0) } ?? []
        msg.replyTo = h.raw("Reply-To").flatMap { MailHeaderWords.address($0) }
        msg.date = h.text("Date").flatMap { MailHeaderWords.date($0) }
        msg.messageID = h.text("Message-ID").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) }.flatMap { $0.isEmpty ? nil : $0 }

        var found = Collected()
        collect(msg.root, path: [], into: &found)
        if !found.plain.isEmpty { msg.plainText = found.plain.joined(separator: "\n\n") }
        if !found.html.isEmpty { msg.html = found.html.joined(separator: "\n") }
        msg.attachments = found.attachments
        msg.inlineImages = found.inline
        if msg.plainText == nil, msg.html == nil, msg.attachments.isEmpty {
            // Ничего не выбралось (обрыв, каша в границах) — показываем тело как простой текст.
            let body = msg.root.isMultipart || msg.root.body.isEmpty ? data.prefix(maxTextBytes) : msg.root.decodedBody().prefix(maxTextBytes)
            msg.plainText = MailCharset.decode(Data(body), charset: msg.root.charset)
        }
        return msg
    }

    /// Только заголовки (как отдаёт `BODY.PEEK[HEADER]`), без тела.
    static func headers(_ data: Data) -> MimeHeaders {
        let bytes = [UInt8](data)
        return readHeaders(bytes, 0, bytes.count).headers
    }

    /// Имя файла, безопасное для диска: без путей, управляющих знаков и ведущих точек; не длиннее 200 знаков.
    static func safeFileName(_ name: String) -> String {
        var out = String.UnicodeScalarView()
        for u in name.unicodeScalars {
            if u.value < 0x20 || u.value == 0x7F || (0x200B...0x200F).contains(u.value) || (0x202A...0x202E).contains(u.value)
                || (0x2066...0x2069).contains(u.value) || u.value == 0xFEFF { continue }
            if u == "/" || u == "\\" || u == ":" { out.append("_") } else { out.append(u) }
        }
        var s = String(out).trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.count > 200 {
            let ext = (s as NSString).pathExtension
            s = String(s.prefix(190)) + (ext.isEmpty || ext.count > 8 ? "" : "." + ext)
        }
        return s
    }

    // MARK: - Заголовки

    private static func readHeaders(_ b: [UInt8], _ start: Int, _ end: Int) -> (headers: MimeHeaders, body: Int) {
        var fields = [MimeHeader]()
        var current: (name: String, value: [UInt8])?
        func flush() {
            if let c = current, fields.count < 1000 { fields.append(MimeHeader(name: c.name, raw: Data(c.value))) }
            current = nil
        }
        var pos = start
        while pos < end {
            if pos - start > maxHeaderBlock { flush(); return (MimeHeaders(fields: fields), pos) }
            var nl = pos
            while nl < end, b[nl] != 0x0A { nl += 1 }
            var lineEnd = nl
            if lineEnd > pos, b[lineEnd - 1] == 0x0D { lineEnd -= 1 }
            let next = min(end, nl + 1)
            if lineEnd == pos { flush(); return (MimeHeaders(fields: fields), next) }
            if b[pos] == 0x20 || b[pos] == 0x09, current != nil {
                var s = pos
                while s < lineEnd, b[s] == 0x20 || b[s] == 0x09 { s += 1 }
                if current!.value.count < maxHeaderValue {
                    current!.value.append(0x20)
                    current!.value += b[s..<min(lineEnd, s + maxHeaderValue)]
                }
                pos = next
                continue
            }
            guard let colon = headerColon(b, pos, lineEnd) else { flush(); return (MimeHeaders(fields: fields), pos) }
            flush()
            var nameEnd = colon
            while nameEnd > pos, b[nameEnd - 1] == 0x20 || b[nameEnd - 1] == 0x09 { nameEnd -= 1 }
            var s = colon + 1
            while s < lineEnd, b[s] == 0x20 || b[s] == 0x09 { s += 1 }
            current = (String(decoding: b[pos..<nameEnd], as: UTF8.self), Array(b[s..<min(lineEnd, s + maxHeaderValue)]))
            pos = next
        }
        flush()
        return (MimeHeaders(fields: fields), end)
    }

    /// Место двоеточия, если строка похожа на заголовок («Имя: значение»).
    private static func headerColon(_ b: [UInt8], _ start: Int, _ end: Int) -> Int? {
        var i = start
        let limit = min(end, start + 100)
        while i < limit, b[i] > 0x20, b[i] < 0x7F, b[i] != UInt8(ascii: ":") { i += 1 }
        guard i > start else { return nil }
        while i < limit, b[i] == 0x20 || b[i] == 0x09 { i += 1 }
        return i < limit && b[i] == UInt8(ascii: ":") ? i : nil
    }

    // MARK: - Дерево

    private static func part(_ b: [UInt8], _ start: Int, _ end: Int, depth: Int, nested: Int = 0, count: inout Int) -> MimePart {
        count += 1
        var p = MimePart()
        let (headers, bodyStart) = readHeaders(b, start, end)
        p.headers = headers
        if let raw = headers.raw("Content-Type") {
            let (value, params) = MailHeaderWords.parameters(raw)
            if value.contains("/"), !value.contains(" ") { p.contentType = value }
            p.parameters = params
        }
        p.transferEncoding = (headers.text("Content-Transfer-Encoding") ?? "7bit").lowercased()
        var name = p.parameters["name"]
        if let raw = headers.raw("Content-Disposition") {
            let (value, params) = MailHeaderWords.parameters(raw)
            p.disposition = value.isEmpty ? nil : value
            if let f = params["filename"], !f.isEmpty { name = f }
        }
        if let n = name.map(safeFileName), !n.isEmpty { p.fileName = n }
        if let id = headers.text("Content-ID")?.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")), !id.isEmpty { p.contentID = id }

        let plainBody = !["base64", "quoted-printable"].contains(p.transferEncoding)
        if p.isMultipart, depth < maxDepth, plainBody, let boundary = p.parameters["boundary"], !boundary.isEmpty {
            let ranges = split(b, bodyStart, end, boundary: Array(boundary.utf8))
            for r in ranges {
                if count >= maxParts { break }
                p.children.append(part(b, r.lowerBound, r.upperBound, depth: depth + 1, nested: nested, count: &count))
            }
            if !p.children.isEmpty { return p }
            // Границы не нашлись — это не составное письмо, а текст.
            p.contentType = "text/plain"
        } else if p.isMultipart {
            p.contentType = depth >= maxDepth ? "application/octet-stream" : "text/plain"
        }
        if p.contentType == "message/rfc822", depth < maxDepth, nested < maxNestedMessages, plainBody, count < maxParts {
            p.children = [part(b, bodyStart, end, depth: depth + 1, nested: nested + 1, count: &count)]
        }
        p.body = Data(b[bodyStart..<end])
        return p
    }

    /// Куски между строками-границами `--граница`. Нет закрывающей границы (обрыв) — последний кусок до конца.
    private static func split(_ b: [UInt8], _ start: Int, _ end: Int, boundary: [UInt8]) -> [Range<Int>] {
        var out = [Range<Int>]()
        var contentStart: Int?
        let dash = UInt8(ascii: "-")
        let m = boundary.count
        var j = start
        while j + 2 + m <= end {
            guard b[j] == dash, b[j + 1] == dash, j == start || b[j - 1] == 0x0A else { j += 1; continue }
            var same = true
            for k in 0..<m where b[j + 2 + k] != boundary[k] { same = false; break }
            var after = j + 2 + m
            let closing = same && after + 1 < end && b[after] == dash && b[after + 1] == dash
            if same, !closing, after < end, b[after] != 0x0D, b[after] != 0x0A, b[after] != 0x20, b[after] != 0x09 { same = false }
            guard same else { j += 1; continue }
            if let s = contentStart {
                var e = j
                if e > s, b[e - 1] == 0x0A { e -= 1 }
                if e > s, b[e - 1] == 0x0D { e -= 1 }
                out.append(s..<max(s, e))
            }
            if closing || out.count >= maxParts { contentStart = nil; break }
            while after < end, b[after] != 0x0A { after += 1 }
            contentStart = min(end, after + 1)
            j = contentStart!
        }
        if let s = contentStart, s <= end { out.append(s..<end) }
        return out
    }

    // MARK: - Что показать

    private struct Collected {
        var plain = [String]()
        var html = [String]()
        var attachments = [MimeAttachment]()
        var inline = [String: MimeInlineImage]()
        var inlineBytes = 0
    }

    private static func collect(_ p: MimePart, path: [Int], into acc: inout Collected) {
        if p.isMultipart {
            if p.contentType == "multipart/alternative" {
                // Версии одного текста: текстовая — первая найденная, HTML — последняя.
                var plain: [String]?
                var html: [String]?
                for (i, child) in p.children.enumerated() {
                    var own = Collected()
                    own.inlineBytes = acc.inlineBytes
                    collect(child, path: path + [i], into: &own)
                    if plain == nil, !own.plain.isEmpty { plain = own.plain }
                    if !own.html.isEmpty { html = own.html }
                    acc.attachments += own.attachments
                    acc.inline.merge(own.inline) { old, _ in old }
                    acc.inlineBytes = own.inlineBytes
                }
                acc.plain += plain ?? []
                acc.html += html ?? []
            } else {
                for (i, child) in p.children.enumerated() { collect(child, path: path + [i], into: &acc) }
            }
            return
        }
        let type = p.contentType
        let isFile = p.disposition == "attachment" || p.fileName != nil
        if type == "text/plain" || type == "text/html", !isFile {
            let text = p.text()
            if type == "text/plain" { if !text.isEmpty { acc.plain.append(text) } } else if !text.isEmpty { acc.html.append(text) }
            return
        }
        let data = p.decodedBody()
        if p.body.isEmpty, type.hasPrefix("text/") { return }
        let isImage = type.hasPrefix("image/")
        if isImage, let id = p.contentID, acc.inline[id] == nil, acc.inlineBytes + data.count <= maxInline {
            acc.inline[id] = MimeInlineImage(mimeType: type, data: data)
            acc.inlineBytes += data.count
        }
        var name = p.fileName ?? ""
        if name.isEmpty {
            if type == "message/rfc822", let s = p.children.first?.headers.text("Subject"), !safeFileName(oneLine(s)).isEmpty {
                name = safeFileName(oneLine(s)) + ".eml"
            } else {
                name = "file-" + (path.isEmpty ? "1" : path.map { String($0 + 1) }.joined(separator: ".")) + "." + fileExtension(type)
            }
        }
        acc.attachments.append(MimeAttachment(name: name, mimeType: type, size: data.count, contentID: p.contentID,
                                              isInline: isImage && p.contentID != nil && p.disposition != "attachment", path: path))
    }

    private static func fileExtension(_ type: String) -> String {
        switch type {
        case "image/jpeg", "image/jpg": return "jpg"
        case "text/plain": return "txt"
        case "text/html": return "html"
        case "text/calendar": return "ics"
        case "message/rfc822": return "eml"
        case "application/octet-stream": return "bin"
        default:
            let sub = type.split(separator: "/").last.map(String.init) ?? "bin"
            let clean = sub.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
            return clean.isEmpty || clean.count > 8 ? "bin" : clean
        }
    }

    private static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\t" || $0 == " " }).joined(separator: " ")
    }

    /// Кодировка из `<meta charset=…>` в первых двух килобайтах HTML.
    static func metaCharset(_ data: Data) -> String? {
        let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
        guard let r = head.range(of: "charset=") else { return nil }
        let tail = head[r.upperBound...].drop { $0 == "\"" || $0 == "'" || $0 == " " }
        let name = tail.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return name.isEmpty ? nil : String(name)
    }
}
