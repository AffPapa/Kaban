import AppKit

/// Кнопка-значок левого меню: подложка со скруглением (как «+» у значков справа), под курсором темнее.
/// Не `NSButton`: нажимается по всей подложке, а сама подложка — не меньше 24 точек.
@MainActor
final class TabRailButton: NSView {
    var onPress: (() -> Void)?
    private let symbol: NSImage?
    private let size: NSSize
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { needsDisplay = true } } }
    /// Подложка видна всегда (у «+» в полосе значков, как справа); у остальных — только под курсором.
    var alwaysPlate = false { didSet { needsDisplay = true } }

    init(symbol name: String, label: String, tip: String, plate: NSSize, pointSize: CGFloat = 13) {
        let conf = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
        self.symbol = NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(conf)
        self.size = plate
        super.init(frame: NSRect(origin: .zero, size: plate))
        toolTip = tip
        setAccessibilityLabel(label)
        translatesAutoresizingMaskIntoConstraints = false
        fix(width: plate.width, height: plate.height)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { size }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        if pressed || hovered || alwaysPlate {
            NSColor.labelColor.withAlphaComponent(pressed ? 0.14 : hovered ? 0.10 : 0.07).setFill()
            NSBezierPath(roundedRect: r, xRadius: TabSidebarMetrics.railRadius, yRadius: TabSidebarMetrics.railRadius).fill()
        }
        guard let symbol else { return }
        let tinted = symbol.tinted(with: hovered ? .labelColor : .secondaryLabelColor)
        tinted.draw(in: NSRect(x: r.midX - symbol.size.width / 2, y: r.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func viewDidHide() { super.viewDidHide(); hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onPress?() }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { onPress?(); return true }
}

private extension NSImage {
    /// Значок-символ одним цветом (символ сам цвета не берёт, когда его рисуют руками).
    func tinted(with color: NSColor) -> NSImage {
        let copy = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        copy.isTemplate = false
        return copy
    }
}

/// Ручка на правой границе левого меню: тянешь — оно меняет ширину и по отпусканию прилипает к «полное / значки / скрыто»;
/// двойной щелчок переключает «полное ↔ значки».
@MainActor
final class TabSidebarGrip: NSView {
    weak var controller: BrowserWindowController?

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let sidebar = controller?.sidebar else { return }
        if event.clickCount == 2 { sidebar.toggleRail(); return }
        sidebar.dragBegan()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let c = controller else { return }
        c.sidebar.dragMoved(toX: c.root.convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) { controller?.sidebar.dragEnded() }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
    override func accessibilityLabel() -> String? { String(localized: "Граница левого меню вкладок") }
    override func accessibilityPerformPress() -> Bool { controller?.sidebar.toggleRail(); return true }
}

/// Тонкая зона у левого края окна: пока меню скрыто, наведение на неё его показывает. Нажатия не перехватывает.
@MainActor
final class TabSidebarHotEdge: NSView {
    weak var controller: BrowserWindowController?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { controller?.sidebar.pointerEntered() }
    override func mouseExited(with event: NSEvent) { controller?.sidebar.pointerExited() }
}

/// Список вкладок слева: стрелки переходят по вкладкам, Return открывает с переходом на страницу, Delete закрывает.
@MainActor
final class TabListTable: NSTableView {
    var onMove: ((Int) -> Void)?
    var onActivate: (() -> Void)?
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 126: onMove?(-1)           // стрелка вверх
        case 125: onMove?(1)            // стрелка вниз
        case 36, 76: onActivate?()      // Return, Enter
        case 51, 117: onDelete?()       // Delete, Forward Delete
        default: super.keyDown(with: event)
        }
    }
}
