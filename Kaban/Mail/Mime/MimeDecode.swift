import Foundation

/// Почта: снятие транспортной упаковки с части письма — base64 и quoted-printable.
/// Терпит мусор, переносы и обрыв: всегда возвращает байты, никогда не падает.
enum MimeDecode {
    /// По названию упаковки из `Content-Transfer-Encoding`; незнакомое (7bit, 8bit, binary) — как есть.
    static func decode(_ data: Data, transferEncoding: String?) -> Data {
        switch (transferEncoding ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "base64", "b": return base64(data)
        case "quoted-printable", "q": return quotedPrintable(data)
        default: return data
        }
    }

    private static let base64Table: [Int8] = {
        var t = [Int8](repeating: -1, count: 256)
        let abc = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
        for (i, c) in abc.enumerated() { t[Int(c)] = Int8(i) }
        t[Int(UInt8(ascii: "-"))] = 62   // вариант «для адресов»
        t[Int(UInt8(ascii: "_"))] = 63
        return t
    }()

    /// Base64: всё, что не из алфавита (переносы, пробелы, мусор), пропускается;
    /// знак «=» заканчивает кусок, после него может идти следующий.
    static func base64(_ data: Data) -> Data {
        var out = [UInt8]()
        out.reserveCapacity(data.count / 4 * 3 + 3)
        let table = base64Table
        var acc: UInt32 = 0
        var bits = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for b in raw {
                if b == UInt8(ascii: "=") { acc = 0; bits = 0; continue }
                let v = table[Int(b)]
                if v < 0 { continue }
                acc = (acc << 6) | UInt32(v)
                bits += 6
                if bits >= 8 {
                    bits -= 8
                    out.append(UInt8((acc >> UInt32(bits)) & 0xFF))
                    acc &= (1 << UInt32(bits)) - 1
                }
            }
        }
        return Data(out)
    }

    @inline(__always) static func hex(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: return b - 0x30
        case 0x41...0x46: return b - 0x41 + 10
        case 0x61...0x66: return b - 0x61 + 10
        default: return nil
        }
    }

    /// Quoted-printable: «=XX» — байт, «=» в конце строки — мягкий перенос (строка продолжается).
    /// Кривая последовательность («=ZZ», «=» перед обрывом) остаётся как написана.
    /// `underscoreIsSpace` — правило для заголовков (RFC 2047, вид «Q»).
    static func quotedPrintable(_ data: Data, underscoreIsSpace: Bool = false) -> Data {
        let src = [UInt8](data)
        var out = [UInt8]()
        out.reserveCapacity(src.count)
        var i = 0
        let n = src.count
        while i < n {
            let b = src[i]
            if b == UInt8(ascii: "_"), underscoreIsSpace { out.append(0x20); i += 1; continue }
            if b != UInt8(ascii: "=") { out.append(b); i += 1; continue }
            if i + 2 < n, let h = hex(src[i + 1]), let l = hex(src[i + 2]) {
                out.append(h << 4 | l); i += 3; continue
            }
            // Мягкий перенос: «=», затем, возможно, пробелы и конец строки.
            var j = i + 1
            while j < n, src[j] == 0x20 || src[j] == 0x09 { j += 1 }
            if j >= n { i = n; continue }                      // «=» перед самым концом
            if src[j] == 0x0A { i = j + 1; continue }
            if src[j] == 0x0D {
                i = (j + 1 < n && src[j + 1] == 0x0A) ? j + 2 : j + 1
                continue
            }
            out.append(b); i += 1                               // кривое — оставляем знак
        }
        return Data(out)
    }
}
