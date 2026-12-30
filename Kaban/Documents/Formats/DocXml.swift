import Foundation

/// Разбор частей .xlsx и .ods. Свой, а не системный: быстрее в разы на больших листах и сам по себе безопасен —
/// объявление типа документа (`<!DOCTYPE`, а с ним и любые сущности) отвергается, внешнего не грузит ничего.
/// Имена отдаются без приставки пространства имён; исключение — `calcext:…` (иначе спорит с `office:value-type`).
enum DocXml {
    struct Attributes {
        fileprivate(set) var items: [(name: String, value: String)] = []
        subscript(_ name: String) -> String? {
            for i in items where i.name == name { return i.value }
            return nil
        }
        func int(_ name: String) -> Int? { self[name].flatMap { Int($0) } }
        /// «1» и «true»; атрибута нет — `missing`.
        func flag(_ name: String, missing: Bool = false) -> Bool {
            guard let v = self[name] else { return missing }
            return v == "1" || v == "true" || v == "on"
        }
    }

    class Handler {
        /// Нужен ли сейчас текст: чужой текст не превращается в строки зря.
        var wantsText = false
        func open(_ name: String, _ a: Attributes) throws {}
        func close(_ name: String) throws {}
        func text(_ s: String) throws {}
    }

    static func parse(_ data: Data, _ handler: Handler) throws {
        let d = try utf8(data)
        try d.withUnsafeBytes { raw in
            var p = Parser(raw.bindMemory(to: UInt8.self))
            try p.run(handler)
        }
    }

    private static func utf8(_ d: Data) throws -> Data {
        guard d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) else { return d }
        guard let s = String(data: d, encoding: .utf16) else { throw DocFileError.damaged }
        return Data(s.utf8)
    }

    private struct Parser {
        let b: UnsafeBufferPointer<UInt8>
        var i = 0
        var stack: [String] = []
        var attributes = Attributes()
        static let maxDepth = 200

        init(_ b: UnsafeBufferPointer<UInt8>) { self.b = b }

        mutating func run(_ h: Handler) throws {
            let n = b.count
            if n >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { i = 3 }
            var elements = 0
            while i < n {
                if b[i] != 60 {
                    let start = i
                    while i < n, b[i] != 60 { i += 1 }
                    if h.wantsText, !stack.isEmpty { try h.text(try decode(start, i, attribute: false)) }
                    continue
                }
                guard i + 1 < n else { throw DocFileError.damaged }
                switch b[i + 1] {
                case 63: // <?…?>
                    i = try find([63, 62], from: i + 2) + 2
                case 33: // <!-- -->, <![CDATA[ ]]>; всё прочее, и <!DOCTYPE первым делом, — отказ
                    if starts([45, 45], at: i + 2) {
                        i = try find([45, 45, 62], from: i + 4) + 3
                    } else if starts(Array("[CDATA[".utf8), at: i + 2) {
                        let start = i + 9
                        let end = try find([93, 93, 62], from: start)
                        if h.wantsText { try h.text(String(decoding: b[start..<end], as: UTF8.self)) }
                        i = end + 3
                    } else {
                        throw DocFileError.damaged
                    }
                case 47: // </имя>
                    i += 2
                    let name = try self.name()
                    skipSpace()
                    guard i < n, b[i] == 62, stack.popLast() == name else { throw DocFileError.damaged }
                    i += 1
                    try h.close(name)
                default:
                    i += 1
                    let name = try self.name()
                    let closed = try readAttributes()
                    elements += 1
                    if elements & 0xFFF == 0, Task.isCancelled { throw CancellationError() }
                    try h.open(name, attributes)
                    if closed {
                        try h.close(name)
                    } else {
                        guard stack.count < Self.maxDepth else { throw DocFileError.damaged }
                        stack.append(name)
                    }
                }
            }
            guard stack.isEmpty, elements > 0 else { throw DocFileError.damaged }
        }

        private func starts(_ s: [UInt8], at o: Int) -> Bool {
            guard o + s.count <= b.count else { return false }
            for k in 0..<s.count where b[o + k] != s[k] { return false }
            return true
        }

        private func find(_ s: [UInt8], from: Int) throws -> Int {
            var k = from
            while k + s.count <= b.count {
                if b[k] == s[0], starts(s, at: k) { return k }
                k += 1
            }
            throw DocFileError.damaged
        }

        private static func isSpace(_ c: UInt8) -> Bool { c == 32 || c == 10 || c == 13 || c == 9 }
        private mutating func skipSpace() { while i < b.count, Self.isSpace(b[i]) { i += 1 } }

        private mutating func name() throws -> String {
            let start = i
            var local = i
            while i < b.count {
                let c = b[i]
                if c == 58 { local = i + 1 } else if Self.isSpace(c) || c == 61 || c == 62 || c == 47 { break }
                i += 1
            }
            guard i > local else { throw DocFileError.damaged }
            if local - start == 8, starts(Array("calcext:".utf8), at: start) { local = start }
            if local - start == 6, starts(Array("xmlns:".utf8), at: start) { return "xmlns" }
            return String(decoding: b[local..<i], as: UTF8.self)
        }

        /// Возвращает true, если элемент закрыт тут же (`<a/>`).
        private mutating func readAttributes() throws -> Bool {
            attributes.items.removeAll(keepingCapacity: true)
            while true {
                skipSpace()
                guard i < b.count else { throw DocFileError.damaged }
                if b[i] == 62 { i += 1; return false }
                if b[i] == 47 {
                    guard i + 1 < b.count, b[i + 1] == 62 else { throw DocFileError.damaged }
                    i += 2
                    return true
                }
                let key = try name()
                skipSpace()
                guard i < b.count, b[i] == 61 else { throw DocFileError.damaged }
                i += 1
                skipSpace()
                guard i < b.count, b[i] == 34 || b[i] == 39 else { throw DocFileError.damaged }
                let quote = b[i]
                i += 1
                let start = i
                while i < b.count, b[i] != quote { i += 1 }
                guard i < b.count else { throw DocFileError.damaged }
                if key != "xmlns" { attributes.items.append((key, try decode(start, i, attribute: true))) }
                i += 1
            }
        }

        /// Пять встроенных обозначений и номера знаков; любое другое имя сущности — отказ.
        private func decode(_ from: Int, _ to: Int, attribute: Bool) throws -> String {
            var plain = true
            for k in from..<to where b[k] == 38 || b[k] == 13 || (attribute && (b[k] == 10 || b[k] == 9)) { plain = false; break }
            if plain { return String(decoding: b[from..<to], as: UTF8.self) }
            var out: [UInt8] = []
            out.reserveCapacity(to - from)
            var k = from
            while k < to {
                let c = b[k]
                if c == 13 {
                    out.append(attribute ? 32 : 10)
                    k += k + 1 < to && b[k + 1] == 10 ? 2 : 1
                } else if attribute, c == 10 || c == 9 {
                    out.append(32); k += 1
                } else if c == 38 {
                    var end = k + 1
                    while end < to, b[end] != 59, end - k < 12 { end += 1 }
                    guard end < to, b[end] == 59 else { throw DocFileError.damaged }
                    let e = String(decoding: b[(k + 1)..<end], as: UTF8.self)
                    switch e {
                    case "amp": out.append(38)
                    case "lt": out.append(60)
                    case "gt": out.append(62)
                    case "quot": out.append(34)
                    case "apos": out.append(39)
                    default:
                        guard e.hasPrefix("#") else { throw DocFileError.damaged }
                        let hex = e.hasPrefix("#x") || e.hasPrefix("#X")
                        guard let code = UInt32(e.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), code > 0,
                              let scalar = Unicode.Scalar(code) else { throw DocFileError.damaged }
                        out.append(contentsOf: Array(String(Character(scalar)).utf8))
                    }
                    k = end + 1
                } else {
                    out.append(c); k += 1
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    /// Текст для записи внутрь элемента или атрибута. Знаков, запрещённых в XML, здесь быть уже не должно.
    static func escape(_ s: String) -> String {
        guard s.utf8.contains(where: { $0 == 38 || $0 == 60 || $0 == 62 || $0 == 34 }) else { return s }
        return s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
