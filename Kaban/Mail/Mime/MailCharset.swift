import Foundation

/// Почта: перевод байтов письма в текст по названию кодировки — windows-1251, KOI8-R, UTF-8, ISO-8859-1/5
/// и всё, что знает система. Защита от неверно заявленной кодировки: если заявленная даёт кашу,
/// а байты похожи на другую русскую кодировку или на UTF-8, читаем по ней.
enum MailCharset {
    /// Главный вход. Никогда не падает и не возвращает «не получилось»: в худшем случае — знаки «�».
    static func decode(_ data: Data, charset: String?) -> String {
        if data.isEmpty { return "" }
        let bytes = [UInt8](data)
        let declared = kind(of: charset)
        if case .wide(let enc) = declared {
            // UTF-16, японские, китайские и прочие многобайтные: верим названию.
            if let s = String(data: data, encoding: enc) { return s }
            return guess(bytes) ?? lossyUTF8(bytes)
        }
        let scan = scanUTF8(bytes)
        if scan.high == 0 { return String(decoding: bytes, as: UTF8.self) }   // чистая латиница
        if scan.bad == 0 { return String(decoding: bytes, as: UTF8.self) }    // честный UTF-8, что бы ни заявили
        // Почти UTF-8 (обрыв посреди знака, один битый байт) — тоже UTF-8.
        if scan.good >= 3, scan.good >= scan.bad * 4 { return lossyUTF8(bytes) }

        let sample = Array(bytes.prefix(sampleSize))
        switch declared {
        case .single(let table):
            if table.cyrillic {
                // Заявлена русская однобайтная. Меняем только при явном перевесе другой.
                let own = score(sample, table)
                if let best = bestCyrillic(sample), best.table.name != table.name, best.score > own * 1.6 + 4 {
                    return best.table.decode(bytes)
                }
                return table.decode(bytes)
            }
            // Заявлена западная (latin-1), а байты идут сплошными русскими словами.
            if looksLikeRuns(sample), let best = bestCyrillic(sample), best.score > 0 { return best.table.decode(bytes) }
            return table.decode(bytes)
        case .system(let enc):
            if let s = String(data: data, encoding: enc) { return s }
            return guess(bytes) ?? Table.latin1.decode(bytes)
        case .utf8, .unknown, .wide:
            return guess(bytes) ?? Table.latin1.decode(bytes)
        }
    }

    /// Нормальное название кодировки для показа и сверки («cp1251» → «windows-1251»). Незнакомое — как пришло, строчными.
    static func canonicalName(_ charset: String?) -> String? {
        guard let c = clean(charset), !c.isEmpty else { return nil }
        switch kind(of: charset) {
        case .utf8: return "utf-8"
        case .single(let t): return t.name
        default: return c
        }
    }

    /// Строгая проверка «это правильный UTF-8».
    static func isValidUTF8(_ data: Data) -> Bool { scanUTF8([UInt8](data)).bad == 0 }

    // MARK: - Внутреннее

    private static let sampleSize = 64 * 1024

    private enum Kind {
        case utf8
        case single(Table)
        case wide(String.Encoding)
        case system(String.Encoding)
        case unknown
    }

    private static func clean(_ charset: String?) -> String? {
        guard var c = charset?.lowercased() else { return nil }
        c = c.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'"))
        if let star = c.firstIndex(of: "*") { c = String(c[..<star]) }    // «utf-8*ru»
        return String(c.prefix(40))
    }

    private static func kind(of charset: String?) -> Kind {
        guard let c = clean(charset), !c.isEmpty else { return .unknown }
        switch c {
        case "utf-8", "utf8", "unicode-1-1-utf-8", "us-ascii", "ascii", "ansi_x3.4-1968", "x-unknown", "unknown-8bit", "default":
            return .utf8
        case "windows-1251", "cp1251", "win-1251", "win1251", "x-cp1251", "cp-1251", "1251", "windows1251":
            return .single(.cp1251)
        case "koi8-r", "koi8r", "koi8", "koi-8", "koi8-ru", "cskoi8r":
            return .single(.koi8r)
        case "koi8-u", "koi8u":
            return .single(.koi8u)
        case "iso-8859-5", "iso8859-5", "iso_8859-5", "cyrillic":
            return .single(.iso5)
        case "cp866", "ibm866", "866", "dos-866":
            return .single(.cp866)
        case "iso-8859-1", "iso8859-1", "iso_8859-1", "latin1", "latin-1", "l1", "windows-1252", "cp1252", "win-1252":
            return .single(.latin1)
        default: break
        }
        let cf = CFStringConvertIANACharSetNameToEncoding(c as CFString)
        if cf == kCFStringEncodingInvalidId { return .unknown }
        let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        let wide = c.hasPrefix("utf-16") || c.hasPrefix("utf-32") || c.hasPrefix("ucs") || c.hasPrefix("iso-2022")
            || c.hasPrefix("shift") || c.hasPrefix("euc") || c.hasPrefix("gb") || c.hasPrefix("big5") || c == "utf-7"
        return wide ? .wide(enc) : .system(enc)
    }

    /// Однобайтная таблица: 256 знаков, взятых у системы по одному байту (неизвестный байт — «�»).
    private struct Table: Sendable {
        let name: String
        let cyrillic: Bool
        let scalars: [Unicode.Scalar]

        init(name: String, cyrillic: Bool, encoding: String.Encoding) {
            self.name = name
            self.cyrillic = cyrillic
            var t = [Unicode.Scalar]()
            t.reserveCapacity(256)
            for b in 0..<256 {
                if b < 0x80 { t.append(Unicode.Scalar(UInt8(b))); continue }
                let s = String(data: Data([UInt8(b)]), encoding: encoding)
                t.append(s?.unicodeScalars.first ?? "\u{FFFD}")
            }
            scalars = t
        }

        func decode(_ bytes: [UInt8]) -> String {
            var view = String.UnicodeScalarView()
            view.reserveCapacity(bytes.count)
            for b in bytes { view.append(scalars[Int(b)]) }
            return String(view)
        }

        private static func cf(_ e: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
        }

        static let cp1251 = Table(name: "windows-1251", cyrillic: true, encoding: .windowsCP1251)
        static let koi8r = Table(name: "koi8-r", cyrillic: true, encoding: cf(.KOI8_R))
        static let koi8u = Table(name: "koi8-u", cyrillic: true, encoding: cf(.KOI8_U))
        static let iso5 = Table(name: "iso-8859-5", cyrillic: true, encoding: cf(.isoLatinCyrillic))
        static let cp866 = Table(name: "cp866", cyrillic: true, encoding: cf(.dosRussian))
        static let latin1 = Table(name: "windows-1252", cyrillic: false, encoding: .windowsCP1252)
    }

    private static func lossyUTF8(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }

    /// Считает правильные многобайтные знаки UTF-8, битые байты и все байты старше 0x7F.
    private static func scanUTF8(_ b: [UInt8]) -> (good: Int, bad: Int, high: Int) {
        var good = 0, bad = 0, high = 0
        var i = 0
        let n = b.count
        while i < n {
            let c = b[i]
            if c < 0x80 { i += 1; continue }
            high += 1
            var need = 0
            var lowest: UInt32 = 0
            var cp: UInt32 = 0
            switch c {
            case 0xC2...0xDF: need = 1; lowest = 0x80; cp = UInt32(c & 0x1F)
            case 0xE0...0xEF: need = 2; lowest = 0x800; cp = UInt32(c & 0x0F)
            case 0xF0...0xF4: need = 3; lowest = 0x10000; cp = UInt32(c & 0x07)
            default: bad += 1; i += 1; continue
            }
            if i + need >= n { bad += 1; i += 1; continue }
            var ok = true
            for k in 1...need {
                let x = b[i + k]
                if x & 0xC0 != 0x80 { ok = false; break }
                cp = cp << 6 | UInt32(x & 0x3F)
            }
            if ok, cp >= lowest, cp <= 0x10FFFF, !(0xD800...0xDFFF).contains(cp) {
                good += 1; high += need; i += need + 1
            } else {
                bad += 1; i += 1
            }
        }
        return (good, bad, high)
    }

    /// Байты старше 0x7F идут подряд (слова), а не одиночками среди латиницы (как «café»).
    private static func looksLikeRuns(_ b: [UInt8], atLeast: Int = 4) -> Bool {
        var high = 0, paired = 0
        for i in b.indices where b[i] >= 0x80 {
            high += 1
            if (i > 0 && b[i - 1] >= 0x80) || (i + 1 < b.count && b[i + 1] >= 0x80) { paired += 1 }
        }
        return high >= atLeast && paired * 10 >= high * 8
    }

    /// Вес буквы: частые в русском — плюс, редкие — минус.
    private static let letterWeight: [Unicode.Scalar: Double] = {
        var w = [Unicode.Scalar: Double]()
        for s in "оеаинтсрвл".unicodeScalars { w[s] = 2 }
        for s in "кмдпуяыьгзбчй".unicodeScalars { w[s] = 0.7 }
        for s in "хжшюцщэфъё".unicodeScalars { w[s] = -0.6 }
        return w
    }()

    private static func score(_ bytes: [UInt8], _ table: Table) -> Double {
        var total = 0.0
        var prevLower = false
        for b in bytes {
            if b < 0x80 { prevLower = false; continue }
            let s = table.scalars[Int(b)]
            let v = s.value
            let isUpper = (0x410...0x42F).contains(v) || v == 0x401
            let isLower = (0x430...0x44F).contains(v) || v == 0x451
            if isLower {
                total += (letterWeight[s] ?? 0) + 0.3
                prevLower = true
            } else if isUpper {
                let low = Unicode.Scalar(v == 0x401 ? 0x451 : v + 0x20) ?? s
                total += (letterWeight[low] ?? 0)
                if prevLower { total -= 3 }           // «пРИВЕТ» — признак чужой таблицы
                prevLower = false
            } else {
                // «№», кавычки-ёлочки, тире — обычные знаки; рамки, греческие и прочее — нет.
                let fine = v == 0x2116 || v == 0xAB || v == 0xBB || v == 0x2014 || v == 0x2013 || v == 0xA0
                    || v == 0x201C || v == 0x201D || v == 0x201E || v == 0x2026 || v == 0xA9
                if !fine { total -= 2 }
                prevLower = false
            }
        }
        return total
    }

    private static func bestCyrillic(_ bytes: [UInt8]) -> (table: Table, score: Double)? {
        var best: (Table, Double)?
        for t in [Table.cp1251, .koi8r, .iso5, .cp866] {
            let s = score(bytes, t)
            if best == nil || s > best!.1 { best = (t, s) }
        }
        return best.map { (table: $0.0, score: $0.1) }
    }

    /// Кодировка не названа или названа неверно: русская однобайтная, если похоже; иначе «не знаю».
    private static func guess(_ bytes: [UInt8]) -> String? {
        let sample = Array(bytes.prefix(sampleSize))
        guard looksLikeRuns(sample, atLeast: 2), let best = bestCyrillic(sample), best.score > 0 else { return nil }
        return best.table.decode(bytes)
    }
}
