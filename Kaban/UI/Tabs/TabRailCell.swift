import AppKit

/// Одна вкладка в узкой полосе значков (левое меню в состоянии «значки»): значок сайта на подложке, число непрочитанного
/// сверху справа, закрытие по наведению на его месте, метки закрепления, звука и сна по углам.
/// Размеры, подложка и метки — как у значков панели сайтов справа (`SidePageCell`), чтобы две полосы смотрелись парой.
@MainActor
final class TabRailCell: NSView {
    static let reuseID = NSUserInterfaceItemIdentifier("kaban.rail.cell")
    private(set) var tab: BrowserTab?
    private weak var controller: BrowserWindowController?
    private let close = TabCloseButton()
    private var hovered = false { didSet { if hovered != oldValue { updateClose(); needsDisplay = true } } }
    /// Под вкладкой черта: дальше идут вкладки не закреплённые.
    var showsDivider = false { didSet { if showsDivider != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
        close.target = self
        close.action = #selector(closeTab)
        close.toolTip = String(localized: "Закрыть вкладку (⌘W)")
        close.isHidden = true
        addSubview(close)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ tab: BrowserTab, in controller: BrowserWindowController?, divider: Bool) {
        self.tab = tab
        self.controller = controller
        showsDivider = divider
        hovered = false
        toolTip = Self.tip(for: tab)
        updateClose()
        needsDisplay = true
        needsLayout = true
    }

    /// Подсказка: название, адрес, повторное обновление — то же, что у вкладки в полосе.
    static func tip(for tab: BrowserTab) -> String {
        tab.displayTitle + (tab.url.map { "\n" + $0.absoluteString } ?? "") + (tab.reloadHint.map { "\n" + $0 } ?? "")
    }

    private var isSelected: Bool { tab != nil && controller?.selectedTab === tab }
    private var unread: Int { tab.map { UnreadCenter.shared.shownCount(for: $0) } ?? 0 }
    var unreadText: String? { UnreadCenter.tabText(unread) }
    /// Метка в левом нижнем углу: сайт ждёт ответа (важнее) или вкладка спит.
    var stateSymbol: String? {
        guard let tab else { return nil }
        return tab.pendingQuestionCount > 0 ? "exclamationmark" : tab.isHibernated ? "moon.fill" : nil
    }
    var showsClose: Bool { !close.isHidden }

    private var plate: NSRect {
        let s = TabSidebarMetrics.railPlate
        return NSRect(x: (bounds.width - s) / 2, y: (bounds.height - s) / 2, width: s, height: s)
    }

    private func updateClose() {
        let hide = tab == nil || tab?.pinned == true || !hovered
        if close.isHidden != hide { close.isHidden = hide }
    }

    override func layout() {
        super.layout()
        let d = TabStripMetrics.closeSize
        let p = plate
        close.setVisualFrame(NSRect(x: p.maxX - d + 2, y: p.minY - 2, width: d, height: d))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let tab else { return }
        let p = plate
        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.20).setFill()
            NSBezierPath(roundedRect: p, xRadius: TabSidebarMetrics.railRadius, yRadius: TabSidebarMetrics.railRadius).fill()
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: 1, y: p.midY - 9, width: 3, height: 18), xRadius: 1.5, yRadius: 1.5).fill()
        } else if hovered {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: p, xRadius: TabSidebarMetrics.railRadius, yRadius: TabSidebarMetrics.railRadius).fill()
        }
        let s = TabSidebarMetrics.railIcon
        let box = NSRect(x: p.midX - s / 2, y: p.midY - s / 2, width: s, height: s)
        if let image = TabItemView.iconImage(for: tab) {
            image.draw(in: box, from: .zero, operation: .sourceOver, fraction: tab.isHibernated ? 0.45 : 1, respectFlipped: true, hints: nil)
        }
        if tab.pinned { drawMark(box, "pin.fill", .secondaryLabelColor, corner: .topLeading) }
        if tab.pendingQuestionCount > 0 { drawMark(box, "exclamationmark", .systemOrange, corner: .bottomLeading) }
        else if tab.isHibernated { drawMark(box, "moon.fill", .systemIndigo, corner: .bottomLeading) }
        if tab.isSilenced { drawMark(box, "speaker.slash.fill", .systemGray, corner: .bottomTrailing) }
        if showsDivider {
            NSColor.separatorColor.setFill()
            NSRect(x: 12, y: bounds.maxY - 1, width: bounds.width - 24, height: 1).fill()
        }
        // Число непрочитанного — на правом верхнем углу значка; пока под курсором крестик, числа нет.
        guard let text = unreadText, close.isHidden else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold), .foregroundColor: TabStripColors.unreadText]
        let size = (text as NSString).size(withAttributes: attrs)
        let w = max(13, size.width + 7)
        let pill = NSRect(x: min(box.maxX - w / 2 + 3, bounds.width - w - 1), y: box.minY - 6, width: w, height: 13)
        TabStripColors.unreadFill.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 6.5, yRadius: 6.5).fill()
        (text as NSString).draw(at: NSPoint(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2), withAttributes: attrs)
    }

    private enum Corner { case topLeading, bottomLeading, bottomTrailing }

    /// Круглая метка в углу значка, как у значков справа: цветной кружок с белым знаком на подложке цвета окна.
    private func drawMark(_ box: NSRect, _ symbol: String, _ color: NSColor, corner: Corner) {
        let d: CGFloat = 12
        let dot: NSRect
        switch corner {
        case .topLeading: dot = NSRect(x: box.minX - 5, y: box.minY - 5, width: d, height: d)
        case .bottomLeading: dot = NSRect(x: box.minX - 5, y: box.maxY - d + 5, width: d, height: d)
        case .bottomTrailing: dot = NSRect(x: box.maxX - d + 5, y: box.maxY - d + 5, width: d, height: d)
        }
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
        color.setFill()
        NSBezierPath(ovalIn: dot).fill()
        let conf = NSImage.SymbolConfiguration(pointSize: 7, weight: .bold).applying(.init(paletteColors: [.white]))
        guard let g = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(conf) else { return }
        g.draw(in: NSRect(x: dot.midX - g.size.width / 2, y: dot.midY - g.size.height / 2, width: g.size.width, height: g.size.height),
               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackMouse(.activeInActiveApp)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func viewDidHide() { super.viewDidHide(); hovered = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { middleClicked() } }
    /// Средняя кнопка мыши закрывает обычную вкладку; закреплённую случайный щелчок не закрывает (как в верхней полосе).
    func middleClicked() { if tab?.pinned != true { closeTab() } }

    @objc private func closeTab() { if let tab { controller?.closeByUser(tab) } }

    // MARK: Доступность

    /// Подпись для VoiceOver: то, что на значке нарисовано, названо словами.
    static func label(for tab: BrowserTab, beside: Bool) -> String {
        var s = tab.pinned ? String(localized: "Закреплённая вкладка: \(tab.displayTitle)") : tab.displayTitle
        let n = UnreadCenter.shared.shownCount(for: tab)
        if beside { s += ", " + String(localized: "рядом") }
        if n > 0 { s += ", " + String(localized: "непрочитанных: \(n)") }
        if tab.isHibernated { s += ", " + String(localized: "спит") }
        if tab.isSilenced { s += ", " + String(localized: "звук выключен") }
        return tab.pendingQuestionCount > 0 ? s + ", " + String(localized: "сайт ждёт ответа") : s
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? { tab.map { Self.label(for: $0, beside: controller?.split.contains($0) == true) } }
    override func accessibilityValue() -> Any? { NSNumber(value: isSelected) }
    override func accessibilityPerformPress() -> Bool { if let tab { controller?.select(tab) }; return true }
}
