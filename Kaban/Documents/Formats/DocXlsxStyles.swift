import Foundation

/// `xl/theme/theme1.xml`: двенадцать цветов темы. Порядок в файле — чёрный, белый; номера в стилях — наоборот.
final class DocXlsxTheme: DocXml.Handler {
    private var colors: [String: String] = [:]
    private var slot: String?
    private static let order = ["lt1", "dk1", "lt2", "dk2", "accent1", "accent2", "accent3", "accent4", "accent5", "accent6", "hlink", "folHlink"]
    private static let standard = ["FFFFFF", "000000", "E7E6E6", "44546A", "4472C4", "ED7D31", "A5A5A5", "FFC000", "5B9BD5", "70AD47", "0563C1", "954F72"]

    override func open(_ name: String, _ a: DocXml.Attributes) {
        if Self.order.contains(name) { slot = colors[name] == nil ? name : nil; return }
        guard let slot, colors[slot] == nil else { return }
        if name == "srgbClr" { colors[slot] = a["val"] } else if name == "sysClr" { colors[slot] = a["lastClr"] }
    }
    override func close(_ name: String) { if name == slot { slot = nil } }

    func color(_ i: Int) -> String? {
        guard Self.order.indices.contains(i) else { return nil }
        return colors[Self.order[i]].flatMap(DocColor.hex) ?? Self.standard[i]
    }
}

enum DocColor {
    /// «RRGGBB» из «#rrggbb», «FFRRGGBB» или «RRGGBB»; прочее — nil.
    static func hex(_ s: String) -> String? {
        var t = Substring(s)
        if t.hasPrefix("#") { t = t.dropFirst() }
        if t.utf8.count == 8 { t = t.dropFirst(2) }
        guard t.utf8.count == 6, t.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return t.uppercased()
    }

    /// Осветлить (`tint` больше нуля) или затемнить цвет, как это делает Excel: меняется только светлота.
    static func tint(_ hex: String, _ tint: Double) -> String {
        // «NaN» и бесконечность из чужого файла дошли бы до `Int(…)` и уронили программу.
        guard tint != 0, tint.isFinite, let v = UInt32(hex, radix: 16) else { return hex }
        let tint = min(max(tint, -1), 1)
        let r = Double(v >> 16 & 255) / 255, g = Double(v >> 8 & 255) / 255, b = Double(v & 255) / 255
        let hi = max(r, g, b), lo = min(r, g, b), l = (hi + lo) / 2
        let l2 = min(max(tint < 0 ? l * (1 + tint) : l * (1 - tint) + tint, 0), 1)
        var s = 0.0, h = 0.0
        if hi > lo {
            s = (hi - lo) / (l > 0.5 ? 2 - hi - lo : hi + lo)
            h = hi == r ? (g - b) / (hi - lo) + (g < b ? 6 : 0) : hi == g ? (b - r) / (hi - lo) + 2 : (r - g) / (hi - lo) + 4
        }
        let q = l2 < 0.5 ? l2 * (1 + s) : l2 + s - l2 * s, p = 2 * l2 - q
        func part(_ x: Double) -> Int {
            let t = x < 0 ? x + 6 : x >= 6 ? x - 6 : x
            let c = t < 1 ? p + (q - p) * t : t < 3 ? q : t < 4 ? p + (q - p) * (4 - t) : p
            return Int((min(max(c, 0), 1) * 255).rounded())
        }
        let n = part(h + 2) << 16 | part(h) << 8 | part(h - 2)
        let text = String(n, radix: 16, uppercase: true)
        return String(repeating: "0", count: 6 - text.count) + text
    }

    /// Чёрный текст без заливки и белая заливка — это «обычные цвета»: иначе в тёмной теме чёрное по чёрному.
    static func settle(_ s: inout DocCellStyle) {
        if s.fill == "FFFFFF" { s.fill = nil }
        if s.fill == nil, s.color == "000000" { s.color = nil }
    }

    static let indexed = ["000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF",
                          "000000", "FFFFFF", "FF0000", "00FF00", "0000FF", "FFFF00", "FF00FF", "00FFFF",
                          "800000", "008000", "000080", "808000", "800080", "008080", "C0C0C0", "808080",
                          "9999FF", "993366", "FFFFCC", "CCFFFF", "660066", "FF8080", "0066CC", "CCCCFF",
                          "000080", "FF00FF", "FFFF00", "00FFFF", "800080", "800000", "008080", "0000FF",
                          "00CCFF", "CCFFFF", "CCFFCC", "FFFF99", "99CCFF", "FF99CC", "CC99FF", "FFCC99",
                          "3366FF", "33CCCC", "99CC00", "FFCC00", "FF9900", "FF6600", "666699", "969696",
                          "003366", "339966", "003300", "333300", "993300", "993366", "333399", "333333"]
}

/// `xl/styles.xml` → вид ячейки по её номеру стиля.
final class DocXlsxStyles: DocXml.Handler {
    struct Look {
        var style = DocCellStyle.plain
        /// Дата с днём: только такие сдвигаются при отсчёте от 1904 года (время суток — нет).
        var isDay = false
        var hasBorder = false
        var hasFont = false
        /// Свой числовой вид длиннее, чем допускает сам Excel: не взят, значение показано обычным видом.
        var lostFormat = false
    }
    private(set) var looks: [Look] = []
    /// Предел Excel для записи числового вида. Длинная запись легла бы в рабочую копию у каждой ячейки заново.
    static let maxFormatCode = 255
    private var longFormats: Set<Int> = []

    private struct Font { var bold = false, italic = false, color: String?, size = "", name = "", extra = false }
    private let theme: DocXlsxTheme
    private var section = ""
    private var formats: [Int: String] = [:]
    private var fonts: [Font] = []
    private var fills: [String?] = []
    private var borders: [Bool] = []
    private var solid = false

    init(theme: DocXlsxTheme) { self.theme = theme }

    func look(_ i: Int) -> Look { looks.indices.contains(i) ? looks[i] : Look() }

    override func open(_ name: String, _ a: DocXml.Attributes) {
        switch (section, name) {
        case (_, "numFmts"), (_, "fonts"), (_, "fills"), (_, "borders"), (_, "cellXfs"), (_, "cellStyleXfs"), (_, "dxfs"), (_, "extLst"):
            if section.isEmpty { section = name }
        case ("numFmts", "numFmt"):
            guard let id = a.int("numFmtId"), let code = a["formatCode"] else { return }
            if code.utf16.count <= Self.maxFormatCode { formats[id] = code } else { longFormats.insert(id) }
        case ("fonts", "font"): fonts.append(Font())
        case ("fonts", _):
            guard let k = fonts.indices.last else { return }
            switch name {
            case "b": fonts[k].bold = a.flag("val", missing: true)
            case "i": fonts[k].italic = a.flag("val", missing: true)
            case "color": fonts[k].color = color(a)
            case "sz": fonts[k].size = a["val"] ?? ""
            case "name": fonts[k].name = a["val"] ?? ""
            case "u": fonts[k].extra = fonts[k].extra || a["val"] != "none"
            case "strike": fonts[k].extra = fonts[k].extra || a.flag("val", missing: true)
            default: break
            }
        case ("fills", "fill"): fills.append(nil); solid = false
        case ("fills", "patternFill"): solid = a["patternType"] == "solid"
        case ("fills", "fgColor"): if solid, let k = fills.indices.last { fills[k] = color(a) }
        case ("borders", "border"): borders.append(false)
        case ("borders", _):
            if let k = borders.indices.last, let s = a["style"], s != "none" { borders[k] = true }
        case ("cellXfs", "xf"): looks.append(look(a))
        case ("cellXfs", "alignment"):
            guard let k = looks.indices.last else { return }
            switch a["horizontal"] {
            case "left": looks[k].style.align = .left
            case "center", "centerContinuous": looks[k].style.align = .center
            case "right": looks[k].style.align = .right
            default: break
            }
        default: break
        }
    }

    override func close(_ name: String) { if name == section { section = "" } }

    private func look(_ a: DocXml.Attributes) -> Look {
        var l = Look()
        let id = a.int("numFmtId") ?? 0
        let code = formats[id] ?? DocNumberFormat.builtin(id) ?? "General"
        l.lostFormat = formats[id] == nil && longFormats.contains(id)
        let kind = DocNumberFormat.kind(code)
        l.style.format = kind.format; l.style.decimals = kind.decimals; l.style.currency = kind.currency
        if DocNumberFormat.standard(l.style) != code { l.style.pattern = code }
        l.isDay = kind.format == .date || (kind.format == .dateTime && !DocNumberFormat.isTimeOnly(code))
        if let k = a.int("fontId"), fonts.indices.contains(k) {
            let f = fonts[k]
            l.style.bold = f.bold; l.style.italic = f.italic; l.style.color = f.color
            l.hasFont = f.extra || f.size != fonts[0].size || f.name != fonts[0].name
        }
        if let k = a.int("fillId"), fills.indices.contains(k) { l.style.fill = fills[k] }
        if let k = a.int("borderId"), borders.indices.contains(k) { l.hasBorder = borders[k] }
        DocColor.settle(&l.style)
        return l
    }

    private func color(_ a: DocXml.Attributes) -> String? {
        let raw = a["tint"].flatMap(Double.init) ?? 0
        let tint = raw.isFinite ? min(max(raw, -1), 1) : 0
        if let s = a["rgb"].flatMap(DocColor.hex) { return DocColor.tint(s, tint) }
        if let t = a.int("theme") {
            // Основной цвет текста темы — это «обычный», а не чёрный.
            if t == 1, tint == 0 { return nil }
            return theme.color(t).map { DocColor.tint($0, tint) }
        }
        if let i = a.int("indexed"), DocColor.indexed.indices.contains(i) { return DocColor.tint(DocColor.indexed[i], tint) }
        return nil
    }
}
