import AppKit

/// Сетка листа целиком: заголовки столбцов и строк, закреплённые строки и прокручиваемая часть. Рисует только видимое.
///
/// Устройство: прокручивается одна часть (`body`), остальные стоят на месте и сдвигают своё начало координат вслед за ней,
/// поэтому рисование и щелчки во всех частях считаются одинаково — в координатах листа.
@MainActor
final class DocGridView: NSView {
    let controller: DocSheetController
    let scroll = NSScrollView()
    let body: DocGridPane
    let frozen: DocGridPane
    let columnHeader: DocGridHeader
    let rowHeader: DocGridHeader
    let frozenHeader: DocGridHeader
    private let corner: DocGridCorner
    /// Заплатка на стык двух полос прокрутки: система красит его светлым и в тёмной теме (U9).
    private let patch = DocGridPatch()
    private(set) var geometry = DocGridGeometry()
    private var editor: DocCellEditor?
    /// Куда тянут уголок заполнения.
    private(set) var fillPreview: DocRange?

    init(_ controller: DocSheetController) {
        self.controller = controller
        body = DocGridPane(controller, isFrozen: false)
        frozen = DocGridPane(controller, isFrozen: true)
        columnHeader = DocGridHeader(controller, .columns)
        rowHeader = DocGridHeader(controller, .rows)
        frozenHeader = DocGridHeader(controller, .frozenRows)
        corner = DocGridCorner(controller)
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        clipsToBounds = true
        scroll.documentView = body
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.postsBoundsChangedNotifications = true
        for v in [scroll, frozen, rowHeader, frozenHeader, columnHeader, corner, patch] as [NSView] { addSubview(v) }
        for p in [body, frozen] { p.grid = self }
        for h in [columnHeader, rowHeader, frozenHeader] { h.grid = self }
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        controller.view = self
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    // MARK: Раскладка

    private var headerWidth: CGFloat { max(44, CGFloat(String(geometry.rows).count) * 8 + 16) + (marks ? DocRowMark.width : 0) }
    /// На листе есть связанные строки: слева от номеров — место под точки.
    private(set) var marks = false

    func reload(toTop: Bool = false) {
        rebuild()
        if toTop { scroll.contentView.scroll(to: .zero); scroll.reflectScrolledClipView(scroll.contentView) }
        redraw()
    }
    private func rebuild() {
        let e = controller.extent, linked = !controller.sheet.profiles.isEmpty
        if linked != marks { marks = linked; place() }
        // Закреплено больше, чем влезает в окно, — остальное прокручивается, иначе до таблицы не добраться.
        let fits = max(1, Int(bounds.height * 0.6 / DocGridGeometry.rowHeight))
        let frozen = min(controller.sheet.frozenRows, fits)
        var shown = controller.shownRows
        // Закреплённые строки, которые не влезли и прокручиваются, фильтр не скрывает.
        if let s = shown, frozen < controller.sheet.frozenRows { shown = Array(frozen..<controller.sheet.frozenRows) + s }
        let new = DocGridGeometry(widths: controller.sheet.widths, rows: e.rows, columns: e.columns, frozen: frozen, shown: shown, tail: controller.shownTail)
        if new != geometry { geometry = new; body.setFrameSize(NSSize(width: new.width, height: max(new.bodyHeight, 1))); place() }
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); rebuild(); place() }
    override func layout() { super.layout(); place() }

    private func place() {
        let hw = headerWidth, hh = DocGridGeometry.headerHeight, fh = CGFloat(geometry.frozen) * DocGridGeometry.rowHeight
        let w = max(bounds.width - hw, 0), h = max(bounds.height - hh - fh, 0)
        corner.frame = NSRect(x: 0, y: 0, width: hw, height: hh)
        columnHeader.frame = NSRect(x: hw, y: 0, width: w, height: hh)
        frozenHeader.frame = NSRect(x: 0, y: hh, width: hw, height: fh)
        frozen.frame = NSRect(x: hw, y: hh, width: w, height: fh)
        rowHeader.frame = NSRect(x: 0, y: hh + fh, width: hw, height: h)
        scroll.frame = NSRect(x: hw, y: hh + fh, width: w, height: h)
        frozen.isHidden = fh == 0
        frozenHeader.isHidden = fh == 0
        patchCorner()
        scrolled()
    }
    private func patchCorner() {
        guard scroll.scrollerStyle == .legacy, let v = scroll.verticalScroller, let h = scroll.horizontalScroller, !v.isHidden, !h.isHidden else { patch.isHidden = true; return }
        patch.isHidden = false
        patch.frame = NSRect(x: scroll.frame.maxX - v.frame.width, y: scroll.frame.maxY - h.frame.height, width: v.frame.width, height: h.frame.height)
    }
    @objc private func scrolled() {
        let o = scroll.contentView.bounds.origin
        func set(_ v: NSView, _ p: NSPoint) { if v.bounds.origin != p { v.setBoundsOrigin(p); v.needsDisplay = true } }
        set(columnHeader, NSPoint(x: o.x, y: 0))
        set(frozen, NSPoint(x: o.x, y: 0))
        set(rowHeader, NSPoint(x: 0, y: o.y))
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); DocGridPaint.forget(); redraw() }

    func redraw() { for v in [body, frozen, columnHeader, rowHeader, frozenHeader] as [NSView] { v.needsDisplay = true } }

    func pane(for r: CellRef) -> DocGridPane { r.row < geometry.frozen ? frozen : body }
    func rect(_ r: CellRef) -> NSRect { geometry.rect(DocRange(r), first: pane(for: r).first) }

    func selectionChanged(reveal: CellRef?) {
        rebuild()
        if let r = reveal { show(r) }
        redraw()
        body.announce()
    }
    /// Прокрутить так, чтобы ячейка была видна целиком.
    func show(_ r: CellRef) {
        let clip = scroll.contentView.bounds
        var o = clip.origin
        let x0 = geometry.x(r.column), x1 = geometry.x(r.column + 1)
        if x0 < o.x || x1 - x0 > clip.width { o.x = x0 } else if x1 > o.x + clip.width { o.x = x1 - clip.width }
        if r.row >= geometry.frozen {
            let h = DocGridGeometry.rowHeight, y = geometry.y(r.row, first: geometry.frozen)
            if y < o.y { o.y = y } else if y + h > o.y + clip.height { o.y = y + h - clip.height }
        }
        guard o != clip.origin else { return }
        scroll.contentView.scroll(to: o)
        scroll.reflectScrolledClipView(scroll.contentView)
        scrolled()
    }
    /// Сколько строк помещается — для Page Up и Page Down.
    var page: Int { max(1, Int(scroll.contentView.bounds.height / DocGridGeometry.rowHeight) - 1) }

    func takeFocus() { window?.makeFirstResponder(body) }

    /// Ячейка под точкой окна; за краем — ближайшая видимая, чтобы протяжка шла дальше.
    func cell(atWindow p: NSPoint) -> CellRef {
        let inFrozen = geometry.frozen > 0 && frozen.convert(p, from: nil).y < CGFloat(geometry.frozen) * DocGridGeometry.rowHeight
        let q = body.convert(p, from: nil)
        let line = inFrozen ? Int(max(0, frozen.convert(p, from: nil).y) / DocGridGeometry.rowHeight)
            : geometry.frozen + Int(max(0, q.y) / DocGridGeometry.rowHeight)
        return CellRef(min(geometry.row(line: min(line, max(geometry.lines - 1, 0))), geometry.rows - 1), geometry.column(at: q.x))
    }

    /// Мышь ушла за край во время протяжки: подвинуть лист. `true` — подвинули.
    func scrollToward(_ p: NSPoint, vertical: Bool = true, horizontal: Bool = true) -> Bool {
        let clip = scroll.contentView, q = clip.convert(p, from: nil), b = clip.bounds
        func step(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { v < lo ? max(v - lo, -60) : v > hi ? min(v - hi, 60) : 0 }
        // Пока курсор в закреплённых строках, вверх не гоним: иначе до них не дотянуться.
        let dy = vertical ? step(q.y, b.minY, b.maxY) : 0, dx = horizontal ? step(q.x, b.minX, b.maxX) : 0
        var o = b.origin
        o.x = min(max(o.x + dx, 0), max(geometry.width - b.width, 0))
        o.y = min(max(o.y + dy, 0), max(geometry.bodyHeight - b.height, 0))
        guard o != b.origin else { return false }
        clip.scroll(to: o)
        scroll.reflectScrolledClipView(clip)
        scrolled()
        return true
    }

    // MARK: Черта новой ширины

    private let ruler = DocGridRuler()
    /// Пока тянут край столбца — вертикальная черта на новом месте; `nil` — убрать.
    func showResize(at x: CGFloat?) {
        guard let x else { ruler.removeFromSuperview(); return }
        if ruler.superview == nil { addSubview(ruler) }
        ruler.frame = NSRect(x: scroll.frame.minX + x - scroll.contentView.bounds.minX - 1, y: 0, width: 1, height: bounds.height)
    }

    // MARK: Уголок заполнения

    /// Место уголка в координатах части листа, где он нарисован.
    func handle(in pane: DocGridPane) -> NSRect? {
        let s = controller.selection
        guard s.mode == .cells, controller.editText == nil else { return nil }
        let r = s.range, last = CellRef(r.bottom, r.right)
        guard self.pane(for: last) === pane, r.right < geometry.columns, r.bottom < geometry.rows else { return nil }
        let b = geometry.rect(DocRange(last), first: pane.first)
        return NSRect(x: b.maxX - 4, y: b.maxY - 4, width: 7, height: 7)
    }
    func previewFill(to c: CellRef?) {
        let r = controller.selection.range
        guard let c, !r.contains(c) else { fillPreview = nil; redraw(); return }
        let dy = c.row > r.bottom ? c.row - r.bottom : c.row < r.top ? r.top - c.row : 0
        let dx = c.column > r.right ? c.column - r.right : c.column < r.left ? r.left - c.column : 0
        var to = r
        if dy >= dx { if c.row > r.bottom { to.bottom = c.row } else { to.top = c.row } }
        else if c.column > r.right { to.right = c.column } else { to.left = c.column }
        fillPreview = to
        redraw()
    }
    func endFill() {
        guard let to = fillPreview else { return }
        fillPreview = nil
        controller.fill(from: controller.selection.range, to: to)
        redraw()
    }

    // MARK: Правка в ячейке

    func showEditor() {
        let ref = controller.editRef
        show(ref)
        let e = DocCellEditor(controller, cell: controller[ref])
        editor = e
        pane(for: ref).addSubview(e)
        e.string = controller.editText ?? ""
        e.setSelectedRange(NSRange(location: (e.string as NSString).length, length: 0))
        editTextChanged()
        window?.makeFirstResponder(e)
        redraw()
    }
    func hideEditor() {
        guard let e = editor else { redraw(); return }
        editor = nil
        let had = window?.firstResponder === e
        e.removeFromSuperview()
        if had { takeFocus() }
        redraw()
    }
    var cellEditor: NSTextView? { editor }

    /// Поле растёт вправо вместе с текстом.
    func editTextChanged() {
        guard let e = editor, let text = controller.editText else { redraw(); return }
        if e.string != text { e.string = text }
        let box = rect(controller.editRef), pane = pane(for: controller.editRef)
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let need = (lines.map { DocGridPaint.width(String($0), bold: controller[controller.editRef].style.bold) }.max() ?? 0) + 18
        let right = max(pane.visibleRect.maxX, box.maxX)
        let width = min(max(box.width - 1, need), max(right - box.minX, box.width - 1))
        e.frame = NSRect(x: box.minX, y: box.minY, width: width, height: max(box.height - 1, CGFloat(lines.count) * 16 + 5))
    }
    /// Вписать адрес ячейки в набираемую формулу (щелчок по листу во время правки).
    func insertAddress(_ s: String, replacing old: NSRange?) -> NSRange? {
        guard let text = controller.editText else { return nil }
        let n = text as NSString
        let at = old ?? NSRange(location: n.length, length: 0)
        guard NSMaxRange(at) <= n.length else { return nil }
        controller.editChanged(n.replacingCharacters(in: at, with: s))
        editor?.setSelectedRange(NSRange(location: at.location + (s as NSString).length, length: 0))
        return NSRange(location: at.location, length: (s as NSString).length)
    }
}

/// Черта, показывающая будущий край столбца.
final class DocGridRuler: NSView {
    override func draw(_ dirty: NSRect) { NSColor.controlAccentColor.setFill(); bounds.fill() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Поле правки поверх ячейки. Своя отмена, чтобы ⌘Z во время набора не трогал таблицу.
final class DocCellEditor: NSTextView, NSTextViewDelegate {
    private let controller: DocSheetController
    private let ownUndo = UndoManager()

    init(_ c: DocSheetController, cell: DocCell) {
        controller = c
        let box = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        let layout = NSLayoutManager(), text = NSTextStorage()
        text.addLayoutManager(layout)
        layout.addTextContainer(box)
        super.init(frame: .zero, textContainer: box)
        retained = text
        box.lineFragmentPadding = 4
        box.widthTracksTextView = false
        textContainerInset = NSSize(width: 1, height: 3)
        font = DocGridPaint.font(bold: cell.style.bold, italic: cell.style.italic)
        textColor = .labelColor
        backgroundColor = .textBackgroundColor
        drawsBackground = true
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        focusRingType = .none
        wantsLayer = true
        layer?.borderWidth = 2
        delegate = self
        setAccessibilityLabel(String(localized: "Правка ячейки \(DocShow.address(c.editRef))"))
    }
    required init?(coder: NSCoder) { fatalError() }
    private var retained: NSTextStorage?

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); paintBorder() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paintBorder() }
    private func paintBorder() { effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = NSColor.controlAccentColor.cgColor } }

    func undoManager(for view: NSTextView) -> UndoManager? { ownUndo }
    /// «Службы» из меню программы получили бы набранное в ячейке.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? { nil }
    func textDidChange(_ notification: Notification) { controller.editChanged(string) }

    func textView(_ textView: NSTextView, doCommandBy s: Selector) -> Bool { DocEditKeys.handle(s, controller, arrows: controller.editByTyping) }
}

/// Клавиши правки — одни и те же в ячейке и в строке формулы.
@MainActor
enum DocEditKeys {
    static func handle(_ s: Selector, _ c: DocSheetController, arrows: Bool) -> Bool {
        // Набирают формулу и ждут адрес — стрелки оставляем тексту.
        let leave = arrows && !DocSheetController.wantsAddress(c.editText ?? "")
        switch s {
        case #selector(NSResponder.insertNewline(_:)): c.commitEdit(then: NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? .up : .down)
        case #selector(NSResponder.insertTab(_:)): c.commitEdit(then: .right)
        case #selector(NSResponder.insertBacktab(_:)): c.commitEdit(then: .left)
        case #selector(NSResponder.cancelOperation(_:)): c.cancelEdit()
        case #selector(NSResponder.moveUp(_:)) where leave: c.commitEdit(); c.move(.up)
        case #selector(NSResponder.moveDown(_:)) where leave: c.commitEdit(); c.move(.down)
        case #selector(NSResponder.moveLeft(_:)) where leave: c.commitEdit(); c.move(.left)
        case #selector(NSResponder.moveRight(_:)) where leave: c.commitEdit(); c.move(.right)
        default: return false
        }
        return true
    }
}

/// Стык вертикальной и горизонтальной полос прокрутки — цветом листа.
final class DocGridPatch: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { NSColor.textBackgroundColor.setFill(); bounds.fill() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
