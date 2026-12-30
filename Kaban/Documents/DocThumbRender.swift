// Рисование миниатюр: таблица — первые строки и столбцы настоящих ячеек, текст — начало с его оформлением,
// PDF — первая страница, картинка — она сама, остальные чужие файлы — системный просмотр (тот же, что открывает раздел).
// Всё работает вне главного потока, читает только копии внутри Kaban и никуда не обращается по сети.
import AppKit
import ImageIO
import QuickLookThumbnailing

enum DocThumbRender {
    /// Размер миниатюры в точках (4:3) и плотность: картинка 416×312.
    static let size = CGSize(width: 208, height: 156)
    static let scale: CGFloat = 2
    /// Сколько знаков текста раскладывается: на миниатюре видно меньше.
    static let textCharacters = 3000
    /// Рабочая копия крупнее — миниатюру не строим (на карточке значок): чтение заняло бы секунды и сотни мегабайт.
    static let sourceBytes = 24 << 20

    static func image(_ source: DocThumbSource) async -> DocThumbImage? {
        let cg: CGImage?
        switch source {
        case .none: cg = nil
        case .sheet(let url): cg = small(url) ? (try? DocDisk.decodeBook(Data(contentsOf: url))).flatMap { $0.sheets.first }.flatMap(sheet) : nil
        case .text(let url): cg = small(url) ? text(url) : nil
        case .pdf(let url): cg = pdf(url)
        case .picture(let url):
            if let p = picture(url) { cg = p } else { cg = await system(url) }
        case .system(let url): cg = await system(url)
        }
        return cg.map(DocThumbImage.init)
    }

    private static func small(_ url: URL) -> Bool {
        ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max) <= sourceBytes
    }

    // MARK: Холст

    /// Белый лист нужного размера; `draw` рисует в точках, начало — слева сверху.
    private static func canvas(_ size: CGSize = DocThumbRender.size, _ draw: (CGContext) -> Void) -> CGImage? {
        let w = Int(size.width * scale), h = Int(size.height * scale)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        draw(ctx)
        return ctx.makeImage()
    }

    /// Рисовать текст средствами AppKit в этом холсте. Цвета темы берутся светлые: лист миниатюры всегда белый.
    private static func appKit(_ ctx: CGContext, _ body: () -> Void) {
        let g = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        if let light = NSAppearance(named: .aqua) { light.performAsCurrentDrawingAppearance(body) } else { body() }
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func color(_ hex: String?) -> NSColor? {
        guard let hex, hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    // MARK: Таблица

    /// Левый верхний угол листа, уменьшенный: видно около трёх столбцов и одиннадцати строк.
    static func sheet(_ s: DocSheet) -> CGImage? {
        let zoom: CGFloat = 0.62, rowHeight = DocGridGeometry.rowHeight
        let area = CGSize(width: size.width / zoom, height: size.height / zoom)
        var edges: [CGFloat] = [0]
        while let last = edges.last, last < area.width { edges.append(last + CGFloat(s.widths[edges.count - 1] ?? DocSheetController.defaultWidth)) }
        let columns = edges.count - 1, rows = Int((area.height / rowHeight).rounded(.up))
        let line = NSColor(white: 0.86, alpha: 1), plain = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        let bold = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        return canvas { ctx in
            ctx.scaleBy(x: zoom, y: zoom)
            appKit(ctx) {
                for r in 0..<rows {
                    for c in 0..<columns {
                        guard let cell = s.cells[CellRef(r, c)] else { continue }
                        let box = NSRect(x: edges[c], y: CGFloat(r) * rowHeight, width: edges[c + 1] - edges[c], height: rowHeight)
                        let fill = color(cell.style.fill)
                        if let fill { fill.setFill(); box.fill() }
                        let shown = cell.style.format == .checkbox ? (cell.value == .bool(true) ? "☑" : "☐") : DocShow.text(cell)
                        guard !shown.isEmpty else { continue }
                        var font = cell.style.bold ? bold : plain
                        if cell.style.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                        var ink = color(cell.style.color) ?? .black
                        if cell.style.color == nil, let f = fill?.usingColorSpace(.sRGB), 0.2126 * f.redComponent + 0.7152 * f.greenComponent + 0.0722 * f.blueComponent < 0.35 { ink = .white }
                        if case .error = cell.value { ink = .systemRed }
                        let p = NSMutableParagraphStyle()
                        p.lineBreakMode = .byClipping
                        switch cell.style.align {
                        case .left: p.alignment = .left
                        case .center: p.alignment = .center
                        case .right: p.alignment = .right
                        case .natural:
                            if case .number = cell.value { p.alignment = .right } else if case .bool = cell.value { p.alignment = .center } else { p.alignment = .left }
                        }
                        NSGraphicsContext.saveGraphicsState()
                        box.clip()
                        (String(shown.prefix(80)) as NSString).draw(in: box.insetBy(dx: 5, dy: 3), withAttributes: [.font: font, .foregroundColor: ink, .paragraphStyle: p])
                        NSGraphicsContext.restoreGraphicsState()
                    }
                }
                line.setFill()
                for r in 1...rows { NSRect(x: 0, y: CGFloat(r) * rowHeight - 0.5, width: area.width, height: 1).fill() }
                for c in 1...max(columns, 1) { NSRect(x: edges[min(c, columns)] - 0.5, y: 0, width: 1, height: area.height).fill() }
            }
        }
    }

    // MARK: Текст

    static func text(_ url: URL) -> CGImage? {
        guard let raw = try? Data(contentsOf: url), let body = DocDisk.unwrap(raw) else { return nil }
        // Обёртка с контрольной суммой сошлась — данные целые: системное чтение не бросит исключение.
        let whole = body.isEmpty ? NSAttributedString()
            : (try? NSAttributedString(data: body, options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil))
        guard let whole else { return nil }
        return text(whole)
    }

    /// Начало текста на белом листе с полями.
    static func text(_ whole: NSAttributedString) -> CGImage? {
        let head = whole.length > textCharacters ? whole.attributedSubstring(from: NSRange(location: 0, length: textCharacters)) : whole
        // Строка уже, чем на листе A4: иначе буквы на миниатюре не разобрать. Шрифты, заголовки и списки — как в документе.
        let width: CGFloat = 320, margin: CGFloat = 24
        let zoom = size.width / (width + 2 * margin)
        let storage = NSTextStorage(attributedString: head), layout = NSLayoutManager()
        let box = NSTextContainer(size: NSSize(width: width, height: size.height / zoom))
        box.lineFragmentPadding = 0
        layout.addTextContainer(box)
        storage.addLayoutManager(layout)
        return canvas { ctx in
            ctx.scaleBy(x: zoom, y: zoom)
            appKit(ctx) {
                let glyphs = layout.glyphRange(for: box), at = NSPoint(x: margin, y: margin)
                layout.drawBackground(forGlyphRange: glyphs, at: at)
                layout.drawGlyphs(forGlyphRange: glyphs, at: at)
            }
        }
    }

    // MARK: PDF и картинки

    /// Первая страница целиком. Файл с паролем не открывается — на карточке значок.
    static func pdf(_ url: URL) -> CGImage? {
        guard let doc = CGPDFDocument(url as CFURL), doc.isUnlocked || doc.unlockWithPassword(""), let page = doc.page(at: 1) else { return nil }
        var paper = page.getBoxRect(.cropBox).size
        if page.rotationAngle % 180 != 0 { paper = CGSize(width: paper.height, height: paper.width) }
        guard paper.width > 1, paper.height > 1 else { return nil }
        // Вписываем в высоту миниатюры; очень широкая страница — в двойную ширину.
        let k = min(size.height / paper.height, size.width * 2 / paper.width)
        let fit = CGSize(width: (paper.width * k).rounded(), height: (paper.height * k).rounded())
        return canvas(fit) { ctx in
            // PDF рисуется снизу вверх: возвращаем обычные оси.
            ctx.translateBy(x: 0, y: fit.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: fit), rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
        }
    }

    static func picture(_ url: URL) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: Int(size.width * scale)]
        return CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary)
    }

    /// Системный просмотр: тот же, каким раздел показывает такие файлы. Значок вместо содержимого не берём.
    static func system(_ url: URL) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size.width, height: size.width), scale: scale, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
    }
}
