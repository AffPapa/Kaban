import Foundation

/// Почта: имена папок IMAP в «изменённом UTF-7» (RFC 3501): «Входящие» ↔ `&BBIERQQ+BDQETwRJBDgENQ-`.
enum MailFolderName {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+,".utf8)
    private static let reverse: [Int8] = {
        var t = [Int8](repeating: -1, count: 256)
        for (i, c) in alphabet.enumerated() { t[Int(c)] = Int8(i) }
        return t
    }()

    /// Из вида сервера в обычный текст. Кривой кусок остаётся как написан.
    static func decode(_ name: String) -> String {
        let b = Array(name.utf8.prefix(4096))
        var out = String.UnicodeScalarView()
        var i = 0
        while i < b.count {
            let c = b[i]
            if c != UInt8(ascii: "&") { out.append(Unicode.Scalar(c < 0x80 ? c : UInt8(ascii: "?"))); i += 1; continue }
            guard let end = b[(i + 1)...].firstIndex(of: UInt8(ascii: "-")) else {
                // Нет закрывающего «-»: дальше обычный текст.
                out.append(contentsOf: String(decoding: b[i...], as: UTF8.self).unicodeScalars)
                break
            }
            if end == i + 1 { out.append("&"); i = end + 1; continue }
            if let text = utf16(b[(i + 1)..<end]) {
                out.append(contentsOf: text.unicodeScalars)
            } else {
                out.append(contentsOf: String(decoding: b[i...end], as: UTF8.self).unicodeScalars)
            }
            i = end + 1
        }
        // Имя с уже готовыми русскими буквами (сервер с UTF8=ACCEPT) возвращаем без изменений.
        if name.utf8.contains(where: { $0 >= 0x80 }) { return name }
        return String(out)
    }

    private static func utf16(_ chunk: ArraySlice<UInt8>) -> String? {
        var units = [UInt16]()
        var acc: UInt32 = 0
        var bits = 0
        for c in chunk {
            let v = reverse[Int(c)]
            if v < 0 { return nil }
            acc = (acc << 6) | UInt32(v)
            bits += 6
            if bits >= 16 {
                bits -= 16
                units.append(UInt16((acc >> UInt32(bits)) & 0xFFFF))
                acc &= (1 << UInt32(bits)) - 1
            }
        }
        if units.isEmpty { return nil }
        return String(decoding: units, as: UTF16.self)
    }

    /// Из обычного текста в вид сервера.
    static func encode(_ name: String) -> String {
        var out = [UInt8]()
        var run = [UInt16]()
        func flush() {
            guard !run.isEmpty else { return }
            out.append(UInt8(ascii: "&"))
            var acc: UInt32 = 0
            var bits = 0
            for u in run {
                acc = (acc << 16) | UInt32(u)
                bits += 16
                while bits >= 6 {
                    bits -= 6
                    out.append(alphabet[Int((acc >> UInt32(bits)) & 0x3F)])
                }
                acc &= (1 << UInt32(bits)) - 1
            }
            if bits > 0 { out.append(alphabet[Int((acc << UInt32(6 - bits)) & 0x3F)]) }
            out.append(UInt8(ascii: "-"))
            run.removeAll()
        }
        for s in name.unicodeScalars {
            if s.value >= 0x20, s.value <= 0x7E {
                flush()
                out.append(UInt8(s.value))
                if s == "&" { out.append(UInt8(ascii: "-")) }
            } else {
                run.append(contentsOf: UTF16.encode(s).map { Array($0) } ?? [])
            }
        }
        flush()
        return String(decoding: out, as: UTF8.self)
    }
}
