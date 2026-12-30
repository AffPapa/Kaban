import AppKit

/// Заголовки: буквы столбцов и номера строк. Щелчок выделяет целиком, край столбца меняет ширину.
final class DocGridHeader: NSView {
    enum Kind { case columns, rows, frozenRows }
    private let controller: DocSheetController
    private let kind: Kind
    weak var grid: DocGridView?

    private var resizing: (column: Int, start: CGFloat, width: CGFloat)?
    private var liveWidth: CGFloat?
    private var selecting = false
    private var timer: Timer?
    private var mouse = NSPoint.zero

    init(_ c: DocSheetController, _ kind: Kind) {
        controller = c
        self.kind = kind
        super.init(frame: .zero)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func isAccessibilityElement() -> Bool { false }

    private var isColumns: Bool { kind == .columns }
    private var firstRow: Int { kind == .rows ? grid?.geometry.frozen ?? 0 : 0 }

    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let strong = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)

    override func draw(_ dirty: NSRect) {
        guard let g = grid?.geometry else { return }
        let area = dirty.intersection(bounds)
        NSColor.windowBackgroundColor.setFill()
        area.fill()
        let r = controller.selection.range, mode = controller.selection.mode, h = DocGridGeometry.rowHeight
        func label(_ s: String, _ box: NSRect, on: Bool, whole: Bool, shift: CGFloat = 0, tint: Bool = false) {
            if on { DocGridPaint.accent.withAlphaComponent(whole ? 0.32 : 0.16).setFill(); box.fill() }
            let a: [NSAttributedString.Key: Any] = [.font: on ? Self.strong : Self.font, .foregroundColor: tint ? DocGridPaint.accent : on ? NSColor.labelColor : .secondaryLabelColor]
            let size = (s as NSString).size(withAttributes: a)
            (s as NSString).draw(at: NSPoint(x: ((box.midX + shift / 2) - size.width / 2).rounded(), y: (box.midY - size.height / 2).rounded()), withAttributes: a)
        }
        if isColumns {
            guard area.minX < g.width else { return }
            for c in g.column(at: max(area.minX, 0))...g.column(at: max(area.maxX - 0.01, 0)) {
                let box = NSRect(x: g.x(c), y: 0, width: g.x(c + 1) - g.x(c), height: bounds.height)
                label(DocShow.column(c), box, on: c >= r.left && c <= r.right, whole: mode == .columns || mode == .all)
                if controller.filter?.column == c { DocGridHeader.drawFunnel(in: box) }
                if controller.sheet.live[c] != nil { DocRowMark.drawLive(in: box) }
                DocGridPaint.line.setFill()
                NSRect(x: box.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
            }
            NSRect(x: area.minX, y: bounds.maxY - 1, width: area.width, height: 1).fill()
        } else {
            let last = kind == .frozenRows ? g.frozen - 1 : g.lines - 1
            let l0 = firstRow + Int(max(area.minY, 0) / h), l1 = min(last, firstRow + Int(max(area.maxY - 0.01, 0) / h))
            guard l0 <= l1 else { return }
            let links = controller.sheet.profiles, shift = grid?.marks == true ? DocRowMark.width : 0
            for line in l0...l1 {
                let row = g.row(line: line)
                let box = NSRect(x: 0, y: CGFloat(line - firstRow) * h, width: bounds.width, height: h)
                // Строки, отобранные фильтром, — с цветным номером, как в Excel: видно, что между ними что-то скрыто.
                label(String(row + 1), box, on: row >= r.top && row <= r.bottom, whole: mode == .rows || mode == .all, shift: shift,
                      tint: g.shown != nil && row >= g.frozen && row < g.tail)
                if let id = links[row] { DocRowMark.draw(DocRowProfile(id), in: box) }
                DocGridPaint.line.setFill()
                NSRect(x: 0, y: box.maxY - 1, width: bounds.width, height: 1).fill()
            }
            NSRect(x: bounds.maxX - 1, y: area.minY, width: 1, height: area.height).fill()
        }
    }

    // MARK: Ширина столбца

    /// Столбец, чей правый край под мышью.
    private func border(at p: NSPoint) -> Int? {
        guard isColumns, let g = grid?.geometry, p.x < g.width + 4 else { return nil }
        let c = g.column(at: max(p.x, 0))
        if g.x(c + 1) - p.x <= 4 { return c }
        return c > 0 && p.x - g.x(c) <= 4 ? c - 1 : nil
    }
    override func resetCursorRects() {
        // Пересечение без общей части — «пустая» рамка с бесконечным началом: AppKit на ней бросает исключение.
        func zone(_ r: NSRect, _ cursor: NSCursor) {
            let part = r.intersection(bounds)
            if !part.isNull, !part.isEmpty, part.origin.x.isFinite, part.origin.y.isFinite { addCursorRect(part, cursor: cursor) }
        }
        for row in markedRows() { zone(markZone(row), .pointingHand) }
        guard isColumns, let g = grid?.geometry, bounds.width > 0 else { return }
        for c in g.column(at: max(bounds.minX, 0))...g.column(at: max(bounds.maxX, 0)) {
            zone(NSRect(x: g.x(c + 1) - 4, y: 0, width: 8, height: bounds.height), .resizeLeftRight)
        }
    }
    override func setBoundsOrigin(_ p: NSPoint) { super.setBoundsOrigin(p); window?.invalidateCursorRects(for: self); resetTips() }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); resetTips() }

    // MARK: Точки профилей и подсказки

    private func markZone(_ row: Int) -> NSRect {
        NSRect(x: 0, y: grid?.geometry.y(row, first: firstRow) ?? 0, width: DocRowMark.width + 2, height: DocGridGeometry.rowHeight - 1)
    }
    /// Значок фильтра у буквы столбца, по которому отобраны строки.
    static func drawFunnel(in box: NSRect) {
        let p = NSBezierPath(), x = box.maxX - 13, y = box.midY - 3.5
        p.move(to: NSPoint(x: x, y: y)); p.line(to: NSPoint(x: x + 8, y: y)); p.line(to: NSPoint(x: x + 5, y: y + 3.5))
        p.line(to: NSPoint(x: x + 5, y: y + 7)); p.line(to: NSPoint(x: x + 3, y: y + 7)); p.line(to: NSPoint(x: x + 3, y: y + 3.5)); p.close()
        DocGridPaint.accent.setFill()
        p.fill()
    }
    /// Связанные строки, которые сейчас видны.
    private func markedRows() -> [Int] {
        guard !isColumns, let grid, grid.marks, bounds.height > 0 else { return [] }
        let h = DocGridGeometry.rowHeight, l0 = firstRow + Int(max(bounds.minY, 0) / h), l1 = firstRow + Int(max(bounds.maxY, 0) / h)
        let links = controller.sheet.profiles, g = grid.geometry
        return (l0...max(l0, l1)).map { g.row(line: $0) }.filter { links[$0] != nil }
    }
    /// Строка, на чью точку пришлась мышь.
    private func mark(at p: NSPoint) -> Int? { markedRows().first { markZone($0).contains(p) } }

    private func resetTips() {
        removeAllToolTips()
        let b = bounds
        if b.width > 0, b.height > 0, b.origin.x.isFinite, b.origin.y.isFinite, b.width.isFinite, b.height.isFinite { addToolTip(b, owner: self, userData: nil) }
    }
    @objc func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData: UnsafeMutableRawPointer?) -> String { tip(at: point) }
    func tip(at p: NSPoint) -> String {
        if isColumns {
            guard let g = grid?.geometry, p.x < g.width, let kind = controller.sheet.live[g.column(at: max(p.x, 0))] else { return "" }
            return String(localized: "Живой столбец «\(kind.title)»: в связанных строках значение приходит из профиля")
        }
        return mark(at: p).flatMap { controller.sheet.profiles[$0] }.map { DocRowProfile($0).words } ?? ""
    }
    /// Нажали на точку; профиль открывается, если отпустили там же.
    private var pressed: Int?

    // MARK: Мышь

    private func index(_ e: NSPoint) -> Int {
        guard let grid else { return 0 }
        let c = grid.cell(atWindow: e)
        return isColumns ? c.column : c.row
    }
    override func mouseDown(with e: NSEvent) {
        guard let grid else { return }
        controller.finishEdit()
        grid.takeFocus()
        let p = convert(e.locationInWindow, from: nil)
        if let c = border(at: p) {
            if e.clickCount == 2 { controller.fitWidth(columns: controller.columnsForResize(c)); return }
            resizing = (c, p.x, grid.geometry.x(c + 1) - grid.geometry.x(c))
            return
        }
        if e.modifierFlags.intersection([.shift, .control]).isEmpty, let row = mark(at: p) {
            pressed = row
            controller.selectRows(row)
            return
        }
        select(e.locationInWindow, extend: e.modifierFlags.contains(.shift))
        selecting = true
        mouse = e.locationInWindow
        let t = Timer(timeInterval: 0.03, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private func select(_ p: NSPoint, extend: Bool) {
        let i = index(p)
        if isColumns { controller.selectColumns(i, extend: extend) } else { controller.selectRows(i, extend: extend) }
    }
    @objc private func tick() {
        if grid?.scrollToward(mouse, vertical: !isColumns, horizontal: isColumns) == true { select(mouse, extend: true) }
    }
    override func mouseDragged(with e: NSEvent) {
        if let r = resizing {
            liveWidth = r.width + convert(e.locationInWindow, from: nil).x - r.start
            grid?.showResize(at: grid!.geometry.x(r.column) + min(max(liveWidth!, DocSheetController.minWidth), DocSheetController.maxWidth))
        } else if selecting { mouse = e.locationInWindow; select(mouse, extend: true) }
    }
    override func mouseUp(with e: NSEvent) {
        if let row = pressed {
            pressed = nil
            if e.clickCount <= 1, mark(at: convert(e.locationInWindow, from: nil)) == row { controller.openProfiles([row]) }
            return
        }
        if let r = resizing, let w = liveWidth { controller.setWidth(Double(w), columns: controller.columnsForResize(r.column)) }
        grid?.showResize(at: nil)
        resizing = nil; liveWidth = nil; selecting = false
        timer?.invalidate(); timer = nil
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { timer?.invalidate(); timer = nil } }
    override func scrollWheel(with e: NSEvent) { grid?.scroll.scrollWheel(with: e) }

    override func menu(for e: NSEvent) -> NSMenu? {
        controller.finishEdit()
        grid?.takeFocus()
        let i = index(e.locationInWindow), s = controller.selection, r = s.range
        let inside = isColumns ? s.mode == .columns && i >= r.left && i <= r.right : s.mode == .rows && i >= r.top && i <= r.bottom
        if !inside { select(e.locationInWindow, extend: false) }
        return DocGridMenu.make(controller)
    }
}

/// Угол между заголовками: щелчок выделяет весь лист.
final class DocGridCorner: NSView {
    private let controller: DocSheetController
    init(_ c: DocSheetController) { controller = c; super.init(frame: .zero); clipsToBounds = true; toolTip = String(localized: "Выделить всё") }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        NSColor.windowBackgroundColor.setFill(); bounds.fill()
        DocGridPaint.line.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: bounds.maxX - 5, y: bounds.maxY - 14)); p.line(to: NSPoint(x: bounds.maxX - 5, y: bounds.maxY - 5)); p.line(to: NSPoint(x: bounds.maxX - 14, y: bounds.maxY - 5)); p.close()
        NSColor.tertiaryLabelColor.setFill(); p.fill()
    }
    override func mouseDown(with e: NSEvent) { controller.finishEdit(); controller.view?.takeFocus(); controller.selectAll() }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { String(localized: "Выделить всё") }
    override func accessibilityPerformPress() -> Bool { controller.selectAll(); return true }
}
