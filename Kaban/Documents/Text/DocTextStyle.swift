// Вид текстового документа: лист, шрифты, стили абзацев и уровень заголовка. Уровень — свойство абзаца, а не размер
// шрифта: он пишется в `tighteningFactorForTruncation` (действует только на обрезанные строки, у нас таких нет) числами
// 5.05, 5.10, 5.15 … — это единственное лишнее поле абзаца, которое система сохраняет в RTF и RTFD без потерь.
// «Название» (крупная строка по центру, как стиль Title в Word) — то же поле с числом 5.50: уровнем заголовка оно не считается.
import AppKit

extension NSAttributedString.Key {
    /// Знаки «номер или точка» в начале пункта списка: их ставит программа, а не человек.
    static let docMarker = NSAttributedString.Key("kaban.doc.marker")
}

/// Стиль абзаца в панели над текстом.
enum DocParagraphStyle: Int, CaseIterable, Hashable {
    case normal = 0, title = 10, heading1 = 1, heading2 = 2, heading3 = 3
    var title: String {
        switch self {
        case .normal: String(localized: "Обычный")
        case .title: String(localized: "Название (стиль абзаца)", defaultValue: "Название")   // по-английски «Title», а не «Name»
        case .heading1: String(localized: "Заголовок 1")
        case .heading2: String(localized: "Заголовок 2")
        case .heading3: String(localized: "Заголовок 3")
        }
    }
}

@MainActor
enum DocLook {
    /// Лист A4 с полями 2 см, в точках. Та же ширина строки — на экране, в .pdf, на печати и в .docx.
    static let page = NSSize(width: 595, height: 842)
    static let margin: CGFloat = 57
    static var textWidth: CGFloat { page.width - 2 * margin }
    static var textHeight: CGFloat { page.height - 2 * margin }
    /// Шрифт, который есть и на Mac, и в Windows, с русскими буквами.
    static let family = "Arial"
    static let size: CGFloat = 12
    /// Знаков в документе: длиннее — раскладка держала бы окно слишком долго.
    static let maxCharacters = 4_000_000

    static func font(_ size: CGFloat = DocLook.size, bold: Bool = false, italic: Bool = false, family: String = DocLook.family) -> NSFont {
        let key = "\(family)|\(size)|\(bold)|\(italic)"
        if let f = cache[key] { return f }
        var traits: NSFontTraitMask = []
        if bold { traits.insert(.boldFontMask) }
        if italic { traits.insert(.italicFontMask) }
        let f = NSFontManager.shared.font(withFamily: family, traits: traits, weight: bold ? 9 : 5, size: size)
            ?? NSFontManager.shared.font(withFamily: Self.family, traits: traits, weight: bold ? 9 : 5, size: size)
            ?? (bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size))
        if cache.count > 500 { cache = [:] }
        cache[key] = f
        return f
    }
    private static var cache: [String: NSFont] = [:]

    /// Фон вокруг листа: чуть темнее листа в обеих темах.
    /// Лист и его кромка. В тёмной теме лист заметно светлее стола, как в Pages (U9); в светлой — обычный белый.
    static let paper = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.17, alpha: 1) : .textBackgroundColor }
    static let paperEdge = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.30, alpha: 1) : .separatorColor }
    static let desk = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.08, alpha: 1) : NSColor(white: 0.945, alpha: 1) }

    static func headingSize(_ level: Int) -> CGFloat { level <= 1 ? 20 : level == 2 ? 16 : 14 }
    static let titleSize: CGFloat = 26
    /// Отступ первой строки и шаг отступа абзаца: полдюйма, как у Word.
    static let indentStep: CGFloat = 36
    static let maxIndent: CGFloat = 288
    /// Размеры шрифта в списке панели и пределы для любого размера.
    static let sizes: [CGFloat] = [8, 9, 10, 11, 12, 14, 16, 18, 20, 24, 26, 28, 36, 48, 72]
    static let sizeLimits: ClosedRange<CGFloat> = 6...96
    /// Шрифты в списке панели: есть и на Mac, и (большей частью) в Windows. Показываются те, что стоят на этом Mac.
    static let families: [String] = {
        let have = Set(NSFontManager.shared.availableFontFamilies)
        return ["Arial", "Helvetica Neue", "Times New Roman", "Georgia", "Verdana", "Tahoma", "Trebuchet MS", "Palatino", "Courier New", "Menlo"].filter(have.contains)
    }()

    /// Абзац стиля «Название».
    static func titleParagraph() -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.05
        p.paragraphSpacing = 12
        p.alignment = .center
        markTitle(p)
        return p
    }
    static func markTitle(_ p: NSMutableParagraphStyle) { p.tighteningFactorForTruncation = 5.5; p.headerLevel = 0 }
    static func isTitle(_ p: NSParagraphStyle?) -> Bool { p.map { abs($0.tighteningFactorForTruncation - 5.5) < 0.02 } ?? false }
    /// Стиль абзаца для списка в панели; nil — заголовок глубже третьего уровня (в списке его нет).
    static func style(of p: NSParagraphStyle?) -> DocParagraphStyle? { isTitle(p) ? .title : DocParagraphStyle(rawValue: level(p)) }

    static func paragraph(level: Int = 0) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = level == 0 ? 1.15 : 1.05
        p.paragraphSpacing = 6
        p.paragraphSpacingBefore = level == 0 ? 0 : level == 1 ? 14 : 10
        setLevel(level, p)
        return p
    }

    static func base(level: Int = 0) -> [NSAttributedString.Key: Any] {
        [.font: font(level == 0 ? size : headingSize(level), bold: level > 0), .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph(level: level)]
    }

    // MARK: Уровень заголовка

    /// 0 — обычный абзац, 1…9 — уровень заголовка.
    static func level(_ p: NSParagraphStyle?) -> Int {
        guard let t = p?.tighteningFactorForTruncation, t > 5.02 else { return 0 }
        let n = Int(((t - 5) * 20).rounded())
        return (1...9).contains(n) ? n : 0
    }

    static func setLevel(_ n: Int, _ p: NSMutableParagraphStyle) {
        p.tighteningFactorForTruncation = n > 0 ? 5 + Float(min(n, 9)) / 20 : 0
        p.headerLevel = n
    }

    /// Адрес, который может стоять в ссылке документа. Остальное (`file:`, `smb:`, `javascript:`) — просто текст.
    static func link(_ raw: String) -> URL? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased() else { return nil }
        if scheme == "mailto" { return t.count > 7 ? u : nil }
        return NoteLinks.url(t)
    }

    static func hex(_ c: NSColor) -> String? {
        guard c != .textColor, let s = c.usingColorSpace(.sRGB) else { return nil }
        func b(_ v: CGFloat) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }
        return String(format: "%02X%02X%02X", b(s.redComponent), b(s.greenComponent), b(s.blueComponent))
    }

    static func color(hex: String) -> NSColor? { DocGridPaint.color(hex) }

    // MARK: Приведение чужого текста в порядок

    /// Текст из файла или хранилища → такой, с каким работает редактор: у всего есть шрифт и цвет, номера списков на
    /// месте и помечены, картинки по ширине листа, опасных ссылок нет. Правкой не считается.
    static func adopt(_ s: NSMutableAttributedString) {
        let all = NSRange(location: 0, length: s.length)
        guard all.length > 0 else { return }
        s.beginEditing()
        s.enumerateAttribute(.font, in: all) { v, r, _ in if v == nil { s.addAttribute(.font, value: font(), range: r) } }
        s.enumerateAttribute(.foregroundColor, in: all) { v, r, _ in if v == nil { s.addAttribute(.foregroundColor, value: NSColor.textColor, range: r) } }
        s.enumerateAttribute(.link, in: all) { v, r, _ in
            guard let v else { return }
            if link((v as? URL)?.absoluteString ?? (v as? String) ?? "") == nil { s.removeAttribute(.link, range: r) }
        }
        DocImages.adopt(s)
        DocTable.adopt(s)
        DocLists.tidy(s, in: all)
        s.endEditing()
    }
}

// MARK: - Картинки

/// Картинка в тексте. Размер на листе живёт в имени вложенного файла («фото~320x200.png»): размер самой вкладки
/// система в RTFD не сохраняет.
@MainActor
enum DocImages {
    static let types = ["png": "public.png", "jpg": "public.jpeg", "jpeg": "public.jpeg", "gif": "com.compuserve.gif",
                        "tiff": "public.tiff", "tif": "public.tiff", "bmp": "com.microsoft.bmp", "heic": "public.heic"]
    static let maxBytes = 50 << 20
    static let maxPixels = 100_000_000

    /// Байты картинки с диска. Файл больше предела не читается вовсе (пустые байты — отказ «до 50 МБ»): иначе
    /// огромный файл сначала целиком занял бы память. nil — файл не читается.
    static func load(_ url: URL) -> Data? {
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > maxBytes { return Data() }
        return try? Data(contentsOf: url)
    }

    struct Info { var type: String; var pixels: NSSize; var points: NSSize }

    /// Заголовок картинки без разворачивания: вид, точки. Чужой вид, битая или огромная — nil.
    static func info(_ data: Data) -> Info? {
        guard data.count <= maxBytes, let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(src) as String?, types.values.contains(type),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w >= 1, h >= 1, w * h <= Double(maxPixels) else { return nil }
        let dpi = (p[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let k = dpi > 20 && dpi < 1200 ? 72 / dpi : 1
        return Info(type: type, pixels: NSSize(width: w, height: h), points: NSSize(width: w * k, height: h * k))
    }

    static func fit(_ s: NSSize) -> NSSize {
        let k = min(1, DocLook.textWidth / max(1, s.width), (DocLook.textHeight - 40) / max(1, s.height))
        return NSSize(width: max(1, (s.width * k).rounded()), height: max(1, (s.height * k).rounded()))
    }

    static func attachment(_ data: Data, name: String = "", size: NSSize? = nil) -> NSTextAttachment? {
        guard let info = info(data) else { return nil }
        let size = fit(size.flatMap { $0.width >= 1 && $0.height >= 1 ? $0 : nil } ?? info.points)
        let ext = types.first { $0.value == info.type && $0.key.count == 3 }?.key ?? (info.type == "public.heic" ? "heic" : "png")
        let bare = String((name as NSString).deletingPathExtension.replacingOccurrences(of: #"~\d+x\d+$"#, with: "", options: .regularExpression)
            .filter { $0.isLetter || $0.isNumber || " -_".contains($0) }.prefix(60))
        let file = FileWrapper(regularFileWithContents: data)
        file.preferredFilename = "\(bare.isEmpty ? "image" : bare)~\(Int(size.width))x\(Int(size.height)).\(ext)"
        let a = NSTextAttachment(fileWrapper: file)
        a.attachmentCell = DocImageCell(data: data, size: size)
        a.bounds = NSRect(origin: .zero, size: size)
        return a
    }

    /// Байты вложения. Вложенная папка или ссылка — не файл: спросить у неё байты значит получить исключение,
    /// которое Swift не ловит.
    static func data(_ a: NSTextAttachment) -> Data? {
        guard let w = a.fileWrapper else { return a.contents }
        return w.isRegularFile ? w.regularFileContents : nil
    }

    /// Какую часть картинки скрыла обрезка: доли ширины и высоты от каждого края.
    struct Crop: Equatable { var left = 0.0, top = 0.0, right = 0.0, bottom = 0.0 }

    /// Картинка без скрытых обрезкой краёв. nil — обрезать не вышло: такую картинку не показываем вовсе, а не целиком.
    static func cropped(_ data: Data, _ c: Crop) -> Data? {
        guard let info = info(data), c.left + c.right < 1, c.top + c.bottom < 1,
              let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        // Поворот из сведений снимка применяется до обрезки: Word режет картинку такой, какой её видно.
        let side = max(info.pixels.width, info.pixels.height)
        let turn = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, turn) else { return nil }
        let w = Double(image.width), h = Double(image.height)
        let rect = CGRect(x: (c.left * w).rounded(), y: (c.top * h).rounded(), width: ((1 - c.left - c.right) * w).rounded(), height: ((1 - c.top - c.bottom) * h).rounded())
        guard rect.width >= 1, rect.height >= 1, let cut = image.cropping(to: rect) else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, cut, nil)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }
    static func size(_ a: NSTextAttachment) -> NSSize? { (a.attachmentCell as? DocImageCell)?.size ?? sizeInName(a.fileWrapper?.preferredFilename ?? "") }

    private static func sizeInName(_ name: String) -> NSSize? {
        guard let r = name.range(of: #"~\d+x\d+\."#, options: .regularExpression) else { return nil }
        let p = name[r].dropFirst().dropLast().split(separator: "x").compactMap { Double($0) }
        return p.count == 2 ? NSSize(width: p[0], height: p[1]) : nil
    }

    /// Вложения из хранилища получают свой вид и размер; вложение, которое картинкой не является, остаётся значком.
    static func adopt(_ s: NSMutableAttributedString) {
        s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, r, _ in
            guard let a = v as? NSTextAttachment, !(a.attachmentCell is DocImageCell), let d = data(a),
                  let fresh = attachment(d, name: a.fileWrapper?.preferredFilename ?? "", size: sizeInName(a.fileWrapper?.preferredFilename ?? "")) else { return }
            s.addAttribute(.attachment, value: fresh, range: r)
        }
    }
}

/// Рисует вложенную картинку в заданном размере; сама картинка разворачивается, только когда её пора показать.
final class DocImageCell: NSTextAttachmentCell {
    private let data: Data
    let size: NSSize
    private lazy var picture = NSImage(data: data)

    init(data: Data, size: NSSize) {
        (self.data, self.size) = (data, size)
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError() }
    override nonisolated func cellSize() -> NSSize { MainActor.assumeIsolated { size } }
    override nonisolated func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -2) }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        picture?.draw(in: cellFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int) { draw(withFrame: cellFrame, in: controlView) }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?, characterIndex charIndex: Int, layoutManager: NSLayoutManager) { draw(withFrame: cellFrame, in: controlView) }
}

extension NSAttributedString {
    /// Строка без копирования: `string` у хранилища текста отдаёт копию всего документа.
    var ns: NSString { (self as? NSMutableAttributedString)?.mutableString ?? string as NSString }
}
