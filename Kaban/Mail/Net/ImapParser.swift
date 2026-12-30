// Почта: разбор ответов сервера IMAP по байтам. Потоковый: данные приходят кусками любого размера, наружу выходят
// целые ответы. Сети здесь нет. На мусоре не падает и не зависает: строка, которую не разобрать, отдаётся как
// `.unparsed`, а превышение пределов (длина строки, размер литерала, глубина списков) — ошибка `parseFailed`.
import Foundation

/// Значение в ответе сервера.
enum ImapValue: Equatable, Sendable {
    /// Слово без кавычек: `FETCH`, `\Seen`, `BODY[HEADER.FIELDS (FROM TO)]<0>`.
    case atom(String)
    /// Слово из одних цифр.
    case number(UInt64)
    /// Строка в кавычках или литерал `{N}` — байты как пришли (кодировку знает тот, кто читает).
    case string(Data)
    /// Список в скобках, с вложенностью.
    case list([ImapValue])
    /// `NIL`.
    case null

    /// Текст слова или строки (UTF-8, неверные байты заменяются); у списка и `NIL` — `nil`.
    var text: String? {
        switch self {
        case .atom(let s): s
        case .number(let n): String(n)
        case .string(let d): String(decoding: d, as: UTF8.self)
        case .list, .null: nil
        }
    }
    /// Байты строки; у слова — его текст байтами; у списка и `NIL` — `nil`.
    var bytes: Data? {
        if case .string(let d) = self { return d }
        return text.map { Data($0.utf8) }
    }
    var number: UInt64? { if case .number(let n) = self { n } else { nil } }
    var list: [ImapValue]? { if case .list(let l) = self { l } else { nil } }
    /// Слово заглавными буквами — для сравнения имён (`FETCH`, `UID`).
    var word: String? {
        switch self {
        case .atom(let s): s.uppercased()
        case .number(let n): String(n)
        default: nil
        }
    }
}

/// Код в квадратных скобках из ответа-состояния: `[UIDVALIDITY 3857529045]`, `[ALERT]`, `[AUTHENTICATIONFAILED]`.
struct ImapCode: Equatable, Sendable {
    /// Имя заглавными буквами.
    var name: String
    var values: [ImapValue] = []
}

/// Один ответ сервера.
struct ImapResponse: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Непрошеный ответ `* …`.
        case untagged
        /// Ответ на команду с меткой.
        case tagged(String)
        /// Продолжение `+ …`: сервер ждёт следующую часть команды.
        case continuation
        /// Строка не разобралась; её начало — в `text`.
        case unparsed
    }
    enum Status: String, Sendable { case ok = "OK", no = "NO", bad = "BAD", bye = "BYE", preauth = "PREAUTH" }

    var kind: Kind
    /// Состояние (`OK`, `NO`, `BAD`, `BYE`, `PREAUTH`); у ответа с данными — `nil`.
    var status: Status?
    var code: ImapCode?
    /// Слова сервера для человека (у состояния и продолжения).
    var text = ""
    /// Данные ответа по словам: `* 12 FETCH (…)` → `[12, FETCH, (…)]`. У состояния и продолжения пусто.
    var values: [ImapValue] = []

    var isUntagged: Bool { kind == .untagged }
    /// Ответ вида `* <слово> …` (`CAPABILITY`, `LIST`, `SEARCH`): слова после имени; иначе `nil`.
    func data(_ name: String) -> [ImapValue]? {
        guard kind == .untagged, status == nil, values.first?.word == name else { return nil }
        return Array(values.dropFirst())
    }
    /// Ответ вида `* <число> <слово> …` (`EXISTS`, `FETCH`): число и слова после имени; иначе `nil`.
    func numbered(_ name: String) -> (number: UInt64, rest: [ImapValue])? {
        guard kind == .untagged, status == nil, values.count >= 2, let n = values[0].number, values[1].word == name else { return nil }
        return (n, Array(values.dropFirst(2)))
    }
}

/// Потоковый разборщик: `feed` принимает байты, `next` отдаёт очередной целый ответ или `nil`, если данных мало.
struct ImapParser: Sendable {
    struct Limits: Sendable {
        /// Наибольшая длина одного ответа без литералов, байт.
        var line = 512 * 1024
        /// Наибольший размер одного литерала (целое письмо), байт.
        var literal = 64 * 1024 * 1024
        /// Наибольшая вложенность списков.
        var depth = 64
        /// Наибольшая сумма литералов одного ответа, байт: ответ из многих больших литералов не должен съесть память.
        var response = 80 * 1024 * 1024
        /// Сколько ответов без метки принимается на одну команду.
        var responses = 200_000
    }

    let limits: Limits
    private var buffer = Data()
    /// Сколько байт должно набраться, прежде чем пробовать снова (известный размер литерала); 0 — неизвестно.
    private var needed = 0
    /// С какого места искать конец строки, если целой строки ещё не было.
    private var scanned = 0
    private var hasLine = false

    init(limits: Limits = Limits()) { self.limits = limits }

    /// Сколько байт лежит неразобранными.
    var pending: Int { buffer.count }

    mutating func feed(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
    }

    /// Очередной ответ; `nil` — нужно больше данных. Бросает `MailError(.parseFailed)`, когда превышен предел:
    /// после этого соединение нужно закрывать.
    mutating func next() throws -> ImapResponse? {
        guard !buffer.isEmpty, buffer.count >= needed else { return nil }
        if !hasLine {
            // Пока в данных нет ни одного перевода строки, разбирать нечего: не перечитываем начало на каждый байт.
            let from = buffer.startIndex + scanned
            if buffer[from...].firstIndex(of: 0x0A) == nil {
                scanned = buffer.count
                if buffer.count > limits.line { throw MailError(.parseFailed, detail: "response line is too long") }
                return nil
            }
            hasLine = true
        }
        var reader = Reader(bytes: buffer, limits: limits)
        do {
            let response = try reader.response()
            consume(reader.position)
            return response
        } catch Reader.Stop.more(let total) {
            needed = total
            if total == 0 { hasLine = false; scanned = buffer.count }
            return nil
        } catch Reader.Stop.malformed {
            // Строка не по правилам: отдаём её начало как есть и идём со следующей строки.
            let end = buffer.firstIndex(of: 0x0A).map { $0 + 1 - buffer.startIndex } ?? buffer.count
            let head = buffer.prefix(min(end, 200))
            consume(end)
            return ImapResponse(kind: .unparsed, text: String(decoding: head, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private mutating func consume(_ count: Int) {
        buffer = count >= buffer.count ? Data() : Data(buffer.dropFirst(count))
        needed = 0; scanned = 0; hasLine = false
    }

    /// Разобрать слова из готовой строки (без переводов строк и литералов) — для кодов в скобках и тестов.
    static func values(in text: Data, limits: Limits = Limits()) -> [ImapValue]? {
        var reader = Reader(bytes: text, limits: limits, whole: true)
        return try? reader.values(until: nil, depth: 0)
    }
}

/// Чтение одного ответа из начала буфера. Ничего не меняет в буфере: не хватило данных — `Stop.more`.
private struct Reader {
    enum Stop: Error {
        /// Данных мало; число — сколько всего байт нужно (0 — неизвестно, ждать перевода строки).
        case more(Int)
        case malformed
    }

    let bytes: Data
    let limits: ImapParser.Limits
    /// Данные — готовая строка целиком: конец данных считается концом строки, а не «данных мало».
    let whole: Bool
    /// Сколько байт прочитано от начала буфера.
    private(set) var position = 0
    /// Байты литералов в прочитанном: в длину строки не входят.
    private var literalBytes = 0

    init(bytes: Data, limits: ImapParser.Limits, whole: Bool = false) { (self.bytes, self.limits, self.whole) = (bytes, limits, whole) }

    private func peek() throws -> UInt8 {
        guard position < bytes.count else { throw whole ? Stop.malformed : Stop.more(0) }
        return bytes[bytes.startIndex + position]
    }

    /// Конец готовой строки (`whole`) читается как перевод строки.
    private func peekOrEnd() throws -> UInt8 {
        whole && position >= bytes.count ? 0x0A : try peek()
    }

    private mutating func advance() throws {
        position += 1
        if position - literalBytes > limits.line { throw MailError(.parseFailed, detail: "response line is too long") }
    }

    private mutating func skipSpaces() throws {
        while try peek() == 0x20 { try advance() }
    }

    /// Конец строки: `\r\n` или одиночный `\n` (так отвечают неаккуратные серверы).
    private mutating func lineEnd() throws {
        if try peek() == 0x0D { try advance() }
        guard try peek() == 0x0A else { throw Stop.malformed }
        try advance()
    }

    private func isLineEnd(_ b: UInt8) -> Bool { b == 0x0D || b == 0x0A }

    /// Остаток строки как текст (без перевода строки).
    private mutating func restOfLine() throws -> Data {
        let start = position
        while try !isLineEnd(peek()) { try advance() }
        let text = bytes.subdata(in: bytes.startIndex + start ..< bytes.startIndex + position)
        try lineEnd()
        return text
    }

    mutating func response() throws -> ImapResponse {
        let first = try peek()
        if first == 0x2B {   // «+»
            try advance()
            try skipSpaces()
            return ImapResponse(kind: .continuation, text: Self.string(try restOfLine()))
        }
        let kind: ImapResponse.Kind
        if first == 0x2A {   // «*»
            try advance()
            kind = .untagged
        } else {
            let tag = try plainWord()
            guard !tag.isEmpty else { throw Stop.malformed }
            kind = .tagged(tag)
        }
        guard try peek() == 0x20 else { throw Stop.malformed }
        try skipSpaces()
        // Первое слово решает: состояние (дальше свободный текст) или данные (дальше слова, списки, литералы).
        let mark = position
        let word = (try? plainWord()) ?? ""
        if let status = ImapResponse.Status(rawValue: word.uppercased()) {
            return try statusResponse(kind, status)
        }
        guard case .untagged = kind else { throw Stop.malformed }   // ответ с меткой — всегда состояние
        position = mark
        let values = try values(until: nil, depth: 0)
        try lineEnd()
        return ImapResponse(kind: kind, values: values)
    }

    private mutating func statusResponse(_ kind: ImapResponse.Kind, _ status: ImapResponse.Status) throws -> ImapResponse {
        var response = ImapResponse(kind: kind, status: status)
        if try peek() == 0x20 { try skipSpaces() }
        if try peek() == 0x5B {   // «[»
            let start = position
            while true {
                let b = try peek()
                if isLineEnd(b) { break }   // скобка не закрыта: это просто текст
                try advance()
                if b == 0x5D {
                    let inside = bytes.subdata(in: bytes.startIndex + start + 1 ..< bytes.startIndex + position - 1)
                    response.code = Self.code(inside, limits: limits)
                    break
                }
            }
            if response.code == nil { position = start }
            else if try peek() == 0x20 { try skipSpaces() }
        }
        response.text = Self.string(try restOfLine())
        return response
    }

    private static func code(_ inside: Data, limits: ImapParser.Limits) -> ImapCode? {
        guard let values = ImapParser.values(in: inside, limits: limits), let name = values.first?.word else { return nil }
        return ImapCode(name: name, values: Array(values.dropFirst()))
    }

    /// Слово до пробела или конца строки, без особых правил (метка, имя состояния).
    private mutating func plainWord() throws -> String {
        let start = position
        while true {
            let b = try peek()
            if b == 0x20 || isLineEnd(b) { break }
            if b < 0x20 || b == 0x7F { throw Stop.malformed }
            try advance()
        }
        return Self.string(bytes.subdata(in: bytes.startIndex + start ..< bytes.startIndex + position))
    }

    /// Слова подряд до конца строки (`until == nil`) или до закрывающей скобки. Конец строки и скобку не съедает
    /// (скобку съедает тот, кто открыл список).
    mutating func values(until close: UInt8?, depth: Int) throws -> [ImapValue] {
        var out: [ImapValue] = []
        while true {
            let b = try peekOrEnd()
            if b == 0x20 { try advance(); continue }
            if isLineEnd(b) {
                guard close == nil else { throw Stop.malformed }
                return out
            }
            if b == 0x29 {   // «)»
                guard close == 0x29 else { throw Stop.malformed }
                return out
            }
            out.append(try value(depth: depth))
        }
    }

    private mutating func value(depth: Int) throws -> ImapValue {
        switch try peek() {
        case 0x28:   // «(»
            guard depth < limits.depth else { throw MailError(.parseFailed, detail: "lists are nested too deep") }
            try advance()
            let items = try values(until: 0x29, depth: depth + 1)
            try advance()
            return .list(items)
        case 0x22: return .string(try quoted())
        case 0x7B: return .string(try literal())
        case 0x7E:   // «~{N}» — двоичный литерал
            if position + 1 < bytes.count, bytes[bytes.startIndex + position + 1] == 0x7B { try advance(); return .string(try literal()) }
            return try atom()
        default: return try atom()
        }
    }

    private mutating func quoted() throws -> Data {
        try advance()
        var out = Data()
        while true {
            let b = try peek()
            if isLineEnd(b) { throw Stop.malformed }
            try advance()
            if b == 0x22 { return out }
            if b == 0x5C {   // «\» экранирует следующий знак
                let next = try peek()
                if isLineEnd(next) { throw Stop.malformed }
                try advance()
                out.append(next)
            } else {
                out.append(b)
            }
        }
    }

    /// `{N}` или `{N+}`, перевод строки, затем ровно N байт.
    private mutating func literal() throws -> Data {
        try advance()
        var size = 0, digits = 0
        while true {
            let b = try peek()
            if b >= 0x30, b <= 0x39 {
                size = size * 10 + Int(b - 0x30); digits += 1
                if size > limits.literal { throw MailError(.parseFailed, detail: "literal is too large") }
                try advance()
            } else { break }
        }
        guard digits > 0 else { throw Stop.malformed }
        if try peek() == 0x2B { try advance() }
        guard try peek() == 0x7D else { throw Stop.malformed }
        try advance()
        try lineEnd()
        if literalBytes + size > limits.response { throw MailError(.parseFailed, detail: "response is too large") }
        guard position + size <= bytes.count else { throw Stop.more(position + size) }
        let data = bytes.subdata(in: bytes.startIndex + position ..< bytes.startIndex + position + size)
        position += size
        literalBytes += size
        return data
    }

    private mutating func atom() throws -> ImapValue {
        let start = position
        var digitsOnly = true
        while true {
            let b = try peekOrEnd()
            if b == 0x20 || b == 0x28 || b == 0x29 || b == 0x7B || b == 0x22 || isLineEnd(b) { break }
            if b < 0x20 || b == 0x7F { throw Stop.malformed }
            if b == 0x5B {   // «[…]» внутри слова — имя части письма, в нём бывают пробелы и скобки
                digitsOnly = false
                while true {
                    let inner = try peek()
                    if isLineEnd(inner) { throw Stop.malformed }
                    try advance()
                    if inner == 0x5D { break }
                }
                continue
            }
            if b < 0x30 || b > 0x39 { digitsOnly = false }
            try advance()
        }
        guard position > start else { throw Stop.malformed }
        let text = Self.string(bytes.subdata(in: bytes.startIndex + start ..< bytes.startIndex + position))
        if digitsOnly, let n = UInt64(text) { return .number(n) }
        if text.uppercased() == "NIL" { return .null }
        return .atom(text)
    }

    private static func string(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
}
