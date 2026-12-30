// Документ по страницам A4 — для .pdf и печати. Раскладка своя: по одной текстовой полосе на страницу, разрыв страницы
// работает сам. Системная печать получает готовые страницы, поэтому .pdf и бумага совпадают. Цвета — светлой темы.
import AppKit

@MainActor
final class DocPages {
    static let maxPages = 5000
    private let storage: NSTextStorage
    private let layout = NSLayoutManager()
    private(set) var containers: [NSTextContainer] = []
    /// Не всё поместилось в `maxPages`.
    private(set) var isCut = false

    init(_ text: NSAttributedString) {
        storage = NSTextStorage(attributedString: text)
        DocLook.adopt(storage)
        storage.addLayoutManager(layout)
        var done = 0
        repeat {
            let c = NSTextContainer(size: NSSize(width: DocLook.textWidth, height: DocLook.textHeight))
            c.lineFragmentPadding = 0
            layout.addTextContainer(c)
            containers.append(c)
            let r = layout.glyphRange(for: c)
            // Пустая страница среди текста значит, что следующий кусок не влезает ни на какую: дальше будет то же самое.
            if r.length == 0, done > 0 { isCut = NSMaxRange(r) < layout.numberOfGlyphs; break }
            done = max(done, NSMaxRange(r))
            if containers.count >= Self.maxPages { isCut = done < layout.numberOfGlyphs; break }
        } while done < layout.numberOfGlyphs
    }

    /// Нарисовать страницу в перевёрнутых координатах (начало — левый верхний угол листа).
    func draw(_ i: Int, at origin: NSPoint) {
        guard containers.indices.contains(i) else { return }
        let r = layout.glyphRange(for: containers[i]), at = NSPoint(x: origin.x + DocLook.margin, y: origin.y + DocLook.margin)
        (NSAppearance(named: .aqua) ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
            layout.drawBackground(forGlyphRange: r, at: at)
            layout.drawGlyphs(forGlyphRange: r, at: at)
        }
    }

    func pdf() -> Data? {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: DocLook.page)
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        let before = NSGraphicsContext.current
        defer { NSGraphicsContext.current = before }
        for i in containers.indices {
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: DocLook.page.height)
            ctx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            draw(i, at: .zero)
            ctx.restoreGState()
            for (url, r) in links(i) { ctx.setURL(url as CFURL, for: CGRect(x: r.minX, y: DocLook.page.height - r.maxY, width: r.width, height: r.height)) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return data as Data
    }

    private func links(_ i: Int) -> [(URL, NSRect)] {
        let c = containers[i], chars = layout.characterRange(forGlyphRange: layout.glyphRange(for: c), actualGlyphRange: nil)
        var out: [(URL, NSRect)] = []
        guard chars.length > 0 else { return [] }
        storage.enumerateAttribute(.link, in: chars) { v, r, _ in
            guard let url = (v as? URL) ?? (v as? String).flatMap(DocLook.link) else { return }
            let g = layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            layout.enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: c) { rect, _ in
                out.append((url, rect.offsetBy(dx: DocLook.margin, dy: DocLook.margin)))
            }
        }
        return out
    }

    func printOperation(_ base: NSPrintInfo = .shared) -> NSPrintOperation {
        let info = base.copy() as! NSPrintInfo
        info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        let op = NSPrintOperation(view: DocPrintView(self), printInfo: info)
        op.jobTitle = String(localized: "Документ")
        op.printPanel.options.formUnion([.showsPaperSize, .showsPreview])
        return op
    }
}

/// Страницы стопкой: печать берёт из вида по одному листу.
private final class DocPrintView: NSView {
    let pages: DocPages
    init(_ pages: DocPages) {
        self.pages = pages
        super.init(frame: NSRect(x: 0, y: 0, width: DocLook.page.width, height: DocLook.page.height * CGFloat(max(1, pages.containers.count))))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: max(1, pages.containers.count))
        return true
    }
    override func rectForPage(_ page: Int) -> NSRect {
        NSRect(x: 0, y: DocLook.page.height * CGFloat(page - 1), width: DocLook.page.width, height: DocLook.page.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        for i in pages.containers.indices {
            let y = DocLook.page.height * CGFloat(i)
            if NSRect(x: 0, y: y, width: DocLook.page.width, height: DocLook.page.height).insetBy(dx: 0, dy: 1).intersects(dirtyRect) { pages.draw(i, at: NSPoint(x: 0, y: y)) }
        }
    }
}
