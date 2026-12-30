import Foundation

/// Почта: итог чистки HTML письма перед показом.
struct SafeHtml: Sendable, Equatable {
    /// Чистый кусок разметки (без `<html>` и `<body>`); внешние картинки заменены пустышкой.
    var html: String
    /// Исходные адреса внешних картинок по порядку появления (http и https), без повторов.
    var externalImages: [String]
    /// Были ли в письме внешние картинки (экран показывает полосу «Показать картинки»).
    var hadExternalImages: Bool { !externalImages.isEmpty }

    /// Тот же кусок, но внешние картинки возвращены на место (после разрешения человека).
    func htmlShowingImages() -> String {
        let parts = html.components(separatedBy: MailHtmlSafe.stubPrefix)
        guard parts.count > 1 else { return html }
        var out = parts[0]
        for part in parts.dropFirst() {
            // part начинается с «N"…»
            if let q = part.firstIndex(of: "\""), let n = Int(part[..<q]), externalImages.indices.contains(n) {
                out += "src=\"" + MailHtmlSafe.escapeAttribute(externalImages[n]) + "\"" + part[part.index(after: q)...]
            } else {
                out += MailHtmlSafe.stubPrefix + part
            }
        }
        return out
    }

    /// Целая страница для показа: кодировка, запрет всего сетевого, кроме (по разрешению) картинок.
    func document(showImages: Bool) -> String {
        let img = showImages ? "data: http: https:" : "data:"
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
            + "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src \(img); style-src 'unsafe-inline'\">"
            + "</head><body>" + (showImages ? htmlShowingImages() : html) + "</body></html>"
    }
}

/// Почта: вложенная в письмо картинка для подстановки вместо `cid:`.
struct MimeInlineImage: Sendable, Equatable {
    /// Вид: `image/png`, `image/jpeg`…
    var mimeType: String
    /// Сами байты картинки (уже без транспортной упаковки).
    var data: Data
}

/// Почта: чистка HTML письма перед показом. Разметка не «вычищается по месту», а читается по тегам
/// и пишется заново: наружу попадают только разрешённые теги и атрибуты, весь текст и значения
/// экранируются. Скрипты, формы, вставки, автопереходы, внешние стили, обработчики `on…`,
/// адреса `javascript:` — не переносятся. Внешние картинки заменяются пустышкой, их адреса — в списке.
enum MailHtmlSafe {
    /// Чистит разметку. `inlineImages` — картинки письма по Content-ID (без угловых скобок).
    static func clean(_ html: String, inlineImages: [String: MimeInlineImage] = [:]) -> SafeHtml {
        let bytes = Array(html.utf8.prefix(maxInput))
        var scan = HtmlScanner(bytes)
        var out = [UInt8]()
        out.reserveCapacity(bytes.count + bytes.count / 8)
        var external = [String]()
        var externalIndex = [String: Int]()
        var skip: (name: String, depth: Int)?
        var budget = maxEmbedded

        while let token = scan.next() {
            if let s = skip {
                switch token {
                case .start(let name, _, let selfClosing) where name == s.name && !selfClosing:
                    skip = (s.name, min(s.depth + 1, 10_000))
                case .end(let name) where name == s.name:
                    skip = s.depth <= 1 ? nil : (s.name, s.depth - 1)
                default: break
                }
                continue
            }
            switch token {
            case .text(let range):
                escapeText(bytes[range], into: &out)
            case .raw(let name, let range):
                if name == "style", let css = cleanCSS(String(decoding: bytes[range], as: UTF8.self), block: true), !css.isEmpty {
                    out += Array("<style>".utf8) + Array(css.utf8) + Array("</style>".utf8)
                }
            case .start(let name, let attrs, let selfClosing):
                if dropWithContent.contains(name) {
                    let foreign = name == "svg" || name == "math"
                    if !voidTags.contains(name), !(foreign && selfClosing) { skip = (name, 1) }
                    continue
                }
                if name == "img" {
                    if let tag = image(attrs, inlineImages, &external, &externalIndex, &budget) { out += Array(tag.utf8) }
                    continue
                }
                guard allowedTags.contains(name) else { continue }
                var tag = "<" + (name == "body" ? "div" : name)
                var seen = Set<String>()
                for (key, raw) in attrs.prefix(maxAttributes) {
                    guard seen.insert(key).inserted else { continue }
                    if key == "style" {
                        if let css = cleanCSS(decodeEntities(raw), block: false), !css.isEmpty {
                            tag += " style=\"" + escapeAttribute(css) + "\""
                        }
                    } else if key == "href" {
                        if name == "a", let url = safeLink(decodeEntities(raw)) { tag += " href=\"" + escapeAttribute(url) + "\"" }
                    } else if allowedAttributes.contains(key) {
                        tag += " " + key + "=\"" + escapeAttribute(decodeEntities(raw)) + "\""
                    }
                }
                out += Array((tag + ">").utf8)
            case .end(let name):
                if allowedTags.contains(name), !voidTags.contains(name) {
                    out += Array(("</" + (name == "body" ? "div" : name) + ">").utf8)
                }
            }
        }
        return SafeHtml(html: String(decoding: out, as: UTF8.self), externalImages: external)
    }

    /// Простой текст из HTML: без тегов, скриптов и стилей; абзацы и строки таблиц — с новой строки.
    static func text(fromHTML html: String) -> String {
        let bytes = Array(html.utf8.prefix(maxInput))
        var scan = HtmlScanner(bytes)
        var out = ""
        var skip: (name: String, depth: Int)?
        while let token = scan.next() {
            if let s = skip {
                switch token {
                case .start(let name, _, let selfClosing) where name == s.name && !selfClosing: skip = (s.name, min(s.depth + 1, 10_000))
                case .end(let name) where name == s.name: skip = s.depth <= 1 ? nil : (s.name, s.depth - 1)
                default: break
                }
                continue
            }
            switch token {
            case .text(let range):
                out += decodeEntities(String(decoding: bytes[range], as: UTF8.self))
                    .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            case .raw: break
            case .start(let name, _, let selfClosing):
                if dropWithContent.contains(name), name != "button", name != "select" {
                    let foreign = name == "svg" || name == "math"
                    if !voidTags.contains(name), !(foreign && selfClosing) { skip = (name, 1) }
                } else if name == "br" || blockTags.contains(name) { out += "\n" }
                else if name == "td" || name == "th" { out += " " }
            case .end(let name):
                if blockTags.contains(name) { out += "\n" }
            }
        }
        return tidy(out)
    }

    /// Ссылки письма: адрес и видимый текст (с подписями картинок внутри ссылки). Адреса не проверяются.
    static func links(inHTML html: String) -> [(href: String, text: String)] {
        let bytes = Array(html.utf8.prefix(maxInput))
        var scan = HtmlScanner(bytes)
        var out = [(href: String, text: String)]()
        var current: (href: String, text: String)?
        while let token = scan.next() {
            switch token {
            case .start(let name, let attrs, _):
                if name == "a" {
                    if let c = current { out.append((c.href, tidy(c.text))) }
                    current = nil
                    if let raw = attrs.first(where: { $0.0 == "href" })?.1 { current = (cleanURL(decodeEntities(raw)), "") }
                } else if name == "img", current != nil, let alt = attrs.first(where: { $0.0 == "alt" })?.1 {
                    current!.text += " " + decodeEntities(alt) + " "
                } else if current != nil, name == "br" || name == "td" || name == "div" || name == "p" { current!.text += " " }
            case .end(let name):
                if name == "a", let c = current { out.append((c.href, tidy(c.text))); current = nil }
            case .text(let range):
                if current != nil, current!.text.utf8.count < 400 {
                    current!.text += decodeEntities(String(decoding: bytes[range], as: UTF8.self))
                }
            case .raw: break
            }
            if out.count >= 2000 { break }
        }
        if let c = current { out.append((c.href, tidy(c.text))) }
        return out
    }

    // MARK: - Правила

    private static let maxInput = 12 * 1024 * 1024
    private static let maxAttributes = 64
    private static let maxEmbedded = 24 * 1024 * 1024
    private static let maxCSS = 512 * 1024

    private static let allowedTags: Set<String> = [
        "a", "abbr", "address", "article", "aside", "b", "bdi", "bdo", "big", "blockquote", "body", "br", "caption", "center",
        "cite", "code", "col", "colgroup", "dd", "del", "details", "dfn", "div", "dl", "dt", "em", "figcaption", "figure",
        "font", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "i", "ins", "kbd", "li", "main", "mark",
        "nav", "ol", "p", "pre", "q", "s", "samp", "section", "small", "span", "strike", "strong", "sub", "summary", "sup",
        "table", "tbody", "td", "tfoot", "th", "thead", "tr", "tt", "u", "ul", "var", "wbr",
    ]
    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
        "frame", "keygen", "bgsound",
    ]
    /// Убираются вместе с содержимым. Остальные незнакомые теги убираются сами, а текст внутри остаётся.
    private static let dropWithContent: Set<String> = [
        "object", "embed", "applet", "svg", "math", "select", "button", "template", "audio", "video", "frameset",
        "canvas", "datalist", "dialog", "marquee", "portal",
    ]
    private static let allowedAttributes: Set<String> = [
        "align", "valign", "width", "height", "border", "cellpadding", "cellspacing", "bgcolor", "color", "face", "size",
        "colspan", "rowspan", "dir", "lang", "title", "alt", "class", "id", "nowrap", "start", "type", "span", "role",
    ]
    private static let blockTags: Set<String> = [
        "p", "div", "tr", "li", "h1", "h2", "h3", "h4", "h5", "h6", "table", "blockquote", "pre", "hr", "ul", "ol",
        "section", "article", "header", "footer", "dt", "dd",
    ]
    private static let imageTypes: Set<String> = ["image/png", "image/jpeg", "image/jpg", "image/gif", "image/webp", "image/bmp"]

    private static let stub = "data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw=="
    /// Метка пустышки. В тексте письма появиться не может: кавычки в тексте и значениях экранируются.
    fileprivate static let stubPrefix = "src=\"" + stub + "\" data-kaban-img=\""

    // MARK: - Картинки и ссылки

    private static func image(_ attrs: [(String, String)], _ inline: [String: MimeInlineImage],
                              _ external: inout [String], _ index: inout [String: Int], _ budget: inout Int) -> String? {
        guard let raw = attrs.first(where: { $0.0 == "src" })?.1 else { return nil }
        let src = cleanURL(decodeEntities(raw))
        let lower = String(src.prefix(64)).lowercased()
        var tag = "<img "
        if lower.hasPrefix("cid:") {
            var id = String(src.dropFirst(4)).removingPercentEncoding ?? String(src.dropFirst(4))
            id = id.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            guard let pic = inline[id] ?? inline.first(where: { $0.key.caseInsensitiveCompare(id) == .orderedSame })?.value,
                  imageTypes.contains(pic.mimeType.lowercased()), pic.data.count <= budget else { return nil }
            budget -= pic.data.count
            tag += "src=\"data:" + pic.mimeType.lowercased() + ";base64," + pic.data.base64EncodedString() + "\""
        } else if lower.hasPrefix("data:") {
            guard let comma = src.firstIndex(of: ","), src.utf8.count <= budget else { return nil }
            let head = src[src.index(src.startIndex, offsetBy: 5)..<comma].lowercased()
            let headParts = head.split(separator: ";").map(String.init)
            guard let type = headParts.first, imageTypes.contains(type), headParts.last == "base64" else { return nil }
            let body = src[src.index(after: comma)...]
            guard body.utf8.allSatisfy({ c in
                (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x2B || c == 0x2F || c == 0x3D
            }) else { return nil }
            budget -= src.utf8.count
            tag += "src=\"data:" + type + ";base64," + body + "\""
        } else {
            var url = src
            if url.hasPrefix("//") { url = "https:" + url }
            let l = String(url.prefix(8)).lowercased()
            guard l.hasPrefix("http://") || l.hasPrefix("https://"), url.utf8.count <= 4096 else { return nil }
            let n: Int
            if let known = index[url] { n = known } else {
                guard external.count < 2000 else { return nil }
                n = external.count; external.append(url); index[url] = n
            }
            tag += stubPrefix + String(n) + "\""
        }
        var seen = Set<String>()
        for (key, value) in attrs.prefix(maxAttributes) {
            guard seen.insert(key).inserted else { continue }
            if key == "style" {
                if let css = cleanCSS(decodeEntities(value), block: false), !css.isEmpty { tag += " style=\"" + escapeAttribute(css) + "\"" }
            } else if ["alt", "width", "height", "border", "align", "title", "class", "id"].contains(key) {
                tag += " " + key + "=\"" + escapeAttribute(decodeEntities(value)) + "\""
            }
        }
        return tag + ">"
    }

    /// Убирает то, что браузер молча выбрасывает из адреса: пробелы по краям, табуляции и переносы внутри, управляющие знаки.
    static func cleanURL(_ value: String) -> String {
        var s = String.UnicodeScalarView()
        for u in value.unicodeScalars where u.value > 0x1F && u.value != 0x7F && u.value != 0xAD && !(0x200B...0x200F).contains(u.value)
            && u.value != 0xFEFF && u.value != 0x2028 && u.value != 0x2029 {
            s.append(u)
        }
        return String(s).trimmingCharacters(in: .whitespaces)
    }

    /// Адрес ссылки, если он http, https или mailto; иначе nil (`javascript:`, `data:`, относительные и прочие).
    static func safeLink(_ value: String) -> String? {
        let url = cleanURL(value)
        guard url.utf8.count <= 8192 else { return nil }
        let lower = String(url.prefix(10)).lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") { return url }
        return nil
    }

    // MARK: - Стили

    /// Чистит стиль (атрибут или блок). nil — стиль выбрасывается целиком.
    static func cleanCSS(_ source: String, block: Bool) -> String? {
        guard source.utf8.count <= maxCSS else { return nil }
        if source.contains("\\") { return nil }                        // обход через «\75 rl(»
        // Примечания «/* … */» — долой (незакрытое — до конца).
        var css = cut(source, from: "/*") { rest in rest.range(of: "*/")?.upperBound }
        if block {
            css = css.replacingOccurrences(of: "<!--", with: "").replacingOccurrences(of: "-->", with: "")
            if css.contains("<") { return nil }
            // Внешние стили: «@import …;» — долой.
            css = cut(css, from: "@import") { rest in
                guard let end = rest.firstIndex(where: { $0 == ";" || $0 == "\n" || $0 == "}" }) else { return nil }
                return rest[end] == ";" ? rest.index(after: end) : end
            }
        }
        // Адреса в стилях: остаются только вложенные картинки `data:image/…`.
        var kept = ""
        var rest = Substring(css)
        while let a = rest.range(of: "url(", options: .caseInsensitive) {
            kept += rest[..<a.lowerBound]
            // Адрес в кавычках может сам содержать скобку: «url('a)b')».
            var search = rest[a.upperBound...].drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
            if let q = search.first, q == "\"" || q == "'" {
                // Кавычка не закрыта или внутри перевод строки: WebKit рвёт такую строку на переводе и читает дальше
                // как новый стиль — то, что чистка сочла «адресом в кавычках», стало бы вторым `url()`. Стиль долой целиком.
                guard let endQuote = search.dropFirst().firstIndex(of: q), !search[..<endQuote].contains(where: \.isNewline) else { return nil }
                search = search[endQuote...]
            }
            guard let close = search.firstIndex(of: ")") else { rest = ""; break }
            let inner = rest[a.upperBound..<close].trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'")).lowercased()
            // Вложенная картинка — это только знаки base64 и служебные знаки адреса: ни пробелов, ни кавычек, ни скобок внутри.
            let plain = inner.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+/=:;,.-".contains($0)) }
            let fine = plain && imageTypes.contains { inner.hasPrefix("data:" + $0 + ";base64,") }
            if fine { kept += rest[a.lowerBound...close] } else { kept += "none" }
            rest = rest[rest.index(after: close)...]
        }
        css = kept + rest
        let lower = css.lowercased()
        for bad in ["expression", "javascript", "vbscript", "behavior", "-moz-binding", "@import", "image-set", "@font-face", "@namespace"]
        where lower.contains(bad) {
            return nil
        }
        return css.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Вырезает куски, начинающиеся словом `from`; конец куска даёт `end` (nil — до конца текста). За один проход.
    private static func cut(_ text: String, from: String, end: (Substring) -> Substring.Index?) -> String {
        var out = ""
        var rest = Substring(text)
        while let a = rest.range(of: from, options: .caseInsensitive) {
            out += rest[..<a.lowerBound]
            guard let stop = end(rest[a.upperBound...]) else { rest = ""; break }
            rest = rest[stop...]
        }
        return out + rest
    }

    // MARK: - Экранирование и сущности

    static func escapeAttribute(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.utf8.count + 8)
        for u in value.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default:
                if u.value < 0x20, u != "\n", u != "\t" { continue }
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    /// Текст между тегами: угловые скобки и кавычки экранируются; готовые сущности (`&nbsp;`, `&#8212;`) остаются.
    private static func escapeText(_ text: ArraySlice<UInt8>, into out: inout [UInt8]) {
        var i = text.startIndex
        let end = text.endIndex
        while i < end {
            let c = text[i]
            switch c {
            case UInt8(ascii: "<"): out += [0x26, 0x6C, 0x74, 0x3B]
            case UInt8(ascii: ">"): out += [0x26, 0x67, 0x74, 0x3B]
            case UInt8(ascii: "\""): out += Array("&quot;".utf8)
            case UInt8(ascii: "&"):
                var j = i + 1
                if j < end, text[j] == UInt8(ascii: "#") { j += 1 }
                let start = j
                while j < end, j - start < 12, isAlnum(text[j]) { j += 1 }
                if j < end, j > start, text[j] == UInt8(ascii: ";") { out.append(c) } else { out += Array("&amp;".utf8) }
            case 0:
                break
            default: out.append(c)
            }
            i += 1
        }
    }

    @inline(__always) private static func isAlnum(_ c: UInt8) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "colon": ":", "tab": "\t", "newline": "\n",
        "mdash": "—", "ndash": "–", "laquo": "«", "raquo": "»", "hellip": "…", "copy": "©", "reg": "®", "trade": "™",
        "rarr": "→", "larr": "←", "bull": "•", "middot": "·", "ensp": " ", "emsp": " ", "thinsp": " ", "zwnj": "", "zwj": "",
        "shy": "", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "bdquo": "„", "euro": "€", "pound": "£",
        "deg": "°", "times": "×", "lpar": "(", "rpar": ")", "sol": "/", "num": "#", "excl": "!", "period": ".", "comma": ",",
        "semi": ";", "equals": "=", "quest": "?", "commat": "@", "lowbar": "_", "hyphen": "‐", "dash": "‐",
    ]

    /// Сущности в текст: `&amp;`, `&#58;`, `&#x3A;` (и без точки с запятой для числовых и пяти старых именованных).
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let u = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        while i < u.count {
            guard u[i] == "&" else { out.append(u[i]); i += 1; continue }
            var j = i + 1
            if j < u.count, u[j] == "#" {
                j += 1
                var radix: UInt32 = 10
                if j < u.count, u[j] == "x" || u[j] == "X" { radix = 16; j += 1 }
                var value: UInt32 = 0
                var digits = 0
                while j < u.count, digits < 8, let d = digit(u[j], radix) { value = value &* radix &+ d; j += 1; digits += 1 }
                if digits > 0 {
                    if j < u.count, u[j] == ";" { j += 1 }
                    if let s = Unicode.Scalar(value), value != 0 { out.append(s) } else { out.append("\u{FFFD}") }
                    i = j
                    continue
                }
            } else {
                let start = j
                while j < u.count, j - start < 10, u[j].isASCII, isAlnum(UInt8(u[j].value)) { j += 1 }
                let name = String(String.UnicodeScalarView(u[start..<j]))
                let hasSemi = j < u.count && u[j] == ";"
                let key = name.lowercased()
                if hasSemi, let v = named[name] ?? named[key] {
                    out.append(contentsOf: v.unicodeScalars); i = j + 1; continue
                }
                if !hasSemi, ["amp", "lt", "gt", "quot", "nbsp"].contains(name), let v = named[name] {
                    out.append(contentsOf: v.unicodeScalars); i = j; continue
                }
            }
            out.append(u[i]); i += 1
        }
        return String(out)
    }

    private static func digit(_ s: Unicode.Scalar, _ radix: UInt32) -> UInt32? {
        let v = s.value
        if v >= 0x30, v <= 0x39 { return v - 0x30 }
        guard radix == 16 else { return nil }
        if v >= 0x41, v <= 0x46 { return v - 0x41 + 10 }
        if v >= 0x61, v <= 0x66 { return v - 0x61 + 10 }
        return nil
    }

    /// Сжимает пробелы, убирает пустые строки подряд и края.
    private static func tidy(_ text: String) -> String {
        var lines = [String]()
        var blank = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{A0}" }).joined(separator: " ")
            if line.isEmpty {
                blank += 1
                if blank == 1, !lines.isEmpty { lines.append("") }
            } else { blank = 0; lines.append(line) }
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}

/// Почта: чтение HTML по кускам — текст, открывающий тег с атрибутами, закрывающий тег, сырое содержимое
/// (`script`, `style` и подобные). Дерево не строится, глубина вложенности не важна; время линейное.
struct HtmlScanner {
    enum Token {
        case text(Range<Int>)
        case start(name: String, attrs: [(String, String)], selfClosing: Bool)
        case end(name: String)
        case raw(name: String, range: Range<Int>)
    }

    /// Содержимое этих тегов браузер не разбирает как разметку — и мы тоже: берём всё до закрывающего тега.
    static let rawTags: Set<String> = ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "plaintext"]

    private let b: [UInt8]
    private var i = 0
    private var pendingRaw: String?

    init(_ bytes: [UInt8]) { b = bytes }

    mutating func next() -> Token? {
        let n = b.count
        if let name = pendingRaw {
            pendingRaw = nil
            let start = i
            if name == "plaintext" { i = n; return .raw(name: name, range: start..<n) }
            let close = Array(("</" + name).utf8)
            var j = i
            var found = n
            while j + close.count <= n {
                if b[j] == UInt8(ascii: "<"), b[j + 1] == UInt8(ascii: "/"), matches(close, at: j) { found = j; break }
                j += 1
            }
            if found == n { i = n } else {
                var k = found
                while k < n, b[k] != UInt8(ascii: ">") { k += 1 }
                i = min(n, k + 1)
            }
            return .raw(name: name, range: start..<found)
        }
        while i < n {
            if b[i] != UInt8(ascii: "<") {
                let start = i
                while i < n, b[i] != UInt8(ascii: "<") { i += 1 }
                return .text(start..<i)
            }
            // b[i] == "<"
            if i + 1 >= n { i = n; return .text((n - 1)..<n) }
            let c = b[i + 1]
            if c == UInt8(ascii: "!") || c == UInt8(ascii: "?") {
                if i + 3 < n, b[i + 2] == UInt8(ascii: "-"), b[i + 3] == UInt8(ascii: "-") {
                    var j = i + 4
                    var end = n
                    while j + 2 < n {
                        if b[j] == UInt8(ascii: "-"), b[j + 1] == UInt8(ascii: "-"), b[j + 2] == UInt8(ascii: ">") { end = j + 3; break }
                        j += 1
                    }
                    i = end
                } else {
                    var j = i + 2
                    while j < n, b[j] != UInt8(ascii: ">") { j += 1 }
                    i = min(n, j + 1)
                }
                continue
            }
            if c == UInt8(ascii: "/"), i + 2 < n, isLetter(b[i + 2]) {
                var j = i + 2
                let start = j
                while j < n, !isSpace(b[j]), b[j] != UInt8(ascii: ">"), b[j] != UInt8(ascii: "/") { j += 1 }
                let name = String(decoding: b[start..<j], as: UTF8.self).lowercased()
                while j < n, b[j] != UInt8(ascii: ">") { j += 1 }
                i = min(n, j + 1)
                return .end(name: name)
            }
            if isLetter(c) {
                guard let tag = startTag(at: i) else { i = n; return nil }    // обрыв внутри тега — остаток не показываем
                i = tag.end
                if HtmlScanner.rawTags.contains(tag.name) { pendingRaw = tag.name }
                return .start(name: tag.name, attrs: tag.attrs, selfClosing: tag.selfClosing)
            }
            // Одинокая «<» — просто текст.
            let start = i
            i += 1
            while i < n, b[i] != UInt8(ascii: "<") { i += 1 }
            return .text(start..<i)
        }
        return nil
    }

    private func matches(_ lowerWord: [UInt8], at: Int) -> Bool {
        for (k, w) in lowerWord.enumerated() {
            let c = b[at + k]
            let low = (c >= 0x41 && c <= 0x5A) ? c | 0x20 : c
            if low != w { return false }
        }
        return true
    }

    @inline(__always) private func isLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
    @inline(__always) private func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C }

    private func startTag(at: Int) -> (name: String, attrs: [(String, String)], selfClosing: Bool, end: Int)? {
        let n = b.count
        var j = at + 1
        let nameStart = j
        while j < n, !isSpace(b[j]), b[j] != UInt8(ascii: ">"), b[j] != UInt8(ascii: "/") { j += 1 }
        let name = String(decoding: b[nameStart..<min(j, nameStart + 64)], as: UTF8.self).lowercased()
        var attrs = [(String, String)]()
        var selfClosing = false
        while true {
            while j < n, isSpace(b[j]) { j += 1 }
            if j >= n { return nil }
            if b[j] == UInt8(ascii: ">") { return (name, attrs, selfClosing, j + 1) }
            if b[j] == UInt8(ascii: "/") { selfClosing = true; j += 1; continue }
            selfClosing = false
            let keyStart = j
            if b[j] == UInt8(ascii: "=") { j += 1 }           // имя, начинающееся со знака равенства
            while j < n, !isSpace(b[j]), b[j] != UInt8(ascii: "="), b[j] != UInt8(ascii: ">"), b[j] != UInt8(ascii: "/") { j += 1 }
            let key = String(decoding: b[keyStart..<min(j, keyStart + 128)], as: UTF8.self).lowercased()
            while j < n, isSpace(b[j]) { j += 1 }
            var value = ""
            if j < n, b[j] == UInt8(ascii: "=") {
                j += 1
                while j < n, isSpace(b[j]) { j += 1 }
                if j >= n { return nil }
                if b[j] == UInt8(ascii: "\"") || b[j] == UInt8(ascii: "'") {
                    let quote = b[j]
                    j += 1
                    let valueStart = j
                    while j < n, b[j] != quote { j += 1 }
                    if j >= n { return nil }
                    value = String(decoding: b[valueStart..<j], as: UTF8.self)
                    j += 1
                } else {
                    let valueStart = j
                    while j < n, !isSpace(b[j]), b[j] != UInt8(ascii: ">") { j += 1 }
                    value = String(decoding: b[valueStart..<j], as: UTF8.self)
                }
            }
            if attrs.count < 256 { attrs.append((key, value)) }
        }
    }
}
