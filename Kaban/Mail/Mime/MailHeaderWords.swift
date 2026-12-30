import Foundation

/// Почта: слова заголовков — закодированные слова RFC 2047 (`=?UTF-8?B?…?=`), параметры и имена вложений
/// RFC 2231 (`filename*0*=`), адреса «Имя <адрес>», дата письма.
enum MailHeaderWords {
    // MARK: - Закодированные слова (RFC 2047)

    /// Значение заголовка в текст. Соседние закодированные слова склеиваются (пробел между ними не значим);
    /// если знак разорван между двумя словами одной кодировки, байты сначала сшиваются.
    /// Незакодированные «сырые» русские байты читаются через `MailCharset` (кодировка `fallbackCharset` или угадывается).
    static func decode(_ raw: Data, fallbackCharset: String? = nil) -> String {
        let b = [UInt8](raw.prefix(maxHeaderBytes))
        var out = ""
        var plain = [UInt8]()                       // обычный текст между словами
        var pending: (charset: String, bytes: [UInt8])?   // накопленные байты слов одной кодировки
        var gap = [UInt8]()                         // пробелы после последнего слова

        func flushPending() {
            if let p = pending { out += MailCharset.decode(Data(p.bytes), charset: p.charset) }
            pending = nil
        }
        func flushPlain() {
            if !plain.isEmpty { out += MailCharset.decode(Data(plain), charset: fallbackCharset) }
            plain.removeAll(keepingCapacity: true)
        }

        var i = 0
        let n = b.count
        while i < n {
            if b[i] == UInt8(ascii: "="), i + 1 < n, b[i + 1] == UInt8(ascii: "?"), let w = word(b, at: i) {
                if pending != nil {
                    // Между двумя словами были только пробелы — они не значимы.
                    if pending!.charset == w.charset { pending!.bytes += w.bytes } else {
                        flushPending(); pending = (w.charset, w.bytes)
                    }
                } else {
                    flushPlain()
                    pending = (w.charset, w.bytes)
                }
                gap.removeAll(keepingCapacity: true)
                i = w.end
                continue
            }
            let c = b[i]
            if pending != nil, c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D {
                gap.append(c); i += 1; continue
            }
            if pending != nil { flushPending(); plain += gap; gap.removeAll(keepingCapacity: true) }
            plain.append(c)
            i += 1
        }
        flushPending()
        plain += gap
        flushPlain()
        return out
    }

    /// То же для строки (когда заголовок уже прочитан как текст).
    static func decode(_ text: String) -> String { decode(Data(text.utf8)) }

    private static let maxHeaderBytes = 256 * 1024

    /// Одно слово `=?кодировка?B|Q?текст?=` с позиции `at`; nil — это не слово.
    private static func word(_ b: [UInt8], at: Int) -> (charset: String, bytes: [UInt8], end: Int)? {
        let n = b.count
        let q = UInt8(ascii: "?")
        var i = at + 2
        let csStart = i
        while i < n, b[i] != q, i - csStart <= 60 { if b[i] <= 0x20 { return nil }; i += 1 }
        guard i < n, b[i] == q, i > csStart, i + 2 < n, b[i + 2] == q else { return nil }
        var charset = String(decoding: b[csStart..<i], as: UTF8.self).lowercased()
        if let star = charset.firstIndex(of: "*") { charset = String(charset[..<star]) }
        let kind = b[i + 1] | 0x20
        guard kind == UInt8(ascii: "b") || kind == UInt8(ascii: "q") else { return nil }
        let textStart = i + 3
        var j = textStart
        while j + 1 < n {
            if b[j] == q, b[j + 1] == UInt8(ascii: "=") { break }
            if b[j] == 0x0A || b[j] == 0x0D { return nil }
            if kind == UInt8(ascii: "b"), b[j] == 0x20 { return nil }
            j += 1
        }
        guard j + 1 < n else { return nil }
        let text = Data(b[textStart..<j])
        let bytes = kind == UInt8(ascii: "b") ? MimeDecode.base64(text) : MimeDecode.quotedPrintable(text, underscoreIsSpace: true)
        return (charset, [UInt8](bytes), j + 2)
    }

    // MARK: - Параметры (RFC 2231)

    /// Значение с параметрами: `text/html; charset="utf-8"` → («text/html», [charset: utf-8]).
    /// Имена параметров строчные. Понимает кавычки, `name*=utf-8''%D0…`, продолжения `name*0*=`, `name*1=`,
    /// а также закодированные слова и сырые русские байты в обычном `name="…"`.
    static func parameters(_ raw: Data) -> (value: String, params: [String: String]) {
        let b = [UInt8](raw.prefix(maxHeaderBytes))
        let pieces = split(b, by: UInt8(ascii: ";"), angle: false)
        guard let first = pieces.first else { return ("", [:]) }
        let value = String(decoding: first, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        struct Piece { var index: Int; var encoded: Bool; var bytes: [UInt8] }
        var plain = [String: [UInt8]]()
        var extended = [String: [Piece]]()
        for p in pieces.dropFirst().prefix(64) {
            guard let eq = p.firstIndex(of: UInt8(ascii: "=")) else { continue }
            var name = String(decoding: p[..<eq], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var val = Array(p[(eq + 1)...])
            while let f = val.first, f == 0x20 || f == 0x09 { val.removeFirst() }
            while let l = val.last, l == 0x20 || l == 0x09 || l == 0x0D || l == 0x0A { val.removeLast() }
            val = unquote(val)
            if name.isEmpty { continue }
            guard name.contains("*") else { if plain[name] == nil { plain[name] = val }; continue }
            var encoded = false
            if name.hasSuffix("*") { encoded = true; name.removeLast() }
            var index = 0
            if let star = name.lastIndex(of: "*") {
                index = Int(name[name.index(after: star)...]) ?? 0
                name = String(name[..<star])
            }
            if name.isEmpty { continue }
            extended[name, default: []].append(Piece(index: index, encoded: encoded, bytes: val))
        }

        var params = [String: String]()
        for (name, val) in plain { params[name] = decode(Data(val)) }
        for (name, list) in extended {
            let sorted = list.sorted { $0.index < $1.index }
            var charset: String?
            var bytes = [UInt8]()
            for (k, piece) in sorted.enumerated() {
                var v = piece.bytes
                if piece.encoded {
                    if k == 0 {
                        // кодировка'язык'текст
                        let tick = UInt8(ascii: "'")
                        if let a = v.firstIndex(of: tick), let c = v[(a + 1)...].firstIndex(of: tick) {
                            charset = String(decoding: v[..<a], as: UTF8.self)
                            v = Array(v[(c + 1)...])
                        }
                    }
                    bytes += percentDecode(v)
                } else {
                    bytes += v
                }
            }
            params[name] = MailCharset.decode(Data(bytes), charset: (charset?.isEmpty ?? true) ? nil : charset)
        }
        return (value, params)
    }

    private static func percentDecode(_ v: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(v.count)
        var i = 0
        while i < v.count {
            if v[i] == UInt8(ascii: "%"), i + 2 < v.count, let h = MimeDecode.hex(v[i + 1]), let l = MimeDecode.hex(v[i + 2]) {
                out.append(h << 4 | l); i += 3
            } else { out.append(v[i]); i += 1 }
        }
        return out
    }

    /// Снимает кавычки и обратные косые черты внутри них.
    private static func unquote(_ v: [UInt8]) -> [UInt8] {
        let quote = UInt8(ascii: "\"")
        guard v.count >= 2, v.first == quote else { return v }
        var out = [UInt8]()
        var i = 1
        while i < v.count {
            if v[i] == UInt8(ascii: "\\"), i + 1 < v.count { out.append(v[i + 1]); i += 2; continue }
            if v[i] == quote { break }
            out.append(v[i]); i += 1
        }
        return out
    }

    /// Делит по разделителю вне кавычек (и, если просят, вне угловых и круглых скобок).
    private static func split(_ b: [UInt8], by sep: UInt8, angle: Bool) -> [[UInt8]] {
        var parts = [[UInt8]]()
        var cur = [UInt8]()
        var inQuote = false, inAngle = false
        var paren = 0
        var i = 0
        while i < b.count {
            let c = b[i]
            if inQuote {
                cur.append(c)
                if c == UInt8(ascii: "\\"), i + 1 < b.count { cur.append(b[i + 1]); i += 2; continue }
                if c == UInt8(ascii: "\"") { inQuote = false }
            } else if c == UInt8(ascii: "\"") {
                inQuote = true; cur.append(c)
            } else if angle, c == UInt8(ascii: "<") {
                inAngle = true; cur.append(c)
            } else if angle, c == UInt8(ascii: ">") {
                inAngle = false; cur.append(c)
            } else if angle, c == UInt8(ascii: "(") {
                paren += 1; cur.append(c)
            } else if angle, c == UInt8(ascii: ")") {
                paren = max(0, paren - 1); cur.append(c)
            } else if c == sep, !inAngle, paren == 0 {
                parts.append(cur); cur.removeAll(keepingCapacity: true)
                if parts.count >= maxListItems { break }
            } else {
                cur.append(c)
            }
            i += 1
        }
        parts.append(cur)
        return parts
    }

    private static let maxListItems = 500

    // MARK: - Адреса

    /// Список адресов из `From`, `To`, `Cc`: «Имя <a@b>, "Фамилия, Имя" <c@d>, e@f (Имя)».
    static func addresses(_ raw: Data) -> [MailAddress] {
        var b = [UInt8](raw.prefix(maxHeaderBytes))
        // Группа «undisclosed-recipients:;» — берём то, что между двоеточием и точкой с запятой.
        if let semi = b.lastIndex(of: UInt8(ascii: ";")), let colon = b.firstIndex(of: UInt8(ascii: ":")), colon < semi,
           !b[..<colon].contains(UInt8(ascii: "<")), !b[..<colon].contains(UInt8(ascii: "@")), !b[..<colon].contains(UInt8(ascii: "\"")) {
            b = Array(b[(colon + 1)..<semi])
        }
        var out = [MailAddress]()
        for item in split(b, by: UInt8(ascii: ","), angle: true) {
            if let a = one(item) { out.append(a) }
        }
        return out
    }

    /// Первый адрес из заголовка (для `From`).
    static func address(_ raw: Data) -> MailAddress? { addresses(raw).first }

    /// Для строки.
    static func address(_ text: String) -> MailAddress? { address(Data(text.utf8)) }

    private static func one(_ item: [UInt8]) -> MailAddress? {
        var namePart = item
        var emailPart = [UInt8]()
        if let close = item.lastIndex(of: UInt8(ascii: ">")), let open = item[..<close].lastIndex(of: UInt8(ascii: "<")) {
            emailPart = Array(item[(open + 1)..<close])
            namePart = Array(item[..<open])
        } else {
            // Без угловых скобок: «a@b (Имя)» или просто «a@b».
            if let open = item.firstIndex(of: UInt8(ascii: "(")), let close = item.lastIndex(of: UInt8(ascii: ")")), open < close {
                emailPart = Array(item[..<open])
                namePart = Array(item[(open + 1)..<close])
            } else {
                emailPart = item
                namePart = []
            }
        }
        let email = String(decoding: emailPart, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        var trimmed = namePart
        while let f = trimmed.first, f <= 0x20 { trimmed.removeFirst() }
        while let l = trimmed.last, l <= 0x20 { trimmed.removeLast() }
        var name = decode(Data(unquote(trimmed))).trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("'"), name.hasSuffix("'"), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
        if email.isEmpty, name.isEmpty { return nil }
        if !email.contains("@") {
            // Адреса нет: всё считаем именем (кривой заголовок) — но пустышку не возвращаем.
            let all = name.isEmpty ? email : name
            return all.isEmpty ? nil : MailAddress(name: all, email: "")
        }
        if name == email { name = "" }
        return MailAddress(name: name, email: email)
    }

    // MARK: - Дата

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    /// Дата из заголовка `Date` («Tue, 15 Dec 2026 10:22:33 +0300 (MSK)»); nil — не разобралась.
    static func date(_ text: String) -> Date? {
        var s = String(text.prefix(120))
        if let p = s.firstIndex(of: "(") { s = String(s[..<p]) }
        if let comma = s.firstIndex(of: ",") { s = String(s[s.index(after: comma)...]) }
        let parts = s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\n" }).map(String.init)
        guard parts.count >= 4, let day = Int(parts[0]), let month = months.firstIndex(of: String(parts[1].lowercased().prefix(3))),
              var year = Int(parts[2]) else { return nil }
        if year < 50 { year += 2000 } else if year < 100 { year += 1900 }
        let hms = parts[3].split(separator: ":").map { Int($0) }
        guard hms.count >= 2, let hour = hms[0], let minute = hms[1] else { return nil }
        let second = hms.count > 2 ? (hms[2] ?? 0) : 0
        var offset = 0
        if parts.count > 4 {
            let z = parts[4]
            if (z.hasPrefix("+") || z.hasPrefix("-")), z.count == 5, let v = Int(z.dropFirst()) {
                offset = (v / 100 * 3600 + v % 100 * 60) * (z.hasPrefix("-") ? -1 : 1)
            } else {
                offset = ["est": -5, "edt": -4, "cst": -6, "cdt": -5, "mst": -7, "mdt": -6, "pst": -8, "pdt": -7][z.lowercased()].map { $0 * 3600 } ?? 0
            }
        }
        guard (1...31).contains(day), (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second),
              (1970...9999).contains(year) else { return nil }
        var c = DateComponents()
        c.year = year; c.month = month + 1; c.day = day; c.hour = hour; c.minute = minute; c.second = second
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return cal.date(from: c).map { $0.addingTimeInterval(TimeInterval(-offset)) }
    }
}
