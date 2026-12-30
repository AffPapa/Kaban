import CryptoKit
import Foundation

/// Коды двухэтапного входа по времени (TOTP, RFC 6238) своими силами: системный CryptoKit, без сторонних библиотек.
/// Ключ настройки живёт только в памяти и в Связке ключей (`PasswordStore.setOneTimeCode`): в описание значения,
/// в текст ошибок и в журнал он не попадает — см. `description` и `customMirror` ниже.
struct OneTimeCode: Equatable, Sendable {
    enum Algorithm: String, CaseIterable, Sendable {
        case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512"
    }

    /// Ключ настройки — байты (человек видит его записью Base32).
    let key: Data
    var algorithm: Algorithm = .sha1
    /// Сколько цифр в коде: 6–8.
    var digits = 6
    /// Сколько секунд живёт один код.
    var period = 30

    static let digitsRange = 6...8
    static let periodRange = 5...300
    /// Короче ключ настройки не бывает: 8 знаков Base32 — это 5 байт.
    static let minimumTypedLength = 8

    /// Почему введённое не годится. Самого введённого текста в ошибке нет.
    enum Problem: Error, Equatable {
        /// Пусто.
        case empty
        /// Не ключ настройки: в нём бывают только латинские буквы и цифры 2–7.
        case notKey
        /// Строка `otpauth://` без ключа или с испорченным ключом.
        case badLink
        /// Коды по счётчику (`otpauth://hotp`) и перенос из другого приложения (`otpauth-migration://`) не поддерживаются.
        case unsupported
    }

    init?(key: Data, algorithm: Algorithm = .sha1, digits: Int = 6, period: Int = 30) {
        guard !key.isEmpty, Self.digitsRange.contains(digits), Self.periodRange.contains(period) else { return nil }
        self.key = key
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
    }

    // MARK: Разбор ввода

    /// Ключ настройки (Base32, пробелы и дефисы не мешают) или строка `otpauth://totp/…?secret=…`.
    static func parse(_ text: String) -> Result<OneTimeCode, Problem> {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .failure(.empty) }
        let lower = t.lowercased()
        if lower.hasPrefix("otpauth-migration:") { return .failure(.unsupported) }
        if lower.hasPrefix("otpauth:") { return parseLink(t) }
        guard let key = Base32.decode(t), t.filter({ !" -=".contains($0) }).count >= minimumTypedLength,
              let code = OneTimeCode(key: key) else { return .failure(.notKey) }
        return .success(code)
    }

    private static func parseLink(_ link: String) -> Result<OneTimeCode, Problem> {
        // Свой разбор: в имени аккаунта сайты пишут пробелы и «@» без кодирования — `URLComponents` на этом спотыкается.
        let rest = link.dropFirst("otpauth:".count).drop { $0 == "/" }
        let kind = rest.prefix { $0 != "/" && $0 != "?" }.lowercased()
        guard kind == "totp" else { return .failure(kind == "hotp" ? .unsupported : .badLink) }
        guard let mark = rest.firstIndex(of: "?") else { return .failure(.badLink) }
        var fields: [String: String] = [:]
        for pair in rest[rest.index(after: mark)...].split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let value = String(parts[1]).replacingOccurrences(of: "+", with: " ")
            fields[parts[0].lowercased()] = value.removingPercentEncoding ?? value
        }
        guard let secret = fields["secret"], let key = Base32.decode(secret) else { return .failure(.badLink) }
        var algorithm = Algorithm.sha1
        if let a = fields["algorithm"], !a.isEmpty {
            guard let known = Algorithm(rawValue: a.uppercased().replacingOccurrences(of: "-", with: "")) else { return .failure(.unsupported) }
            algorithm = known
        }
        var digits = 6, period = 30
        if let d = fields["digits"], !d.isEmpty { guard let n = Int(d) else { return .failure(.badLink) }; digits = n }
        if let p = fields["period"], !p.isEmpty { guard let n = Int(p) else { return .failure(.badLink) }; period = n }
        guard let code = OneTimeCode(key: key, algorithm: algorithm, digits: digits, period: period) else { return .failure(.unsupported) }
        return .success(code)
    }

    // MARK: Код

    /// Код, действующий в этот момент.
    func code(at date: Date = Date()) -> String {
        let step = UInt64(max(0, date.timeIntervalSince1970)) / UInt64(period)
        let message = withUnsafeBytes(of: step.bigEndian) { Data($0) }
        let symmetric = SymmetricKey(data: key)
        let mac: [UInt8] = switch algorithm {
        case .sha1: Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: symmetric))
        case .sha256: Array(HMAC<SHA256>.authenticationCode(for: message, using: symmetric))
        case .sha512: Array(HMAC<SHA512>.authenticationCode(for: message, using: symmetric))
        }
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let number = (UInt32(mac[offset] & 0x7f) << 24) | (UInt32(mac[offset + 1]) << 16) | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])
        var modulus: UInt32 = 1
        for _ in 0..<digits { modulus *= 10 }
        let text = String(number % modulus)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }

    /// Сколько секунд ещё действует код (от `period` до 1).
    func secondsLeft(at date: Date = Date()) -> Int {
        period - Int(UInt64(max(0, date.timeIntervalSince1970)) % UInt64(period))
    }

    /// Код для глаз: «123 456», «1234 5678».
    static func spaced(_ code: String) -> String {
        guard code.count >= 6 else { return code }
        let head = code.count / 2
        return code.prefix(head) + " " + code.dropFirst(head)
    }

    // MARK: Запись для хранения и переноса

    /// Строка `otpauth://` — в таком виде ключ лежит в Связке ключей и едет в зашифрованном файле профиля.
    /// `issuer` и `account` — подпись для других приложений; на расчёт кода не влияют.
    func link(issuer: String = "", account: String = "") -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        var label = enc(account)
        if !issuer.isEmpty { label = enc(issuer) + (label.isEmpty ? "" : ":" + label) }
        var out = "otpauth://totp/\(label)?secret=\(Base32.encode(key))"
        if !issuer.isEmpty { out += "&issuer=\(enc(issuer))" }
        return out + "&algorithm=\(algorithm.rawValue)&digits=\(digits)&period=\(period)"
    }

    /// Ключ настройки записью Base32 — показать человеку по его просьбе (после Touch ID).
    var typedKey: String { Base32.encode(key) }

    /// Обычные настройки (6 цифр, шаг 30 секунд, SHA-1): другому приложению хватит одного ключа.
    var isStandard: Bool { algorithm == .sha1 && digits == 6 && period == 30 }

    /// Что скопировать, чтобы завести ключ в другом приложении: обычный — сам ключ; с особыми настройками — полная
    /// ссылка `otpauth://` (иначе потеряются длина кода, шаг и способ расчёта, и коды выйдут неверными).
    func portable(issuer: String = "", account: String = "") -> String {
        isStandard ? typedKey : link(issuer: issuer, account: account)
    }
}

/// Ключ настройки не печатается: ни `print`, ни `"\(code)"`, ни `String(describing:)`, ни `dump` его не покажут.
extension OneTimeCode: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "OneTimeCode(\(algorithm.rawValue), \(digits), \(period))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// Base32 (RFC 4648) — так сайты показывают ключ настройки.
enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
    private static let values: [UInt8: UInt8] = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, UInt8($0)) })

    /// Пробелы, дефисы и хвостовые «=» пропускаются, регистр не важен. nil — есть чужие знаки, пусто или ключ обрезан:
    /// «=» посреди ключа, длина, какой у Base32 не бывает (остаток 1, 3 или 6 знаков от восьми), либо ненулевые лишние
    /// биты в конце. Обрезанный ключ иначе молча давал бы неверные коды.
    static func decode(_ text: String) -> Data? {
        var out = Data()
        var buffer: UInt32 = 0, bits = 0, count = 0, padded = false
        for ch in text.uppercased().utf8 {
            if ch == UInt8(ascii: " ") || ch == UInt8(ascii: "-") { continue }
            if ch == UInt8(ascii: "=") { padded = true; continue }
            guard !padded, let v = values[ch] else { return nil }
            count += 1
            buffer = (buffer << 5) | UInt32(v)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> UInt32(bits)) & 0xff))
                buffer &= (1 << UInt32(bits)) - 1
            }
        }
        guard ![1, 3, 6].contains(count % 8), buffer == 0 else { return nil }
        return out.isEmpty ? nil : out
    }

    static func encode(_ data: Data) -> String {
        var out: [UInt8] = []
        var buffer: UInt32 = 0, bits = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[Int((buffer >> UInt32(bits)) & 0x1f)])
                buffer &= (1 << UInt32(bits)) - 1
            }
        }
        if bits > 0 { out.append(alphabet[Int((buffer << UInt32(5 - bits)) & 0x1f)]) }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Запасные коды аккаунта: каждый — одна строка; использованный помечен «✓».
struct BackupCodes: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var code: String
        var used = false
    }

    static let usedMark = "✓"
    var entries: [Entry] = []

    var isEmpty: Bool { entries.isEmpty }
    var left: Int { entries.filter { !$0.used }.count }

    init(entries: [Entry] = []) { self.entries = entries }

    /// Из текста человека или из хранилища: коды разделены переводом строки, запятой, точкой с запятой, табуляцией
    /// или двумя пробелами. Один пробел внутри кода остаётся («1234 5678»). Нумерация «1.» и «2)» убирается, повторы тоже.
    init(text: String) {
        var seen = Set<String>()
        let normalized = text.replacingOccurrences(of: "\t", with: "\n").replacingOccurrences(of: "  ", with: "\n")
        for raw in normalized.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == ";" }) {
            var piece = raw.trimmingCharacters(in: .whitespaces)
            var used = false
            if piece.hasPrefix(Self.usedMark) { used = true; piece = String(piece.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if let r = piece.range(of: #"^\d{1,2}[.)]\s+"#, options: .regularExpression) { piece.removeSubrange(r) }
            guard !piece.isEmpty, seen.insert(piece).inserted else { continue }
            entries.append(Entry(code: piece, used: used))
        }
    }

    /// Текст для хранения и для правки человеком: по коду на строку, использованные — с «✓».
    var text: String { entries.map { ($0.used ? Self.usedMark + " " : "") + $0.code }.joined(separator: "\n") }

    mutating func setUsed(_ code: String, _ used: Bool) {
        if let i = entries.firstIndex(where: { $0.code == code }) { entries[i].used = used }
    }
}

/// Запасные коды тоже не печатаются.
extension BackupCodes: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "BackupCodes(\(entries.count))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
