// Дерево XML для чтения .docx и .odt: с пределами, без объявлений типа документа и внешних сущностей. В сеть и на диск
// разбор не ходит.
import Foundation

final class DocXmlTree: NSObject, XMLParserDelegate {
    final class Node {
        let name: String
        /// Имена без приставки; `r:id` хранится как есть — рядом бывает и `w:id`.
        let attributes: [String: String]
        var children: [Node] = []
        /// Текст внутри; порядок с детьми важен только для .odt, там его не читаем.
        var text = ""
        init(_ name: String, _ attributes: [String: String]) { (self.name, self.attributes) = (name, attributes) }
        subscript(_ child: String) -> Node? { children.first { $0.name == child } }
        var val: String? { attributes["val"] }
        func all(_ child: String) -> [Node] { children.filter { $0.name == child } }
        /// Первый потомок с таким именем на любой глубине.
        func find(_ name: String) -> Node? {
            for c in children { if c.name == name { return c }; if let f = c.find(name) { return f } }
            return nil
        }
        /// Включено ли свойство: `<w:b/>` — да, `<w:b w:val="0"/>` — нет.
        var on: Bool { !["0", "false", "off", "none"].contains(val ?? "1") }
    }

    static let maxDepth = 200, maxNodes = 4_000_000
    private var stack: [Node] = []
    private var root: Node?
    private var count = 0
    private var failure: DocFileError?

    static func parse(_ data: Data) throws -> Node {
        // Части .docx бывают только UTF-8 (и изредка UTF-16): в другой кодировке заслон ниже ничего бы не увидел.
        let head = data.prefix(4)
        var bytes = data
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) || head.prefix(2).contains(0) {
            guard let s = String(data: data, encoding: .utf16) else { throw DocFileError.damaged }
            bytes = Data(s.replacingOccurrences(of: #"^\s*<\?xml[^>]*\?>"#, with: "", options: .regularExpression).utf8)
        }
        guard bytes.range(of: Data("<!DOCTYPE".utf8)) == nil, bytes.range(of: Data("<!ENTITY".utf8)) == nil else { throw DocFileError.damaged }
        let h = DocXmlTree(), p = XMLParser(data: bytes)
        p.shouldResolveExternalEntities = false
        p.externalEntityResolvingPolicy = .never
        p.delegate = h
        let ok = p.parse()
        if let f = h.failure { throw f }
        guard ok, let root = h.root else { throw DocFileError.damaged }
        return root
    }

    private static let relations: Set<String> = ["http://schemas.openxmlformats.org/officeDocument/2006/relationships", "http://purl.oclc.org/ooxml/officeDocument/relationships"]
    private var relPrefixes: Set<String> = ["r"]

    private static func bare(_ q: String) -> String { q.firstIndex(of: ":").map { String(q[q.index(after: $0)...]) } ?? q }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        count += 1
        guard stack.count < Self.maxDepth, count <= Self.maxNodes else { failure = .tooBig; parser.abortParsing(); return }
        var a: [String: String] = [:]
        // Связи .docx («r:embed», «r:id») узнаются по пространству имён, а не по букве: автор файла мог назвать его иначе.
        for (k, v) in attributes where k.hasPrefix("xmlns:") && Self.relations.contains(v) { relPrefixes.insert(String(k.dropFirst(6))) }
        for (k, v) in attributes {
            if let c = k.firstIndex(of: ":"), relPrefixes.contains(String(k[..<c])) { a["r:" + k[k.index(after: c)...]] = v } else { a[Self.bare(k)] = v }
        }
        let n = Node(Self.bare(name), a)
        stack.last?.children.append(n)
        if root == nil { root = n }
        stack.append(n)
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { stack.removeLast() }
    func parser(_ parser: XMLParser, foundCharacters s: String) { stack.last?.text += s }
    /// Текст в «<![CDATA[…]]>» — такой же текст: без этого он молча пропадал.
    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        guard let s = String(data: block, encoding: .utf8) else { failure = .damaged; parser.abortParsing(); return }
        stack.last?.text += s
    }
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { failure = .damaged; parser.abortParsing() }
    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { failure = .damaged; parser.abortParsing() }
}
